#if os(iOS)
import UIKit
import XCTest
import ScaleMuleCommunityMaps
import ScaleMuleTestHelpers

final class MapMediaDeliveryTests: XCTestCase {
    @MainActor
    func testVisibleCardsReuseTheNextThreeDistinctPreparedCovers() async throws {
        let device = ProcessInfo.processInfo
        guard !device.isLowPowerModeEnabled, device.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
            throw XCTSkip("Lookahead yields to device power and temperature limits")
        }
        let ids = (0..<4).map { _ in UUID().uuidString }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80))
        let data = renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        }
        let hits = expectation(description: "three covers")
        hits.expectedFulfillmentCount = 3
        hits.assertForOverFulfill = true
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(ids.prefix(3).contains(url.lastPathComponent))
            hits.fulfill()
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                  headerFields: ["Content-Type": "image/jpeg"])), data)
        }
        defer { MockURLProtocol.requestHandler = nil }
        let (app, _) = createTestClient()
        let store = MapMediaStore(service: CommunityMapsService(app: app, collection: "feed-test"))
        await store.prepareImages([ids[0]] + ids, maxPixel: 64)
        for id in ids.prefix(3) {
            let warmed = try XCTUnwrap(store.ready(id, maxPixel: 64))
            let visible = await store.image(id, maxPixel: 64)
            XCTAssertTrue(warmed === visible)
            XCTAssertEqual(warmed.cgImage?.width, 64)
        }
        XCTAssertNil(store.ready(ids[3], maxPixel: 64))
        await fulfillment(of: [hits], timeout: 2)
    }
}
#endif
