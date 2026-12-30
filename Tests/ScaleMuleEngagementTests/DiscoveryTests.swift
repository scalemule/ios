import XCTest
import ScaleMuleEngagement

final class DiscoveryTests: XCTestCase {
    func testCampaignRequiresConsentAndRejectsUntrustedTokens() throws {
        let tag = try XCTUnwrap(StoreCampaign(provider: 128069768, campaign: "offerwal-paw"))
        XCTAssertEqual(tag.link(appleID: 6839501145)?.absoluteString, "https://apps.apple.com/app/id6839501145")
        XCTAssertEqual(tag.link(appleID: 6839501145, consent: true)?.query, "pt=128069768&ct=offerwal-paw&mt=8")
        XCTAssertNil(tag.link(appleID: 0))
        for token in ["", "name&sub=1", "short\n", "проект", "🌍", String(repeating: "a", count: 39) + "猫"] {
            XCTAssertNil(StoreCampaign(provider: 128069768, campaign: token))
        }
    }
    func testMilestones() throws {
        let decoder = JSONDecoder()
        let level = try decoder.decode(DailyRewardProgress.self, from: Data(#"{"level":2,"days":3,"next":7,"remaining":4}"#.utf8))
        XCTAssertEqual(level.remaining, 4)
        XCTAssertThrowsError(try decoder.decode(DailyRewardProgress.self, from: Data(#"{"level":2,"days":3,"next":7,"remaining":0}"#.utf8)))
        let top = try decoder.decode(DailyRewardProgress.self, from: Data(#"{"level":3,"days":7,"next":null,"remaining":0}"#.utf8))
        XCTAssertNil(top.next)
    }
}
