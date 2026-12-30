import XCTest
@testable import ScaleMuleAppleAttribution

final class AppleMilestoneTests: XCTestCase {
    @MainActor func testWindowBoundsAndPersistentMonotonicity() async throws {
        for (age, expected) in [(-1, nil), (0, 1), (172799, 1), (172800, 2),
                                (604799, 2), (604800, 3), (3023999, 3), (3024000, nil)] {
            XCTAssertEqual(AppleMilestones.window(age: Double(age)), expected)
        }
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = AppleMilestones(schema: .gifts, defaults: defaults)
        XCTAssertEqual(first.reserve(0, window: 1), 0)
        first.acknowledge(0, window: 1)
        XCTAssertNil(first.reserve(0, window: 1))
        XCTAssertEqual(first.reserve(3, window: 1), 3)
        let retry = AppleMilestones(schema: .gifts, defaults: defaults)
        XCTAssertEqual(retry.reserve(1, window: 1), 3)
        retry.acknowledge(3, window: 1)
        retry.acknowledge(1, window: 1)
        XCTAssertNil(retry.reserve(2, window: 1))
        XCTAssertEqual(retry.reserve(0, window: 2), 0)
    }
}
