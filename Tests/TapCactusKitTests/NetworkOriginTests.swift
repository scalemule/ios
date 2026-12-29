import XCTest
@testable import TapCactusKit

final class NetworkOriginTests: XCTestCase {
    func testIndependentPublisherGatewaysAndLimits() throws {
        let id = UUID()
        let a = TapCactus(app: id.uuidString)
        XCTAssertEqual(a.networkOrigin, TapCactus.site)
        let b = try XCTUnwrap(TapCactus(app: id.uuidString, networkOrigin: XCTUnwrap(URL(string: "https://offers.example/"))))
        XCTAssertEqual(b.networkOrigin.absoluteString, "https://offers.example")
        XCTAssertNotEqual(SeenToday.file(of: id), SeenToday.file(of: id, network: b.networkOrigin))
        for raw in ["http://offers.example", "https://offers.example/login", "https://user@offers.example",
                    "https://offers.example?q=x", "https://offers.example:1234", "https://offers.example/#x", "https://offers..example"] {
            XCTAssertNil(TapCactus(app: id.uuidString, networkOrigin: try XCTUnwrap(URL(string: raw))))
        }
    }
}
