#if os(iOS)
import SwiftUI
import ScaleMuleCore
import ScaleMuleAuth
import ScaleMuleChat
import ScaleMuleConnections
import ScaleMuleRealtime
import ScaleMulePush
import ScaleMuleCommerce
import ScaleMuleSocial
import ScaleMulePhotos
import ScaleMuleVideos

/// One per app instance. Install push on the app delegate when the app uses notifications.
@MainActor
public final class SocialAppSession {
    public let app: ScaleMuleApp
    public let auth: ScaleMuleAuth.AuthService
    public private(set) lazy var social = SocialService(app: app)
    public private(set) lazy var photos = PhotosService(app: app)
    public private(set) lazy var videos = VideosService(app: app)
    public private(set) lazy var commerce = CommerceService(app: app)
    public private(set) lazy var push = PushNotifications(app: app, defaultQuietHours: quietHours)
    private let quietHours: PushQuietHours?
    private var observation: Task<Void, Never>?
    private var initialization: Task<Void, Never>?
    private var activeMessaging: MessagingSession?

    public init(app: ScaleMuleApp, quietHours: PushQuietHours? = nil) {
        self.app = app
        self.auth = ScaleMuleAuth.AuthService(app: app)
        self.quietHours = quietHours
    }

    public var messaging: MessagingSession {
        if let activeMessaging { return activeMessaging }
        let messaging = MessagingSession(app: app)
        activeMessaging = messaging
        return messaging
    }

    /// Observe the initial state and subsequent transitions. Concurrent calls join the same restore.
    public func start(onState: @escaping @MainActor (AuthState) -> Void) async {
        if let initialization { return await initialization.value }
        let app = app
        let startup = Task { [weak self] in
            let stream = await app.authStateStream()
            guard let self, !Task.isCancelled else { return }
            self.observation = Task { [weak self] in
                for await state in stream {
                    guard let self, !Task.isCancelled else { return }
                    if case .authenticated(let user) = state, let previous = self.activeMessaging?.owner, previous != user.id {
                        self.resetMessaging()
                    }
                    if case .unauthenticated = state { self.resetMessaging() }
                    onState(state)
                }
            }
            await app.initialize()
        }
        initialization = startup
        await startup.value
    }

    /// Call while the old session credentials are still valid.
    public func signOut(pushNotifications: PushNotifications? = nil) async -> ApiResponse<EmptyResponse> {
        await pushNotifications?.deactivateBeforeSignOut()
        return await auth.logout()
    }

    public func resetMessaging() { activeMessaging?.reset() }
    public func backgroundMessaging() { activeMessaging?.background() }

    deinit { observation?.cancel(); initialization?.cancel() }
}

@MainActor
public final class MessagingSession: ObservableObject {
    public let chat: ChatService
    public let realtime: RealtimeClient
    public let connections: ConnectionsService
    public let inbox = ChatInboxModel()
    public let requests = ConnectionRequestsModel()
    @Published public private(set) var owner: String?
    private var live = true

    init(app: ScaleMuleApp) {
        chat = ChatService(app: app)
        realtime = RealtimeClient(app: app)
        connections = ConnectionsService(app: app)
    }

    public func activate(userId: String, blocked: Set<String> = [], live: Bool = true) {
        if owner != userId || self.live != live {
            reset()
            owner = userId
            inbox.attach(chat: chat, realtime: live ? realtime : nil, myUserId: userId)
            requests.attach(connections)
        }
        self.live = live
        inbox.blockedUserIds = blocked
        requests.hiddenUserIds = blocked
        if live { realtime.connect() }
    }

    public func foreground() async {
        guard owner != nil else { return }
        if live { realtime.connect() }
        async let conversations: Void = inbox.load()
        await requests.load()
        await conversations
    }

    public func background() { realtime.disconnect() }

    public func reset() {
        guard owner != nil else { return }
        owner = nil
        realtime.disconnect()
        inbox.reset()
        requests.reset()
    }
}
#endif
