import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleReferrals

final class InvitationsServiceTests: XCTestCase {
    private func service(signedIn: Bool = true) async -> InvitationsService {
        let (app, _) = createTestClient()
        if signedIn {
            try? await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        }
        return InvitationsService(client: app.client)
    }

    func testAPersonHasOneLink() async {
        let invitations = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/referrals/invitations/mine")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\": true, \"data\": {\"code\": \"K7QX2MPA\", \"link\": \"https://bayareapaw.com/invite?code=K7QX2MPA\", \"joined\": 2}}")
        }
        guard case .success(let mine) = await invitations.mine() else { return XCTFail("refused") }
        XCTAssertEqual(mine.code, "K7QX2MPA")
        XCTAssertEqual(mine.link?.host, "bayareapaw.com")
        XCTAssertEqual(mine.joined, 2)
    }

    func testClaimingSendsTheCodeAndSaysWhenNotToTryAgain() async {
        let invitations = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/referrals/invitations/claim")
            XCTAssertEqual(self.bodyJSON(request)?["code"] as? String, "K7QX2MPA")
            return TestFixtures.mockResponse(statusCode: 409, json: "{\"success\": false, \"error\": {\"code\": \"ACCOUNT_NOT_NEW\", \"message\": \"This account is not new.\"}}")
        }
        guard case .failure(let error) = await invitations.claim(code: "K7QX2MPA") else { return XCTFail("not refused") }
        XCTAssertTrue(InvitationsService.finalCodes.contains(error.rawCode ?? ""))
        XCTAssertFalse(InvitationsService.finalCodes.contains(InvitationsService.offCode), "they may be switched on later")
    }

    func testNobodySignedInSendsNothing() async {
        let invitations = await service(signedIn: false)
        MockURLProtocol.requestHandler = { _ in
            XCTFail("sent without an account")
            return TestFixtures.mockResponse(statusCode: 500, json: "{}")
        }
        guard case .failure(let error) = await invitations.mine() else { return XCTFail("not refused") }
        XCTAssertEqual(error.rawCode, InvitationsService.notSignedInCode)
    }
}
