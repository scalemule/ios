import XCTest
@testable import ScaleMuleLeaderboard

final class LeaderboardIdentityTests: XCTestCase {
    func testCatalogueAndStablePrivateIdentity() {
        XCTAssertEqual(LeaderboardIdentity.adjectives.count * LeaderboardIdentity.nouns.count, 1000)
        XCTAssertEqual(LeaderboardIdentity.symbols.count * 5, 100)
        XCTAssertEqual(LeaderboardIdentity.name(for: "ABC"), LeaderboardIdentity.name(for: "abc"))
        XCTAssertEqual(LeaderboardIdentity.shown("sam@example.com", id: "abc"), LeaderboardIdentity.name(for: "abc"))
        XCTAssertEqual(Set((0..<10000).map { LeaderboardIdentity.avatar(for: "player-\($0)") }).count, 100)
        for adjective in LeaderboardIdentity.adjectives {
            for noun in LeaderboardIdentity.nouns { XCTAssertLessThanOrEqual("\(adjective) \(noun) 9999".count, 24) }
        }
    }
    func testUnicodeAndContactProtection() {
        for value in ["sam@example.com", "sam＠example.com", "+1 (925) 555-0123", "１２３４５６７８９０", "https://example.test", "www.example.test"] {
            XCTAssertTrue(LeaderboardIdentity.containsContact(value), value)
        }
        for value in ["Ada", "Мария Иванова", "東京 🧮", "Café", "A🦉"] {
            XCTAssertFalse(LeaderboardIdentity.containsContact(value), value)
            XCTAssertEqual(LeaderboardIdentity.shown(value, id: "abc"), value)
        }
        XCTAssertFalse(LeaderboardIdentity.isOwn("ABC", viewerId: nil))
        XCTAssertTrue(LeaderboardIdentity.isOwn("ABC", viewerId: "abc"))
    }
    func testSubmissionMarkersAreAccountAndDayScoped() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let ledger = LeaderboardSubmissionLedger(namespace: "test", defaults: defaults)
        ledger.mark(period: "2026-12-01", userId: "alice")
        XCTAssertTrue(ledger.contains(period: "2026-12-01", userId: "ALICE"))
        XCTAssertFalse(ledger.contains(period: "2026-12-01", userId: "bob"))
        XCTAssertFalse(ledger.contains(period: "2026-12-02", userId: "alice"))
        XCTAssertFalse(ledger.contains(period: "2026-12-01", userId: nil))
    }
}
