import XCTest
@testable import TapCactusKit

final class PublisherEventsTests: XCTestCase {
    func testNaturalEndBetweenPollsDeliversRemainingMilestonesExactlyOnce() {
        var video = VideoProgress()
        XCTAssertEqual(video.sample(seconds: 5, duration: 8), [.videoStart, .video25, .video50])
        XCTAssertEqual(video.finish(failed: false), [.video75, .videoComplete])
        XCTAssertEqual(video.finish(failed: false), [])
        var interrupted = VideoProgress()
        _ = interrupted.sample(seconds: 5, duration: 8)
        XCTAssertEqual(interrupted.finish(failed: true), [.videoError])
    }

    func testMilestonesAreMonotoneAndReplayDoesNotCreateAnotherCompletion() {
        var video = VideoProgress()
        XCTAssertEqual(video.sample(seconds: 0, duration: 8), [])
        XCTAssertEqual(video.sample(seconds: .nan, duration: 8), [])
        XCTAssertEqual(video.sample(seconds: 1, duration: .nan), [.videoStart])
        XCTAssertEqual(video.sample(seconds: 2, duration: 8), [.video25])
        XCTAssertEqual(video.sample(seconds: 1, duration: 8), [])
        XCTAssertEqual(video.sample(seconds: 7, duration: 8), [.video50, .video75])
        XCTAssertEqual(video.finish(failed: false), [.videoComplete])
        XCTAssertEqual(video.sample(seconds: 2, duration: 8), [])
        XCTAssertEqual(video.finish(failed: true), [])
    }

    func testFailureIsTerminalAndEmptyPlayNeverCompletes() {
        var video = VideoProgress()
        XCTAssertEqual(video.finish(failed: true), [.videoError])
        XCTAssertEqual(video.finish(failed: false), [])
        var empty = VideoProgress()
        XCTAssertEqual(empty.finish(failed: false), [])
    }

    @MainActor func testContextAndPreviewBoundaries() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        let url = try XCTUnwrap(URL(string: "https://ads.example.test"))
        var events: [TapCactusDiagnostic] = []
        let session = URLSession(configuration: config)
        func client(_ topics: Set<TapCactusTopic>, allow: Bool) -> TapCactus {
            TapCactus(app: UUID().uuidString, testing: nil, base: url, session: session,
                      topics: topics, observer: { events.append($0) }, permitted: { allow })
        }
        Wire.sent = []
        Wire.answer = { _, _ in (200, #"{"ads":{},"test":true}"#) }
        _ = await client([.arts], allow: false).ads(for: ["today"], screen: "today")
        _ = await client(Set(TapCactusTopic.allCases), allow: true).ads(for: ["today"], screen: "today")
        XCTAssertTrue(Wire.sent.isEmpty)
        _ = await client([.puzzles, .education], allow: true).ads(for: ["today"], screen: "today")
        XCTAssertEqual(Wire.sent.first?.1["topics"] as? [String], ["education", "puzzles"])
        XCTAssertEqual(events, [.disabled, .invalidConfiguration, .testMismatch])
    }
}
