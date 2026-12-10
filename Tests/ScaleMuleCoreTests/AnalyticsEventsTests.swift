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
}
