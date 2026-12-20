import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleAuth

/// A phone is put on the account of whoever is signed in, so both calls carry the session.
final class MyPhoneTests: XCTestCase {
    func testAPhoneIsVerifiedForWhoeverIsSignedIn() async throws {
        let (app, _) = createTestClient()
        try await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        let auth = AuthService(app: app)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/phone/send-otp")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            XCTAssertEqual(self.bodyJSON(request)?["purpose"] as? String, "verify_phone")
            return TestFixtures.mockResponse(statusCode: 429, json: "{\"success\": false, \"error\": {\"code\": \"RATE_LIMITED\", \"message\": \"Try again later.\"}}")
        }
        guard case .failure(let refused) = await auth.sendMyPhoneCode(phone: "+19255550134") else { return XCTFail("not refused") }
        XCTAssertEqual(refused.statusCode, 429)

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/phone/verify-otp")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            XCTAssertEqual(self.bodyJSON(request)?["code"] as? String, "123456")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\": true, \"data\": {\"verified\": true, \"message\": \"Phone number verified successfully\"}}")
        }
        guard case .success(let done) = await auth.verifyMyPhone(phone: "+19255550134", code: "123456") else { return XCTFail("refused") }
        XCTAssertTrue(done.verified)
    }
}
