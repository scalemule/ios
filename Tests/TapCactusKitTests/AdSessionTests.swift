import XCTest
@testable import TapCactusKit

final class AdSessionTests: XCTestCase {
    func testAdCountsDoNotNeedOptionalAnalytics() {
        for listed in [false,true] {
            XCTAssertEqual(SlotReporting.resolve(listed: listed, accounting: false, detailed: false), .local)
            XCTAssertEqual(SlotReporting.resolve(listed: listed, accounting: false, detailed: true), listed ? .local : .detailed)
            XCTAssertEqual(SlotReporting.resolve(listed: listed, accounting: true, detailed: false), listed ? .accounting : .local)
            XCTAssertEqual(SlotReporting.resolve(listed: listed, accounting: true, detailed: true), listed ? .accounting : .detailed)
        }
    }

    @MainActor func testRealDisplaysAreSeparateFromRepeatedVisibilitySamples() async {
        let session = TapCactusSession()
        let first = TapCactusSession.Display(session)
        XCTAssertEqual(session.counts.shown, 0)
        for _ in 0..<3 {
            for event in ["shown", "viewed", "tap", "hidden", "video_start", "video_complete",
                          "playable_start", "playable_complete", "video_25", "tap"] {
                first.record(event)
            }
        }
        let second = TapCactusSession.Display(session)
        second.record("shown")
        XCTAssertEqual(session.counts.shown, 2)
        XCTAssertEqual(session.counts.viewable, 1)
        XCTAssertEqual(session.counts.tapped, 1)
        XCTAssertEqual(session.counts.videoStarts, 1)
        XCTAssertEqual(session.counts.videoCompletions, 1)
        XCTAssertEqual(session.counts.playableStarts, 1)
        XCTAssertEqual(session.counts.playableCompletions, 1)
        XCTAssertEqual(TapCactusSession().counts.shown, 0)
    }
}
