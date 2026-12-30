#if os(iOS)
import Combine
import SwiftUI
import ScaleMuleFeed
import ScaleMulePhotos
import ScaleMuleVideos

@MainActor
private final class FeedVisibility: ObservableObject {
    @Published var isActive = false
}

private struct VisibleFeedCell<Item, Content: View>: View {
    @ObservedObject var visibility: FeedVisibility
    let item: Item
    let selected: Bool
    let content: (Item, Bool) -> Content
    var body: some View { content(item, selected && visibility.isActive) }
}

/// The media pager for a custom content source. Preparation must be read-only:
/// rendering an upcoming cell must not consume a view or purchase entitlement.
@MainActor
public struct MediaFeedPager<Item: Identifiable, Content: View>: View where Item.ID: Sendable {
    private let items: [Item]
    @Binding private var activeID: Item.ID?
    private let isVisible: Bool
    private let preparationRevision: String?
    private let maximumZoom: CGFloat
    private let lookaheadPolicy: FeedLookahead
    private let activate: (Item?) -> Void
    private let prepare: ([Item]) -> Void
    private let cancel: () -> Void
    private let suspend: () -> Void
    private let onNearEnd: () -> Void
    private let onRefresh: (() async -> Void)?
    private let onZoom: (Item) -> Void
    private let onPageTurn: (Item, Item) -> Void
    private let content: (Item, Bool) -> Content
    @Environment(\.scenePhase) private var scene
    @StateObject private var visibility = FeedVisibility()
    @State private var mounted = false

    public init(items: [Item], activeID: Binding<Item.ID?>, isVisible: Bool = true,
                preparationRevision: String? = nil, maximumZoom: CGFloat = 4,
                lookaheadPolicy: FeedLookahead = .forwardOnly,
                activate: @escaping (Item?) -> Void, prepare: @escaping ([Item]) -> Void,
                cancel: @escaping () -> Void, suspend: (() -> Void)? = nil, onNearEnd: @escaping () -> Void = {},
                onRefresh: (() async -> Void)? = nil, onZoom: @escaping (Item) -> Void = { _ in },
                onPageTurn: @escaping (Item, Item) -> Void = { _, _ in },
                @ViewBuilder content: @escaping (Item, Bool) -> Content) {
        self.items = items
        _activeID = activeID
        self.isVisible = isVisible
        self.preparationRevision = preparationRevision
        self.maximumZoom = maximumZoom
        self.lookaheadPolicy = lookaheadPolicy
        self.activate = activate
        self.prepare = prepare
        self.cancel = cancel
        self.suspend = suspend ?? cancel
        self.onNearEnd = onNearEnd
        self.onRefresh = onRefresh
        self.onZoom = onZoom
        self.onPageTurn = onPageTurn
        self.content = content
    }

    public var body: some View {
        FeedPager(items: items, activeID: $activeID, lookahead: 8, lookaheadPolicy: lookaheadPolicy, maximumZoom: maximumZoom,
                  onUpcoming: { if visibility.isActive { prepare($0) } },
                  onActiveChanged: { if visibility.isActive { activate($0) } },
                  onNearEnd: onNearEnd, onRefresh: onRefresh, onZoom: onZoom,
                  onPageTurn: { if visibility.isActive { onPageTurn($0, $1) } }) { item, selected in
            VisibleFeedCell(visibility: visibility, item: item, selected: selected, content: content)
        }
            .onAppear {
                mounted = true
                updateVisibility(isVisible && scene == .active)
            }
            .onDisappear {
                mounted = false
                updateVisibility(false)
            }
            .onChange(of: isVisible) { visible in updateVisibility(mounted && visible && scene == .active) }
            .onChange(of: scene) { phase in
                if phase == .active { updateVisibility(mounted && isVisible) }
                else { visibility.isActive = false; cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                if !visibility.isActive { cancel() }
            }
            .onChange(of: items.isEmpty) { _ in prepareFromPosition() }
            .onChange(of: preparationRevision) { _ in prepareFromPosition() }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in prepareFromPosition() }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in prepareFromPosition() }
    }

    private func updateVisibility(_ enabled: Bool) {
        if visibility.isActive != enabled { visibility.isActive = enabled }
        if enabled {
            // Returning to the same tab does not change its selection or UIKit's
            // last upcoming IDs. Explicitly rebuild the window on every appearance.
            prepareFromPosition()
        } else if scene == .active {
            suspend()
        } else {
            cancel()
        }
    }

    private func prepareFromPosition() {
        guard visibility.isActive else { return }
        guard !items.isEmpty else { cancel(); return }
        let index = items.firstIndex { $0.id == activeID } ?? 0
        activate(items[index])
        prepare(lookaheadPolicy.items(in: items, at: index, limit: 8))
    }
}

@MainActor
private final class PostPreparation: ObservableObject {
    let photos: PhotoPrefetcher
    let players = VideoPreloader()
    private var lookahead = FeedPhotoLookahead<String>()
    var activePhoto: String?
    init(photos: PhotosService) { self.photos = PhotoPrefetcher(photos: photos) }

    func activate(_ post: MediaPost?) {
        lookahead.activate(post?.id)
        activePhoto = post?.isVideo == false ? post?.mediaId : nil
        players.activate(post?.isVideo == true ? post?.mediaId : nil)
    }

    func prepare(_ posts: [MediaPost], incoming: MediaPost?, videos: VideosService) {
        let device = ProcessInfo.processInfo
        let budget = lookahead.budget()
        let plan = FeedPreloadPlan(upcoming: Array(posts.prefix(budget.distance)), incoming: incoming,
                                   allowIncoming: !device.isLowPowerModeEnabled && device.thermalState == .nominal,
                                   photoLimit: budget.distance, videoLimit: budget.videos)
        photos.prefetch(plan.photos.map { ($0.mediaId, RemotePhotoView.requestWidth(wide: $0.isLandscape)) },
                        preserving: activePhoto)
        players.preload(plan.videos.map(\.mediaId), videos: videos)
    }

    func cancel() {
        lookahead = FeedPhotoLookahead()
        activePhoto = nil
        photos.cancelAll()
        players.clear()
    }
}

/// Default feed for Social media posts. A screen supplies its overlays and
/// product actions; the SDK sizes and warms photos and prepares each video's
/// player and poster for the same screen's RemoteVideoView.
@MainActor
public struct MediaPostFeedPager<Content: View>: View {
    private let items: [MediaPost]
    @Binding private var activeID: String?
    private let videos: VideosService
    private let incoming: MediaPost?
    private let isVisible: Bool
    private let prefetchEnabled: Bool
    private let maximumZoom: CGFloat
    private let onNearEnd: () -> Void
    private let onRefresh: (() async -> Void)?
    private let onZoom: (MediaPost) -> Void
    private let onPageTurn: (MediaPost, MediaPost) -> Void
    private let content: (MediaPost, Bool) -> Content
    @StateObject private var preparation: PostPreparation

    public init(items: [MediaPost], activeID: Binding<String?>, photos: PhotosService, videos: VideosService,
                incoming: MediaPost? = nil, isVisible: Bool = true, prefetchEnabled: Bool = true, maximumZoom: CGFloat = 4,
                onNearEnd: @escaping () -> Void = {}, onRefresh: (() async -> Void)? = nil,
                onZoom: @escaping (MediaPost) -> Void = { _ in },
                onPageTurn: @escaping (MediaPost, MediaPost) -> Void = { _, _ in },
                @ViewBuilder content: @escaping (MediaPost, Bool) -> Content) {
        self.items = items
        _activeID = activeID
        self.videos = videos
        self.incoming = incoming
        self.isVisible = isVisible
        self.prefetchEnabled = prefetchEnabled
        self.maximumZoom = maximumZoom
        self.onNearEnd = onNearEnd
        self.onRefresh = onRefresh
        self.onZoom = onZoom
        self.onPageTurn = onPageTurn
        self.content = content
        _preparation = StateObject(wrappedValue: PostPreparation(photos: photos))
    }

    public var body: some View {
        MediaFeedPager(items: items, activeID: $activeID, isVisible: isVisible,
                       preparationRevision: incoming?.id, maximumZoom: maximumZoom,
                       lookaheadPolicy: .directionOfTravel, activate: preparation.activate,
                       prepare: { posts in
                           if prefetchEnabled { preparation.prepare(posts, incoming: incoming, videos: videos) }
                       },
                       cancel: preparation.cancel, onNearEnd: onNearEnd, onRefresh: onRefresh, onZoom: onZoom,
                       onPageTurn: onPageTurn) { post, active in
            content(post, active).environment(\.feedVideoPreloader, preparation.players)
        }
    }
}

private struct FeedVideoPreloaderKey: EnvironmentKey {
    static let defaultValue: VideoPreloader? = nil
}
extension EnvironmentValues {
    var feedVideoPreloader: VideoPreloader? {
        get { self[FeedVideoPreloaderKey.self] }
        set { self[FeedVideoPreloaderKey.self] = newValue }
    }
}
#endif
