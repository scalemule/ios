import XCTest
import ScaleMuleEngagement

final class GiftHistoryTests: XCTestCase {
    func testOnlyCommittedReceipts() throws {
        let valid = #"{"orders":[{"id":"01933165-a66a-7b95-b284-0a223a0f5d6d","status":"pending","label":"Club 東京 🎁","source_unit":"EARN","target_unit":"GAME","cost":10,"quantity":25}],"received":[{"id":"01933165-a66a-7b95-b284-0a223a0f5d6d","label":"Garden","target_unit":"GAME","quantity":25,"settled_at":"2026-12-30T20:00:00.123Z"}]}"#
        func read(_ text: String) throws -> GiftHistory {
            try JSONDecoder().decode(GiftHistory.self, from: Data(text.utf8))
        }
        XCTAssertEqual(try read(valid).orders.first?.status, .pending)
        XCTAssertEqual(try read(valid).received.first?.quantity, 25)
        XCTAssertThrowsError(try read(valid.replacingOccurrences(of: "2026-", with: "invalid-")))
        XCTAssertThrowsError(try read(valid.replacingOccurrences(of: "pending", with: "preview")))
        XCTAssertThrowsError(try read(valid.replacingOccurrences(of: "GAME", with: "ИГРА")))
        XCTAssertThrowsError(try read(valid.replacingOccurrences(of: ":25", with: ":-1")))
    }
}
