#if canImport(UIKit)
import UIKit
import UserNotifications
import Combine
import CryptoKit
import ScaleMuleCore

public enum PushPermission: String, Sendable {
    case notDetermined, denied, authorized, provisional, ephemeral
    public var allowsNotifications: Bool { self == .authorized || self == .provisional || self == .ephemeral }
}

@MainActor protocol PushSystem: AnyObject {
    func permission() async -> PushPermission
    func requestPermission() async throws -> Bool
    func register()
    func unregister()
    func removeDeliveredNotifications()
    func removeDeliveredNotifications(userIds: Set<String>) async
    func setBadge(_ count: Int) async throws
}

@MainActor final class ApplePushSystem: PushSystem {
    func permission() async -> PushPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized: return .authorized
        case .provisional: return .provisional
        case .ephemeral: return .ephemeral
        case .denied: return .denied
        default: return .notDetermined
        }
    }
    func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
    }
    func register() { UIApplication.shared.registerForRemoteNotifications() }
    func unregister() { UIApplication.shared.unregisterForRemoteNotifications() }
    func removeDeliveredNotifications() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    func removeDeliveredNotifications(userIds: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let ids = delivered.compactMap { notification -> String? in
            let payload = notification.request.content.userInfo
            let nested = payload["data"] as? [AnyHashable: Any]
            guard let recipient = (payload["recipient_user_id"] as? String) ?? (nested?["recipient_user_id"] as? String),
                  userIds.contains(recipient.lowercased()) else { return nil }
            return notification.request.identifier
        }
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
    func setBadge(_ count: Int) async throws {
        try await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }
}

/// Native APNs lifecycle shared by all ScaleMule iOS apps. A permission prompt
/// happens only after the app calls requestAuthorization from a user action.
@MainActor public final class PushNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published public private(set) var permission: PushPermission = .notDetermined
    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var isRegistered = false
    @Published public private(set) var isWorking = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var quietHours: PushQuietHours?
    @Published public private(set) var isLoadingQuietHours = false
    @Published public private(set) var isSavingQuietHours = false
    @Published public private(set) var quietHoursError: String?
    @Published public private(set) var deviceTimeZoneIdentifier = TimeZone.autoupdatingCurrent.identifier
    private let defaultQuietHours: PushQuietHours?
    private var quietHoursGeneration = UUID()
    private var quietHoursRequest = 0

    /// The app owns navigation. Never open arbitrary payload URLs automatically.
    /// Called for a matching notification while the app is active, before presentation.
    public var onForegroundNotification: (([AnyHashable: Any]) -> Void)?
    public var onNotificationTap: (([AnyHashable: Any]) -> Void)? { didSet { deliverPendingTap() } }
    public var foregroundPresentationOptions: UNNotificationPresentationOptions = [.banner, .list, .badge, .sound]

    private let app: ScaleMuleApp
    private let service: PushService
    private let system: PushSystem
    private let defaults: UserDefaults
    private let preferenceKey: String
    private let registrationKey: String
    private var explicitOptOutKey: String { preferenceKey + ".explicit-opt-out" }
    private let logger = SMLogger(category: "Push")
    private var currentUserId: String?
    private var binding: (id: String, userId: String, session: String)?
    private var authTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var installed = false
    private var pendingTap: [AnyHashable: Any]?
    private var signedInAccounts: [PushAccountSession]?
    private var accountBindings: [String: (id: String, session: String)] = [:]
    private var deviceToken: Data?
    private var hasSynchronizedAccounts = false
    private var accountRevision = 0
    private var badgeRequest = 0
    @Published public private(set) var accountUnreadCounts: [String: Int] = [:]
    public var unreadCount: Int { accountUnreadCounts.values.reduce(0, +) }


    public convenience init(app: ScaleMuleApp, defaultQuietHours: PushQuietHours? = nil, managesMultipleAccounts: Bool = false) {
        self.init(app: app, system: ApplePushSystem(), defaults: .standard, defaultQuietHours: defaultQuietHours, managesMultipleAccounts: managesMultipleAccounts)
        // A cold-start response can arrive before SwiftUI onAppear.
        UNUserNotificationCenter.current().delegate = self
    }

    init(app: ScaleMuleApp, system: PushSystem, defaults: UserDefaults, defaultQuietHours: PushQuietHours? = nil, managesMultipleAccounts: Bool = false) {
        self.defaultQuietHours = defaultQuietHours
        signedInAccounts = managesMultipleAccounts ? [] : nil
        self.app = app
        self.service = PushService(app: app)
        self.system = system
        self.defaults = defaults
        let scope = SHA256.hash(data: Data(app.config.apiKey.utf8)).map { String(format: "%02x", $0) }.joined()
        preferenceKey = "com.scalemule.push.\(scope).enabled"
        registrationKey = "com.scalemule.push.\(scope).registration"
        isEnabled = defaults.bool(forKey: preferenceKey)
        super.init()
    }

    deinit { authTask?.cancel(); operation?.cancel(); NotificationCenter.default.removeObserver(self) }

    /// Install early, normally from the SDK app delegate's property assignment.
    public func install() {
        UNUserNotificationCenter.current().delegate = self
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(self, selector: #selector(systemTimezoneChanged),
            name: .NSSystemTimeZoneDidChange, object: nil)
        let sdkApp = app
        authTask = Task { [weak self] in
            let stream = await sdkApp.authStateStream()
            for await state in stream {
                guard !Task.isCancelled, let self else { return }
                switch state {
                case .authenticated(let user):
                    if self.currentUserId != user.id {
                        if self.currentUserId != nil, self.signedInAccounts == nil { await self.deactivateBeforeSignOut() }
                        self.currentUserId = user.id
                    }
                    await self.refresh()
                    self.deliverPendingTap()
                case .unauthenticated:
                    if self.signedInAccounts != nil {
                        self.currentUserId = nil
                        self.quietHours = nil
                        await self.refresh()
                    } else { await self.deactivateBeforeSignOut() }
                default: break
                }
            }
        }
    }

    /// Call only in response to a person choosing to enable notifications.
    @discardableResult public func requestAuthorization() async -> Bool {
        lastError = nil
        do {
            let allowed = try await system.requestPermission()
            isEnabled = allowed
            defaults.set(allowed, forKey: preferenceKey)
            // A denial belongs to iOS, not the separate in-app device switch.
            defaults.set(false, forKey: explicitOptOutKey)
            await refresh()
            return allowed
        } catch {
            fail("Notifications couldn’t be enabled. Please try again.")
            return false
        }
    }

    /// Refresh after returning from iOS Settings or foregrounding the app.
    /// Does not display a permission prompt.
    public func refresh() async {
        deviceTimeZoneIdentifier = TimeZone.autoupdatingCurrent.identifier
        permission = await system.permission()
        // An upgrade/key rotation can introduce this preference after iOS
        // already granted permission. Preserve an explicit local opt-out.
        if permission.allowsNotifications,
           defaults.object(forKey: preferenceKey) == nil || (defaults.object(forKey: explicitOptOutKey) != nil && !defaults.bool(forKey: explicitOptOutKey)) {
            isEnabled = true
            defaults.set(true, forKey: preferenceKey)
            defaults.set(false, forKey: explicitOptOutKey)
        }
        guard isEnabled, permission.allowsNotifications, currentUserId != nil || signedInAccounts?.isEmpty == false else {
            system.unregister()
            if signedInAccounts != nil { await queueAccountSynchronization() } else { await removeBinding() }
            await refreshQuietHours()
            return
        }
        lastError = nil
        system.register()
        if signedInAccounts != nil { await queueAccountSynchronization() }
        await refreshQuietHours()
    }

    public func setEnabled(_ enabled: Bool) async {
        defaults.set(!enabled, forKey: explicitOptOutKey)
        if enabled {
            if await system.permission() == .notDetermined {
                _ = await requestAuthorization()
                return
            }
            isEnabled = true
            defaults.set(true, forKey: preferenceKey)
            await refresh()
        } else {
            isEnabled = false
            pendingTap = nil
            defaults.set(false, forKey: preferenceKey)
            system.unregister()
            if signedInAccounts != nil { await queueAccountSynchronization() } else { await removeBinding() }
            await clearBadge()
        }
    }

    /// Forward UIApplicationDelegate's didRegister callback here. No token is logged.
    public func didRegister(deviceToken: Data) {
        if signedInAccounts != nil {
            self.deviceToken = deviceToken
            Task { await queueAccountSynchronization() }
            return
        }
        guard isEnabled, permission.allowsNotifications, let userId = currentUserId else { return }
        let previous = operation
        operation = Task { [weak self] in
            await previous?.value
            guard let self, self.isEnabled, self.currentUserId == userId,
                  let session = await self.app.sessionManager.sessionToken else { return }
            self.isWorking = true
            self.isRegistered = false
            defer { self.isWorking = false }
            let result = await self.service.register(deviceToken: deviceToken, userId: userId, session: session,
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                osVersion: UIDevice.current.systemVersion,
                timeZone: TimeZone.autoupdatingCurrent.identifier, defaultQuietHours: self.defaultQuietHours)
            guard case .success(let registration) = result else {
                let error = result.error
                let status = error?.statusCode.map(String.init) ?? "none"
                let code = error?.code.rawValue ?? "unknown"
                self.logger.error("Push token registration failed (HTTP: \(status), code: \(code))")
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--push-registration-diagnostics") {
                    let stage = error?.message.hasPrefix("Failed to decode response") == true ? "response decoding" : "register request"
                    self.fail("Couldn’t register this device for notifications [\(stage), HTTP \(status), \(code)].")
                    return
                }
                #endif
                self.fail("Couldn’t register this device for notifications. Please try again.")
                return
            }
            // A sign-out or disable can happen while the request is in flight.
            guard self.isEnabled, self.currentUserId == userId else {
                let cleanup = await self.service.unregister(id: registration.id, session: session)
                if !cleanup.isSuccess { self.logger.error("Push registration cleanup failed after account change") }
                return
            }
            self.binding = (registration.id, userId, session)
            self.defaults.set(["id": registration.id, "userId": userId], forKey: self.registrationKey)
            // Reactivation intentionally preserves the server's device setting;
            // explicit local opt-in enables it again after a previous disable.
            let enabled = await self.service.setEnabled(true, id: registration.id, session: session)
            self.isRegistered = enabled.isSuccess
            await self.refreshQuietHours()
            if !enabled.isSuccess { self.fail("Couldn’t enable notifications on this device. Please try again.") }
        }
    }

    @objc private func systemTimezoneChanged() {
        Task { await refresh() }
    }

    public func refreshQuietHours() async {
        guard !isSavingQuietHours, let user = currentUserId,
              let session = await app.sessionManager.sessionToken else { return }
        let generation = quietHoursGeneration
        quietHoursRequest += 1
        let request = quietHoursRequest
        isLoadingQuietHours = true
        let result = await service.preferences(session: session)
        guard currentUserId == user, quietHoursGeneration == generation, quietHoursRequest == request else { return }
        isLoadingQuietHours = false
        switch result {
        case .success(let preferences): quietHours = preferences.quietHours; quietHoursError = nil
        case .failure: quietHoursError = "Your notification schedule couldn’t load. Pull down to refresh."
        }
    }

    @discardableResult public func setQuietHours(_ schedule: PushQuietHours) async -> Bool {
        guard !isSavingQuietHours, let user = currentUserId,
              let session = await app.sessionManager.sessionToken else { return false }
        let generation = quietHoursGeneration
        quietHoursRequest += 1 // Invalidate a read that started before this save.
        isLoadingQuietHours = false
        isSavingQuietHours = true
        let result = await service.setQuietHours(schedule, session: session)
        guard currentUserId == user, quietHoursGeneration == generation else { return false }
        isSavingQuietHours = false
        switch result {
        case .success(let preferences): quietHours = preferences.quietHours; quietHoursError = nil; return true
        case .failure: quietHoursError = "Your schedule wasn’t saved. Check your connection and save again."; return false
        }
    }

    public func didFailToRegister(error: Error) {
        isRegistered = false
        fail("Apple couldn’t register this device for notifications. Please try again.")
    }

    /// Call BEFORE clearing/revoking the user's session. The OS is unregistered
    /// immediately; server cleanup uses the session that created the binding.
    public func deactivateBeforeSignOut() async {
        if signedInAccounts != nil {
            _ = await synchronizeSignedInAccounts([])
            system.removeDeliveredNotifications()
            await clearBadge()
            return
        }
        quietHoursGeneration = UUID(); quietHoursRequest += 1
        quietHours = nil; quietHoursError = nil
        isLoadingQuietHours = false; isSavingQuietHours = false
        currentUserId = nil
        pendingTap = nil
        system.unregister()
        system.removeDeliveredNotifications()
        await removeBinding()
        await clearBadge()
    }

    public func clearBadge() async {
        _ = await setBadgeCount(0)
    }

    /// Set the home-screen icon only. This never marks Inbox items or messages
    /// read. Apps can clear on activation or use their own authoritative count.
    @discardableResult
    public func setBadgeCount(_ count: Int) async -> Bool {
        do {
            try await system.setBadge(max(0, count))
            return true
        } catch {
            logger.error("Could not update the notification badge")
            return false
        }
    }

    /// Resume if an account-deletion attempt failed and the user remains signed in.
    public func resume() async {
        if case .authenticated(let user) = await app.authState.state {
            currentUserId = user.id
            await refresh()
        }
    }

    private func removeBinding() async {
        await operation?.value
        isRegistered = false
        var old = binding
        if old == nil, let saved = defaults.dictionary(forKey: registrationKey),
           let id = saved["id"] as? String, let user = saved["userId"] as? String,
           let remembered = await app.sessionManager.rememberedUser(), remembered.id == user,
           let session = await app.sessionManager.sessionToken {
            old = (id, user, session)
        }
        guard let old else { return }
        let result = await service.unregister(id: old.id, userId: old.userId, originalSession: old.session)
        if result.isSuccess {
            binding = nil
            defaults.removeObject(forKey: registrationKey)
        } else {
            logger.error("Push device cleanup failed; retrying on the next account transition")
            lastError = "This device couldn’t be disconnected from notifications. Please try again when online."
        }
    }

    private func fail(_ message: String) { lastError = message; logger.error(message) }

    /// The app's Keychain account list is the authority. Switching UI accounts
    /// does not remove a binding; explicitly removing an account does.
    @discardableResult public func synchronizeSignedInAccounts(_ accounts: [PushAccountSession]) async -> Bool {
        guard signedInAccounts != nil, accounts.count <= 20,
              Set(accounts.map { $0.userId.lowercased() }).count == accounts.count,
              accounts.allSatisfy({ UUID(uuidString: $0.userId) != nil && !$0.sessionToken.isEmpty }) else {
            fail("Couldn’t update notification accounts. Please try again.")
            return false
        }
        let removedUsers = Set((signedInAccounts ?? []).map { $0.userId.lowercased() })
            .subtracting(accounts.map { $0.userId.lowercased() })
        accountRevision += 1
        hasSynchronizedAccounts = true
        signedInAccounts = accounts
        if !removedUsers.isEmpty { await system.removeDeliveredNotifications(userIds: removedUsers) }
        accountUnreadCounts = accountUnreadCounts.filter { key, _ in accounts.contains { $0.userId.lowercased() == key } }
        await refresh()
        if let pending = pendingTap, !acceptsRecipient(pending) { pendingTap = nil }
        deliverPendingTap()
        await refreshUnreadBadge()
        return lastError == nil
    }

    private func queueAccountSynchronization() async {
        let previous = operation
        let task = Task { [weak self] in
            await previous?.value
            await self?.synchronizeAccountBindings()
        }
        operation = task
        await task.value
    }

    private func synchronizeAccountBindings() async {
        guard let accounts = signedInAccounts else { return }
        let allowed = isEnabled && permission.allowsNotifications
        let wanted = allowed ? accounts : []
        let saved = defaults.dictionary(forKey: registrationKey + ".accounts") as? [String: String] ?? [:]
        for account in accounts {
            let id = account.userId.lowercased()
            if accountBindings[id] == nil, let registration = saved[id] {
                accountBindings[id] = (registration, account.sessionToken)
            }
        }
        isWorking = true
        defer { isWorking = false }
        for (user, old) in accountBindings where !wanted.contains(where: { $0.userId.lowercased() == user }) {
            let removed = await service.unregister(id: old.id, session: old.session)
            if removed.isSuccess { accountBindings.removeValue(forKey: user) }
            else { fail("A notification account couldn’t be disconnected. Please try again when online.") }
        }
        guard allowed, let token = deviceToken, !token.isEmpty else {
            isRegistered = false
            defaults.set(accountBindings.mapValues { $0.id }, forKey: registrationKey + ".accounts")
            return
        }
        let revision = accountRevision
        let users = accounts.map { $0.userId.lowercased() }
        var allRegistered = !accounts.isEmpty
        for account in accounts {
            guard revision == accountRevision, isEnabled else { return }
            let result = await service.register(deviceToken: token, userId: account.userId,
                session: account.sessionToken,
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                osVersion: UIDevice.current.systemVersion, defaultQuietHours: defaultQuietHours,
                deviceAccountUserIds: users, accountLabel: account.label)
            guard case .success(let registration) = result else {
                allRegistered = false
                fail("Some signed-in accounts couldn’t connect for notifications. Please try again.")
                continue
            }
            guard signedInAccounts?.contains(where: { $0 == account }) == true, isEnabled else {
                _ = await service.unregister(id: registration.id, session: account.sessionToken)
                allRegistered = false
                continue
            }
            let enabled = await service.setEnabled(true, id: registration.id, session: account.sessionToken)
            if let old = accountBindings[account.userId.lowercased()], old.id != registration.id {
                let retired = await service.unregister(id: old.id, session: old.session)
                if !retired.isSuccess { logger.error("Previous push token could not be retired after rotation") }
            }
            accountBindings[account.userId.lowercased()] = (registration.id, account.sessionToken)
            allRegistered = allRegistered && enabled.isSuccess
            if !enabled.isSuccess { fail("Some notification accounts couldn’t be enabled. Please try again.") }
        }
        defaults.set(accountBindings.mapValues { $0.id }, forKey: registrationKey + ".accounts")
        if revision == accountRevision { isRegistered = allRegistered }
    }

    /// Counts are read from the server for every saved account. A failed read
    /// preserves its last confirmed count rather than clearing missed activity.
    public func refreshUnreadBadge() async {
        guard let accounts = signedInAccounts else { return }
        badgeRequest += 1
        let request = badgeRequest, revision = accountRevision
        let inbox = NotificationInboxService(client: app.client)
        var counts = accountUnreadCounts
        for account in accounts {
            let result = await inbox.unreadCount(session: account.sessionToken)
            guard revision == accountRevision, request == badgeRequest else { return }
            if case .success(let count) = result { counts[account.userId.lowercased()] = count }
        }
        accountUnreadCounts = counts
        if isEnabled { _ = await setBadgeCount(unreadCount) }
    }

    private func deliverPendingTap() {
        guard isEnabled, let payload = pendingTap, let handler = onNotificationTap, acceptsRecipient(payload) else { return }
        pendingTap = nil
        handler(payload)
    }

    /// Cold-start taps can precede both the Keychain account list and the
    /// app's navigation callback. Retain them until both are available.
    func receiveNotificationTap(_ payload: [AnyHashable: Any]) {
        guard isEnabled else { return }
        if acceptsRecipient(payload) {
            pendingTap = payload
            deliverPendingTap()
        } else if (signedInAccounts != nil && !hasSynchronizedAccounts) || (signedInAccounts == nil && currentUserId == nil) {
            pendingTap = payload
        }
    }

    func acceptsRecipient(_ payload: [AnyHashable: Any]) -> Bool {
        guard let accounts = signedInAccounts else {
            return currentUserId.map { Self.matchesRecipient(payload, userId: $0) } ?? false
        }
        let nested = payload["data"] as? [AnyHashable: Any]
        guard let recipient = (payload["recipient_user_id"] as? String) ?? (nested?["recipient_user_id"] as? String) else {
            return currentUserId != nil
        }
        return accounts.contains { $0.userId.caseInsensitiveCompare(recipient) == .orderedSame }
    }

    static func matchesRecipient(_ payload: [AnyHashable: Any], userId: String) -> Bool {
        guard let recipient = payload["recipient_user_id"] else { return true }
        return recipient as? String == userId
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in
            let matches = acceptsRecipient(notification.request.content.userInfo)
            if isEnabled && matches { onForegroundNotification?(notification.request.content.userInfo) }
            completionHandler(isEnabled && matches ? foregroundPresentationOptions : [])
        }
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
                completionHandler()
                return
            }
            let payload = response.notification.request.content.userInfo
            receiveNotificationTap(payload)
            completionHandler()
        }
    }
}

/// SwiftUI: @UIApplicationDelegateAdaptor(ScaleMulePushAppDelegate.self).
/// Assign pushNotifications early. Apps with their own delegate can instead
/// forward the two APNs callbacks directly to PushNotifications.
@MainActor public final class ScaleMulePushAppDelegate: NSObject, UIApplicationDelegate {
    public var pushNotifications: PushNotifications? {
        didSet {
            pushNotifications?.install()
            if let pendingToken { pushNotifications?.didRegister(deviceToken: pendingToken); self.pendingToken = nil }
        }
    }
    private var pendingToken: Data?
    public func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if let pushNotifications { pushNotifications.didRegister(deviceToken: deviceToken) }
        else { pendingToken = deviceToken }
    }
    public func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        pushNotifications?.didFailToRegister(error: error)
    }
}
#endif
