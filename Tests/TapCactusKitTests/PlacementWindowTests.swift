import XCTest
@testable import TapCactusKit

final class PlacementWindowTests: XCTestCase {
    @MainActor func testReadyExactlyOnce() async throws {
        let window = PlacementWindow<Int>()
        window.begin(day: "today", budget: .seconds(1)) { 9 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(window.take(day: "today"), 9)
        XCTAssertNil(window.take(day: "today"))
    }

    @MainActor func testEarlyNavigationAndLateResponseCannotInsert() async throws {
        let window = PlacementWindow<Int>()
        window.begin(day: "today", budget: .milliseconds(15)) { try? await Task.sleep(for: .milliseconds(50)); return 2 }
        XCTAssertNil(window.take(day: "today"))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(window.take(day: "today"))
        window.begin(day: "today", budget: .milliseconds(10)) { try? await Task.sleep(for: .milliseconds(50)); return 2 }
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertNil(window.take(day: "today"))
    }

    @MainActor func testInvalidationNoFillAndDayRollover() async throws {
        let window = PlacementWindow<Int>()
        window.begin(day: "a", budget: .seconds(1)) { nil }
        try await Task.sleep(for: .milliseconds(15))
        XCTAssertNil(window.take(day: "a"))
        window.begin(day: "a", budget: .seconds(1)) { 7 }
        try await Task.sleep(for: .milliseconds(15))
        XCTAssertNil(window.take(day: "b"))
        window.begin(day: "b", budget: .seconds(1)) { 2 }
        window.cancel()
        try await Task.sleep(for: .milliseconds(15))
        XCTAssertNil(window.take(day: "b"))
    }

    @MainActor func testLimitsRespectPublisherSessionAndPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func limit(_ name: String, test: Bool = false) -> PlacementLimit {
            PlacementLimit(directory: directory, scope: name, testing: test)
        }
        XCTAssertTrue(limit("one/slot").reserve("today"))
        XCTAssertFalse(limit("one/slot").reserve("today"))
        XCTAssertFalse(limit("one/slot").reserve("tomorrow"))
        XCTAssertTrue(limit("two/slot").reserve("today"))
        XCTAssertTrue(limit("one/slot",test: true).reserve("today"))
        XCTAssertFalse(PlacementLimit(directory: nil, scope: "test", testing: false).reserve("today"))
    }
}
