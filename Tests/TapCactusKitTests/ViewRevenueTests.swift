import XCTest
@testable import TapCactusKit

final class ViewRevenueTests: XCTestCase {
    @MainActor func testBoundToOneAcceptedShowingAndNeverOnRetriesOrOtherEvents() async throws {
        let delivery = UUID()
        let showing = UUID()
        let base = try XCTUnwrap(URL(string: "https://ads.example.test"))
        let reply = """
        {"delivery_id":"\(delivery)","showing_id":"\(showing)","currency":"USD","micros":5600,"precision":"estimated","basis":"view_list_rate"}
        """
        let adResult = """
        {"ads":{"feed_card":{"id":"\(delivery)","advertiser":"Publisher","label":"Advertisement","headline":"News","button":"Read","link":"https://ads.example.test/api/v1/app/go/item"}}}
        """
        Wire.sent = []
        Wire.answer = { req, _ in (200, req.url?.path.hasSuffix("/ads") == true ? adResult : reply) }
        var revenue: [TapCactusViewRevenue] = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        let ads = TapCactus(app: UUID().uuidString, testing: nil, base: base,
                            session: URLSession(configuration: config), retries: [0],
                            onRevenue: { revenue.append($0) })
        let loaded = await ads.ads(for: ["feed_card"], screen: "feed")
        let ad = try XCTUnwrap(loaded["feed_card"])
        await ads.report(.shown, of: ad, showing: showing)
        XCTAssertNil(Wire.sent.last?.1["estimate"])
        await ads.report(.viewed, of: ad, showing: UUID())
        XCTAssertTrue(revenue.isEmpty)
        XCTAssertEqual(Wire.sent.last?.1["estimate"] as? Bool, true)
        Wire.answer = { _, _ in (503, reply) }
        await ads.report(.viewed, of: ad, showing: showing)
        XCTAssertTrue(revenue.isEmpty)
        Wire.answer = { _, _ in (200, reply) }
        await ads.report(.viewed, of: ad, showing: showing)
        await ads.report(.viewed, of: ad, showing: showing)
        XCTAssertEqual(revenue.count, 1)
        XCTAssertEqual(revenue.first?.micros, 5600)
        XCTAssertEqual(revenue.first?.placement, "feed_card")
        XCTAssertEqual(revenue.first?.deliveryID, delivery)
        XCTAssertEqual(revenue.first?.showingID, showing)
        for invalid in ["USD", "estimated", "view_list_rate", "5600", delivery.uuidString] {
            let data = Data(reply.replacingOccurrences(of: invalid, with: invalid == "5600" ? "0" : "invalid").utf8)
            XCTAssertNil(TapCactusViewRevenue(data: data, delivery: delivery, showing: showing, space: ad.space))
        }
    }
}
