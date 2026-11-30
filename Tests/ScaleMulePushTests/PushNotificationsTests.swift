#if canImport(UIKit)
import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMulePush

@MainActor private final class TestPushSystem: PushSystem {
    var status: PushPermission = .notDetermined
    var requestCalls = 0
    var permissionResult = true
    var registrations = 0
    var unregistrations = 0
    var badges: [Int] = []
    var clearedRecipients: Set<String> = []
    func permission() async -> PushPermission { status }
    func requestPermission() async throws -> Bool { requestCalls += 1; status = permissionResult ? .authorized : .denied; return permissionResult }
    func register() { registrations += 1 }
    func unregister() { unregistrations += 1 }
    func removeDeliveredNotifications() {}
    func removeDeliveredNotifications(userIds: Set<String>) async { clearedRecipients.formUnion(userIds) }
    func setBadge(_ count: Int) async throws { badges.append(count) }
}

@MainActor final class PushNotificationsTests: XCTestCase {
    private func makePush(_ system: TestPushSystem) -> PushNotifications {
        let (app, _) = createTestClient()
        return PushNotifications(app: app, system: system,
            defaults: UserDefaults(suiteName: "push-tests-\(UUID().uuidString)")!)
    }

    func testRefreshNeverPromptsOrRegistersWithoutOptInAndSignIn() async {
        let system = TestPushSystem()
        let push = makePush(system)
        await push.refresh()
        XCTAssertEqual(system.requestCalls, 0)
        XCTAssertEqual(system.registrations, 0)
        XCTAssertFalse(push.isEnabled)
        XCTAssertFalse(push.isRegistered)
    }

    func testExistingSystemPermissionIsAdoptedButAnExplicitLocalOptOutIsPreserved() async {
        let system = TestPushSystem(); system.status = .authorized
        let push = makePush(system)
        await push.refresh()
        XCTAssertTrue(push.isEnabled)
        XCTAssertEqual(system.requestCalls, 0)
        await push.setEnabled(false)
        await push.refresh()
        XCTAssertFalse(push.isEnabled)
        XCTAssertEqual(system.requestCalls, 0)
    }

    func testAllowingNotificationsInSystemSettingsRecoversFromDenialButKeepsTheAppsOwnOffSwitch() async {
        let system = TestPushSystem(); system.permissionResult = false
        let push = makePush(system)
        let allowed = await push.requestAuthorization()
        XCTAssertFalse(allowed)
        XCTAssertFalse(push.isEnabled)
        system.status = .authorized
        await push.refresh()
        XCTAssertTrue(push.isEnabled)
        XCTAssertEqual(system.requestCalls,1)
        await push.setEnabled(false)
        system.status = .denied
        await push.refresh()
        system.status = .authorized
        await push.refresh()
        XCTAssertFalse(push.isEnabled)
        XCTAssertEqual(system.requestCalls,1)
    }

    func testExplicitPermissionRequestsThenRevokedPermissionDoesNotReprompt() async {
        let system = TestPushSystem()
        let push = makePush(system)
        let granted = await push.requestAuthorization()
        XCTAssertTrue(granted)
        XCTAssertTrue(push.isEnabled)
        XCTAssertEqual(system.requestCalls, 1)
        XCTAssertEqual(system.registrations, 0) // Still not signed in.
        system.status = .denied
        await push.refresh()
        XCTAssertEqual(push.permission, .denied)
        XCTAssertEqual(system.requestCalls, 1)
        XCTAssertFalse(push.isRegistered)
    }

    func testDisableAndSignOutUnregisterTheOSAndClearBadge() async {
        let system = TestPushSystem()
        let push = makePush(system)
        _ = await push.requestAuthorization()
        await push.setEnabled(false)
        XCTAssertFalse(push.isEnabled)
        XCTAssertEqual(system.badges.last, 0)
        let count = system.unregistrations
        await push.deactivateBeforeSignOut()
        XCTAssertGreaterThan(system.unregistrations, count)
        XCTAssertFalse(push.isRegistered)
    }

    func testAnUnsolicitedTokenCallbackDoesNotRegisterAnAnonymousDevice() async {
        let system = TestPushSystem()
        let push = makePush(system)
        push.didRegister(deviceToken: Data([0, 1, 255]))
        await Task.yield()
        XCTAssertFalse(push.isRegistered)
        XCTAssertFalse(push.isWorking)
        XCTAssertNil(push.lastError)
    }

    func testSettingAndClearingBadgeDoesNotChangeNotificationPermission() async {
        let system = TestPushSystem()
        let push = makePush(system)
        let updated = await push.setBadgeCount(8)
        XCTAssertTrue(updated)
        await push.clearBadge()
        _ = await push.setBadgeCount(-3)
        XCTAssertEqual(system.badges, [8, 0, 0])
        XCTAssertEqual(system.requestCalls, 0)
        XCTAssertEqual(system.registrations, 0)
    }

    func testManagedBindingsKeepBothAccountsThenRemoveOnlyTheSignedOutAccount() async {
        let (app, _) = createTestClient()
        let system = TestPushSystem()
        let push = PushNotifications(app: app, system: system,
            defaults: UserDefaults(suiteName: "managed-push-\(UUID().uuidString)")!, managesMultipleAccounts: true)
        let a = "019b0000-0000-7000-8000-000000000002"
        let b = "019b0000-0000-7000-8000-000000000003"
        let registrationA = "019b0000-0000-7000-8000-000000000004"
        let registrationB = "019b0000-0000-7000-8000-000000000005"
        var registered: [String] = []
        var removed: [String] = []
        MockURLProtocol.requestHandler = { request in
            let session = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let isA = session == "Bearer session-a"
            if request.httpMethod == "POST" {
                let body = self.bodyJSON(request)!
                XCTAssertEqual(Set(body["device_account_user_ids"] as? [String] ?? []), Set(removed.isEmpty ? [a, b] : [b]))
                XCTAssertNil(body["user_id"])
                registered.append(isA ? a : b)
                return TestFixtures.envelopedResponse(json: """
                {"id":"\(isA ? registrationA : registrationB)","user_id":"\(isA ? a : b)","platform":"ios","is_active":true,"notifications_enabled":true}
                """)
            }
            if request.httpMethod == "DELETE" {
                removed.append(request.url!.lastPathComponent)
                XCTAssertEqual(session, "Bearer session-a")
                return TestFixtures.mockResponse(statusCode: 204, json: "")
            }
            if request.httpMethod == "PUT" { return TestFixtures.mockResponse(statusCode: 204, json: "") }
            return TestFixtures.envelopedResponse(json: isA ? "{\"count\":2}" : "{\"count\":3}")
        }
        _ = await push.requestAuthorization()
        let accounts = [PushAccountSession(userId: a, sessionToken: "session-a"), PushAccountSession(userId: b, sessionToken: "session-b")]
        _ = await push.synchronizeSignedInAccounts(accounts)
        push.didRegister(deviceToken: Data([0,1,255]))
        await Task.yield()
        _ = await push.synchronizeSignedInAccounts(accounts)
        XCTAssertEqual(Set(registered), Set([a,b]))
        XCTAssertTrue(removed.isEmpty)
        XCTAssertTrue(push.acceptsRecipient(["recipient_user_id":a]))
        XCTAssertTrue(push.acceptsRecipient(["recipient_user_id":b.uppercased()]))
        XCTAssertFalse(push.acceptsRecipient(["recipient_user_id":"019b0000-0000-7000-8000-000000000009"]))
        XCTAssertEqual(push.unreadCount, 5)
        let unregistrations = system.unregistrations
        _ = await push.synchronizeSignedInAccounts([accounts[1]])
        XCTAssertEqual(system.unregistrations, unregistrations)
        XCTAssertEqual(system.clearedRecipients,Set([a]))
        XCTAssertEqual(removed, [registrationA])
        XCTAssertFalse(push.acceptsRecipient(["recipient_user_id":a]))
        XCTAssertTrue(push.acceptsRecipient(["recipient_user_id":b]))
        XCTAssertEqual(push.unreadCount, 3)
        XCTAssertEqual(system.badges.last, 3)
    }

    func testColdStartTapWaitsForBothSavedAccountsAndTheAppsNavigationHandler() async {
        let (app, _) = createTestClient()
        let system = TestPushSystem(); system.status = .authorized
        let push = PushNotifications(app: app, system: system,
            defaults: UserDefaults(suiteName: "cold-push-\(UUID().uuidString)")!, managesMultipleAccounts:true)
        MockURLProtocol.requestHandler = { _ in TestFixtures.envelopedResponse(json:"{\"count\":0}") }
        await push.refresh()
        let user = "019b0000-0000-7000-8000-000000000002"
        push.receiveNotificationTap(["recipient_user_id":user,"conversation_id":"conversation"])
        _ = await push.synchronizeSignedInAccounts([PushAccountSession(userId:user,sessionToken:"own-session")])
        var opened:[String]=[]
        push.onNotificationTap = { payload in opened.append(payload["conversation_id"] as! String) }
        XCTAssertEqual(opened,["conversation"])
        push.receiveNotificationTap(["recipient_user_id":"019b0000-0000-7000-8000-000000000009","conversation_id":"wrong-account"])
        XCTAssertEqual(opened,["conversation"])
    }

    func testAnotherAccountsNotificationCannotOpenTheCurrentAccount() {
        XCTAssertFalse(PushNotifications.matchesRecipient(["recipient_user_id": "other"], userId: "me"))
        XCTAssertFalse(PushNotifications.matchesRecipient(["recipient_user_id": 42], userId: "me"))
        XCTAssertTrue(PushNotifications.matchesRecipient(["recipient_user_id": "me"], userId: "me"))
        XCTAssertTrue(PushNotifications.matchesRecipient(["post_id": "p1"], userId: "me"))
    }
}
#endif
