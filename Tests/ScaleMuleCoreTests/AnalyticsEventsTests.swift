import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore

final class AnalyticsEventsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "analytics-\(UUID().uuidString)")!
    }

    /// The analytics service reads `event_name` (an event named under `event` is refused),
    /// and counts a User-Agent with "scalemule-sdk" as automated traffic.
    func testABatchIsSentInTheServicesShapeWithTheAppsUserAgent() async throws {
        let (app, _) = createTestClient()
        let sent = expectation(description: "batch sent")
        nonisolated(unsafe) var body: [String: Any] = [:]
        nonisolated(unsafe) var agent = ""
        nonisolated(unsafe) var path = ""
        MockURLProtocol.requestHandler = { request in
            path = request.url?.path ?? ""
            agent = request.value(forHTTPHeaderField: "User-Agent") ?? ""
            let data = request.httpBody ?? request.httpBodyStream.map { stream in
                stream.open(); defer { stream.close() }
                var out = Data(); var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; out.append(buf, count: n) }
                return out
            } ?? Data()
            body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            sent.fulfill()
            return TestFixtures.envelopedResponse(json: "{\"tracked\": 1}")
        }
        defer { MockURLProtocol.requestHandler = nil }

        let events = AnalyticsEvents(client: app.client, defaults: freshDefaults())
        events.emit("game.opened", ["game": "zenmath", "streak": 3, "skipped": nil])
        try await Task.sleep(nanoseconds: 200_000_000)
        await events.flush()
        await fulfillment(of: [sent], timeout: 5)

        XCTAssertEqual(path, "/v1/analytics/v2/events/batch")
        XCTAssertFalse(agent.lowercased().contains("scalemule-sdk"), agent)
        XCTAssertFalse(agent.lowercased().contains("synthetic"), agent)
        let first = try XCTUnwrap((body["events"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["event_name"] as? String, "game.opened")
        XCTAssertNil(first["event"], "the service does not read `event`")
        XCTAssertNotNil(first["client_timestamp"] as? String)
        XCTAssertNotNil(first["anonymous_id"] as? String)
        XCTAssertNotNil(first["session_id"] as? String)
        XCTAssertNotNil(first["os"] as? String)
        let properties = try XCTUnwrap(first["properties"] as? [String: Any])
        XCTAssertEqual(properties["platform"] as? String, "ios")
        XCTAssertEqual(properties["streak"] as? Int, 3)
        XCTAssertNil(properties["skipped"])
    }

    func testTheAnonymousIdStaysAndTheSessionRotatesAfterThirtyQuietMinutes() async {
        let (app, _) = createTestClient()
        let defaults = freshDefaults()
        let events = AnalyticsEvents(client: app.client, defaults: defaults)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = await events.identity(now: start)
        let soon = await events.identity(now: start.addingTimeInterval(20 * 60))
        let later = await events.identity(now: start.addingTimeInterval(20 * 60 + 31 * 60))
        XCTAssertEqual(first.anonymousId, soon.anonymousId)
        XCTAssertEqual(first.sessionId, soon.sessionId, "20 minutes apart is one session")
        XCTAssertEqual(first.anonymousId, later.anonymousId)
        XCTAssertNotEqual(soon.sessionId, later.sessionId, "31 quiet minutes start a new session")
        // A new app install (new defaults) is a new anonymous id.
        let other = await AnalyticsEvents(client: app.client, defaults: freshDefaults()).identity(now: start)
        XCTAssertNotEqual(other.anonymousId, first.anonymousId)
    }

    func testAKnownPersonsEventCarriesTheirUserIdOutsideProperties() {
        let identity = AnalyticsEvents.Identity(anonymousId: "install-1", sessionId: "visit-1")
        let device = AnalyticsEvents.Device(os: "iOS", osVersion: "26.2", model: "iPhone", type: "mobile")
        let payload = AnalyticsEvents.payload(
            name: "post_published", properties: [:], timestamp: "2026-12-09T21:00:00Z",
            identity: identity, device: device, userId: "019b0000-0000-7000-8000-000000000011"
        )
        XCTAssertEqual(payload["user_id"] as? String, "019b0000-0000-7000-8000-000000000011")
        XCTAssertNil((payload["properties"] as? [String: Any])?["user_id"])
        let anonymous = AnalyticsEvents.payload(
            name: "first_open", properties: [:], timestamp: "2026-12-09T21:00:00Z",
            identity: identity, device: device
        )
        XCTAssertNil(anonymous["user_id"])
    }

    func testTheUserAgentNamesTheAppNotTheSDK() {
        let device = AnalyticsEvents.Device(os: "iOS", osVersion: "26.2", model: "iPhone18,2", type: "mobile")
        let agent = AnalyticsEvents.userAgent(bundle: .main, device: device)
        XCTAssertTrue(agent.contains("iOS/26.2"), agent)
        XCTAssertTrue(agent.contains("iPhone18,2"), agent)
        XCTAssertFalse(agent.lowercased().contains("scalemule-sdk"), agent)
    }

    func testFailedBatchSurvivesRestartAndIsRemovedOnlyAfterSuccess() async {
        let (app, session) = createTestClient()
        let defaults = freshDefaults()
        let firstAttempt = expectation(description: "failed request")
        let retry = expectation(description: "retried request")
        nonisolated(unsafe) var attempts = 0
        MockURLProtocol.requestHandler = { _ in
            attempts += 1
            if attempts == 1 {
                firstAttempt.fulfill()
                return TestFixtures.mockResponse(statusCode: 503, json: #"{"error":"unavailable"}"#)
            }
            retry.fulfill()
            return TestFixtures.envelopedResponse(json: "{\"tracked\": 1}")
        }
        defer { MockURLProtocol.requestHandler = nil }

        let events = AnalyticsEvents(client: app.client, defaults: defaults)
        events.emit("post_published", ["media_type": "photo"])
        for _ in 0..<30 {
            if await events.pendingCount == 1 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        await events.flush()
        await fulfillment(of: [firstAttempt], timeout: 5)
        let retainedCount = await events.pendingCount
        XCTAssertEqual(retainedCount, 1)

        let otherApp = ScaleMuleApp(
            config: Configuration(apiKey: "pk_test_other", environment: .development, maxRetries: 0),
            urlSession: session
        )
        let otherTenantCount = await AnalyticsEvents(client: otherApp.client, defaults: defaults).pendingCount
        XCTAssertEqual(otherTenantCount, 0, "queued events must not cross app API keys")

        let restored = AnalyticsEvents(client: app.client, defaults: defaults)
        await fulfillment(of: [retry], timeout: 5)
        for _ in 0..<30 {
            if await restored.pendingCount == 0 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let restoredCount = await restored.pendingCount
        XCTAssertEqual(restoredCount, 0)
        XCTAssertNil(defaults.data(forKey: AnalyticsEvents.pendingEventsKey(for: app.client)).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]]
        }?.first)
    }

    func testBufferedEventsKeepTheirOriginalSessionIdentity() async throws {
        let (app, _) = createTestClient()
        let defaults = freshDefaults()
        let sent = expectation(description: "two sessions sent")
        nonisolated(unsafe) var batches: [[String: Any]] = []
        MockURLProtocol.requestHandler = { request in
            let data = request.httpBody ?? request.httpBodyStream.map { stream in
                stream.open(); defer { stream.close() }
                var out = Data(); var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    out.append(buf, count: n)
                }
                return out
            } ?? Data()
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            batches = body?["events"] as? [[String: Any]] ?? []
            sent.fulfill()
            return TestFixtures.envelopedResponse(json: "{\"tracked\": 2}")
        }
        defer { MockURLProtocol.requestHandler = nil }

        let events = AnalyticsEvents(client: app.client, defaults: defaults)
        events.emit("session_start")
        for _ in 0..<30 {
            if await events.pendingCount == 1 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        defaults.set(Date().addingTimeInterval(-31 * 60), forKey: AnalyticsEvents.lastEventKey)
        events.emit("post_published")
        for _ in 0..<30 {
            if await events.pendingCount == 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        await events.flush()
        await fulfillment(of: [sent], timeout: 5)
        XCTAssertEqual(batches.count, 2)
        XCTAssertNotEqual(batches[0]["session_id"] as? String, batches[1]["session_id"] as? String)
        XCTAssertEqual(batches[0]["anonymous_id"] as? String, batches[1]["anonymous_id"] as? String)
    }
}

extension AnalyticsEventsTests {
    func testRevocationPurgesQueueAndInstallationBeforeNextGrant() async throws {
        let (app, _) = createTestClient()
        let store = freshDefaults()
        let gate = AnalyticsPermission(client: app.client, revision: "1", defaults: store) { true }
        let queue = AnalyticsEvents(client: app.client, flushAfterSeconds: 3600, defaults: store, permission: gate)
        await queue.recordUsage("app_viewed", fields: [:], userId: nil, at: Date(), elapsed: nil)
        let denied = await queue.pendingCount
        XCTAssertEqual(denied, 0)
        XCTAssertNil(store.string(forKey: AnalyticsEvents.anonymousIdKey))
        gate.choose(until: Date().addingTimeInterval(60))
        let old = await queue.identity()
        await queue.recordUsage("app_viewed", fields: [:], userId: nil, at: Date(), elapsed: nil)
        await queue.recordUsage("app_viewed", fields: [:], userId: nil, at: Date(), elapsed: nil)
        let permitted = await queue.pendingCount
        XCTAssertEqual(permitted, 3)
        gate.choose(until: nil)
        await queue.flush()
        let revoked = await queue.pendingCount
        XCTAssertEqual(revoked, 0)
        XCTAssertNil(store.string(forKey: AnalyticsEvents.anonymousIdKey))
        gate.choose(until: Date().addingTimeInterval(60))
        let fresh = await queue.identity()
        XCTAssertNotEqual(fresh.anonymousId, old.anonymousId)
        XCTAssertNotEqual(fresh.sessionId, old.sessionId)
        gate.choose(until: nil)
        await queue.refreshPermission()
    }

    func testExpiredOrChangedPolicyNeverRestoresQueue() async throws {
        let (app, _) = createTestClient()
        let store = freshDefaults()
        let gate = AnalyticsPermission(client: app.client, revision: "1", defaults: store) { true }
        gate.choose(until: Date().addingTimeInterval(60))
        let queue = AnalyticsEvents(client: app.client, flushAfterSeconds: 3600, defaults: store, permission: gate)
        await queue.recordUsage("app_viewed", fields: [:], userId: nil, at: Date(), elapsed: nil)
        let revised = AnalyticsPermission(client: app.client, revision: "2", defaults: store) { true }
        XCTAssertFalse(revised.allowed)
        let after = AnalyticsEvents(client: app.client, defaults: store, permission: revised)
        let count = await after.pendingCount
        XCTAssertEqual(count, 0)
        revised.choose(until: Date().addingTimeInterval(-60))
        XCTAssertFalse(revised.allowed)
        await queue.refreshPermission()
    }

    func testProductMeasurementPreservesOtherQueuesAndDropsStaleAndIdentifiedRecords() async {
        let (app, _) = createTestClient()
        let store = freshDefaults()
        let primary = AnalyticsEvents.pendingEventsKey(for: app.client)
        let unrelated = Data("preserve".utf8)
        store.set(unrelated, forKey: primary)
        let gate = AnalyticsPermission(client: app.client, revision: "1", defaults: store) { true }
        gate.choose(until: Date().addingTimeInterval(60))
        let queue = AnalyticsEvents(client: app.client, flushAfterSeconds: 3600, defaults: store, permission: gate)
        await queue.recordUsage("photo_zoomed", fields: [:], userId: nil, at: Date().addingTimeInterval(-8 * 86400), elapsed: nil)
        await queue.recordUsage("renewal_reviewed", fields: [:], userId: "unexpected", at: Date(), elapsed: nil)
        await queue.flush()
        let health = await queue.health
        XCTAssertEqual(health.expired, 1)
        XCTAssertEqual(health.rejected, 1)
        XCTAssertEqual(store.data(forKey: primary), unrelated)
        let upgrade = AnalyticsPermission(client: app.client, revision: "1", defaults: store, replacesLegacyQueue: true) { true }
        _ = AnalyticsEvents(client: app.client, defaults: store, permission: upgrade)
        XCTAssertNil(store.data(forKey: primary))
    }
}
