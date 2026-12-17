import Foundation
import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore

final class AppUsageTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "usage-\(UUID().uuidString)"))
    }

    func testOnlyOptedInCampaignRoutesAndTags() throws {
        func parse(_ raw: String) throws -> AppCampaign? {
            AppCampaign(url: try XCTUnwrap(URL(string: raw)), webHosts: ["site.test"], appScheme: "paw")
        }
        let tags = "?utm_source=BRIEF&utm_medium=email&utm_campaign=spring_1"
        let campaign = try XCTUnwrap(parse("paw://open" + tags))
        XCTAssertEqual(campaign.source, "brief")
        XCTAssertEqual(campaign.medium, "email")
        XCTAssertEqual(try parse("https://site.test/open" + tags), campaign)
        for route in ["http://site.test/", "https://site.test.evil/", "paw://sign-in",
                      "https://site.test/reset-password", "paw://pet-invite"] {
            XCTAssertNil(try parse(route + tags))
        }
        for suffix in ["&utm_source=another", "&token=private", "#secret", "🐾", "Ж", "你", "e\u{301}"] {
            XCTAssertNil(try parse("paw://open" + tags + suffix))
        }
    }

    @MainActor
    func testElapsedScreenSplitsBackgroundSuspensionAndPartialReceipt() async throws {
        let (app, _) = createTestClient()
        let store = try defaults()
        let queue = AnalyticsEvents(client: app.client, flushAfterSeconds: 60, defaults: store)
        var uptime = 100.0
        let usage = AppUsage(events: queue, metadata: ["app_version": "1.0.3"], uptime: { uptime })
        var received: [[String: Any]] = []
        MockURLProtocol.requestHandler = { request in
            let data = request.httpBody ?? request.httpBodyStream.map { stream in
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 2048)
                var data = Data()
                while stream.hasBytesAvailable {
                    let n = stream.read(&bytes, maxLength: bytes.count)
                    if n <= 0 { break }
                    data.append(bytes, count: n)
                }
                return data
            } ?? Data()
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            received = body?["events"] as? [[String: Any]] ?? []
            return TestFixtures.envelopedResponse(json: #"{"tracked":5,"retry_indices":[3]}"#)
        }
        defer { MockURLProtocol.requestHandler = nil }
        XCTAssertTrue(usage.resume())
        usage.viewed("feed")
        uptime += 5
        XCTAssertFalse(usage.resume())
        let overlay = UUID()
        usage.presented("pets", id: overlay)
        uptime += 12
        usage.dismissed(id: overlay)
        usage.pause()
        uptime += 600
        usage.pause()
        usage.resume()
        uptime += 82
        usage.checkpoint()
        usage.opened(try XCTUnwrap(AppCampaign(source: "mail", medium: "email", campaign: "launch")))
        usage.pause()
        await usage.flush()
        XCTAssertEqual(received.compactMap { $0["event_name"] as? String },
                       ["page_viewed", "app_engaged", "page_viewed", "app_engaged", "page_viewed", "campaign_opened"])
        XCTAssertEqual(received.compactMap { $0["session_duration_seconds"] as? Int }, [0,5,5,17,17,17])
        XCTAssertEqual(received.last?["utm_source"] as? String, "mail")
        XCTAssertNil(received.first?["utm_source"])
        let props = received.compactMap { $0["properties"] as? [String: Any] }
        XCTAssertEqual(props.compactMap { $0["active_ms"] as? Int }, [5000,12000])
        XCTAssertEqual(props.compactMap { $0["screen_name"] as? String }, ["feed","feed","pets","pets","feed"])
        let pending = await queue.pendingCount
        XCTAssertEqual(pending, 1)
        let data = try XCTUnwrap(store.data(forKey: AnalyticsEvents.pendingEventsKey(for: app.client)))
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual((kept.first?["id"] as? String)?.lowercased(), received.dropFirst(3).first?["client_event_id"] as? String)
    }

    func testAutomaticFirstOpenAndScopedInstallations() async throws {
        let (app, session) = createTestClient()
        let store = try defaults()
        let queue = AnalyticsEvents(client: app.client, flushAfterSeconds: 60, defaults: store)
        for _ in 0..<2 {
            await queue.recordUsage("app_viewed", fields: [:], userId: nil, at: Date(), elapsed: nil)
        }
        let data = try XCTUnwrap(store.data(forKey: AnalyticsEvents.pendingEventsKey(for: app.client)))
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["name"] as? String }, ["app_viewed","app_first_viewed","app_viewed"])
        let otherApp = ScaleMuleApp(
            config: Configuration(apiKey: "pk_test_other", environment: .development, maxRetries: 0),
            urlSession: session
        )
        let me = await queue.identity()
        let other = await AnalyticsEvents(client: otherApp.client, defaults: store).identity()
        XCTAssertNotEqual(me.anonymousId, other.anonymousId)
        XCTAssertNotEqual(me.sessionId, other.sessionId)
    }

    func testAppleAttributionOnlyIncludesPositiveNonDeveloperClaims() throws {
        func parse(_ raw: String) throws -> [String: String]? {
            try JSONDecoder().decode(AppleAdsMeasurement.self, from: Data(raw.utf8)).fields
        }
        XCTAssertNil(try parse(#"{"attribution":false}"#))
        XCTAssertNil(try parse(#"{"attribution":true,"campaignId":1234567890,"orgId":1234567890,"conversionType":"Download"}"#))
        let claim = try parse(#"{"attribution":true,"campaignId":42,"orgId":43,"conversionType":"Download","claimType":"Click","countryOrRegion":"US"}"#)
        XCTAssertEqual(claim?["utm_campaign"], "42")
        XCTAssertEqual(claim?["claim_type"], "Click")
        XCTAssertNil(claim?["countryOrRegion"])
        XCTAssertNil(claim?["orgId"])
    }

    func testSharedFeedWriterAndIsolation() {
        let (app, _) = createTestClient()
        let first = AnalyticsEvents.shared(client: app.client)
        XCTAssertTrue(first === AnalyticsEvents.shared(client: app.client))
    }
}
