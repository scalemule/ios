#if os(iOS)
import XCTest
@testable import TapCactusKit
import UIKit

final class FullScreenTests: XCTestCase {
    @MainActor func testExplicitOpportunityIsRequired() {
        XCTAssertTrue(TapCactusFullScreen.accepts(.interstitial, during: .betweenActivities))
        XCTAssertTrue(TapCactusFullScreen.accepts(.appOpen, during: .returningToLoadingScreen))
        XCTAssertFalse(TapCactusFullScreen.accepts(.interstitial, during: .returningToLoadingScreen))
        XCTAssertFalse(TapCactusFullScreen.accepts(.appOpen, during: .betweenActivities))
    }

    @MainActor func testInactiveHostAndNoConsentNeverPresentOrLoad() async throws {
        Wire.sent = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        let client = TapCactus(app: UUID().uuidString, testing: nil,
                               base: try XCTUnwrap(URL(string: "https://ads.example.test")),
                               session: URLSession(configuration: config), permitted: { false })
        let ad = TapCactusFullScreen(client: client, kind: .interstitial, screen: "results")
        ad.load()
        let host = UIViewController()
        XCTAssertFalse(ad.show(from: host, during: .betweenActivities,
                               onReportFailure: { _ in XCTFail() }, onDismiss: { XCTFail() }))
        let image = await client.picture(try XCTUnwrap(URL(string: "https://ads.example.test/image")))
        XCTAssertNil(image)
        XCTAssertTrue(Wire.sent.isEmpty)
        XCTAssertNil(host.presentedViewController)
    }
}
#endif
