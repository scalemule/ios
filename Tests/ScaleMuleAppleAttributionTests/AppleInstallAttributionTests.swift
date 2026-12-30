import XCTest
@testable import ScaleMuleAppleAttribution

final class AppleInstallAttributionTests: XCTestCase {
    @MainActor func testUpgradesAndOldPurchasesAreIneligible() async {
        XCTAssertFalse(Registration.eligible(original: "22", current: "23", age: 20))
        XCTAssertFalse(Registration.eligible(original: "", current: "", age: 20))
        XCTAssertFalse(Registration.eligible(original: "23", current: "23", age: -301))
        XCTAssertTrue(Registration.eligible(original: "23", current: "23", age: -300))
        XCTAssertTrue(Registration.eligible(original: "23", current: "23", age: 86399))
        XCTAssertFalse(Registration.eligible(original: "23", current: "23", age: 86400))
    }

    @MainActor func testConcurrentScenesAndRetryBudget() async {
        let state = Registration()
        for _ in 1...3 {
            XCTAssertTrue(state.begin())
            XCTAssertFalse(state.begin())
            state.finish()
        }
        XCTAssertFalse(state.begin())
    }
}
