import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleEngagement

final class EngagementRewardsTests: XCTestCase {
    private func service() async -> EngagementService {
        let (app, _) = createTestClient()
        try? await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        return EngagementService(client: app.client)
    }

    private static func perk(_ state: String, _ more: String = "") -> String {
        "{\"key\": \"treat\", \"title\": \"Безплатна близалка 🐶\", \"body\": \"From a local shop.\", \"terms\": \"One a person.\", \"stamp_key\": \"collector\", \"stamp_title\": \"Collector\", \"state\": \"\(state)\"\(more)}"
    }

    func testPerksAreListedWithoutCodes() async {
        let engagement = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/engagement/me/rewards")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\": true, \"data\": {\"rewards\": [\(Self.perk("locked")), \(Self.perk("something-new"))]}}")
        }
        guard case .success(let perks) = await engagement.rewards() else { return XCTFail("refused") }
        XCTAssertEqual(perks.map(\.state), [.locked, .gone], "a state this build does not know offers nothing")
        XCTAssertNil(perks[0].code)
        XCTAssertEqual(perks[0].stampTitle, "Collector")
    }

    func testAskingGivesTheCodeAndARefusalSaysWhy() async {
        let engagement = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/engagement/me/rewards/treat")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\": true, \"data\": \(Self.perk("yours", ", \"code\": \"PAW-7K3Q\", \"expires_at\": \"2027-03-31T00:00:00Z\""))}")
        }
        guard case .success(let perk) = await engagement.claimReward(key: "treat") else { return XCTFail("refused") }
        XCTAssertEqual(perk.code, "PAW-7K3Q")
        XCTAssertNotNil(perk.expiresAt)

        MockURLProtocol.requestHandler = { _ in
            TestFixtures.mockResponse(statusCode: 409, json: "{\"success\": false, \"error\": {\"code\": \"REWARD_ALL_GIVEN\", \"message\": \"All of these have been given out.\"}}")
        }
        guard case .failure(let error) = await engagement.claimReward(key: "treat") else { return XCTFail("not refused") }
        XCTAssertEqual(error.rawCode, "REWARD_ALL_GIVEN")
        XCTAssertEqual(error.message, "All of these have been given out.")
    }

    func testAnOlderServiceHasNoPerks() throws {
        let switches = try JSONDecoder().decode(EngagementSwitches.self, from: Data("{\"awards\": true}".utf8))
        XCTAssertFalse(switches.rewards)
    }
}
