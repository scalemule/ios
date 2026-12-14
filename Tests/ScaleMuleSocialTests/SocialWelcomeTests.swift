import XCTest
@testable import ScaleMuleSocial

final class SocialWelcomeTests: XCTestCase {
    func testOffersAndReceipts() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(FollowStatus.self, from: Data("{}".utf8))
        XCTAssertFalse(old.isFounder)
        XCTAssertTrue(try decoder.decode(FollowStatus.self, from: Data(#"{"is_founder":true}"#.utf8)).isFounder)
        let hidden = try decoder.decode(SocialWelcomeResponse.self, from: Data(#"{"offer":null,"accepted":false}"#.utf8))
        XCTAssertNil(hidden.offer)
        XCTAssertEqual(hidden.accepted, false)
        XCTAssertEqual(SocialWelcome.Mode.defaultFollow.rawValue, "default_follow")
        for mode in [SocialWelcome.Mode.circle, .follow, .defaultFollow] {
            let data = Data("""
            {"offer":{"revision":"revision","founder_id":"person","display_name":"Пламен","greeting":"Hi 🌎","mode":"\(mode.rawValue)"}}
            """.utf8)
            let offer = try XCTUnwrap(decoder.decode(SocialWelcomeResponse.self, from: data).offer)
            XCTAssertEqual(offer.mode, mode)
            XCTAssertEqual(offer.displayName, "Пламен")
            XCTAssertEqual(offer.greeting, "Hi 🌎")
        }
    }
}
