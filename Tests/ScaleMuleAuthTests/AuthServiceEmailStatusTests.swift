import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleAuth

final class AuthServiceEmailStatusTests: XCTestCase {
    func testAnAddressWithAnAccountAnswersTrueWithoutASession() async {
        let (app, _) = createTestClient()
        let auth = AuthService(app: app)
        var body: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url!.path.hasSuffix("/v1/auth/register/email-status"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "no session needed")
            body = self.bodyJSON(request)
            return TestFixtures.envelopedResponse(json: #"{"registered": true}"#)
        }
        let result = await auth.emailHasAccount("  Пламен@Example.com ")
        XCTAssertEqual(assertApiSuccess(result), true)
        XCTAssertEqual(body?["email"] as? String, "Пламен@Example.com", "trimmed, otherwise as typed")
        XCTAssertNil(body?["provider"], "the app's own accounts by default")
    }

    func testANewAddressAnswersFalse() async {
        let (app, _) = createTestClient()
        let auth = AuthService(app: app)
        MockURLProtocol.requestHandler = { _ in
            TestFixtures.envelopedResponse(json: #"{"registered": false}"#)
        }
        let result = await auth.emailHasAccount("山田😀@example.com")
        XCTAssertEqual(assertApiSuccess(result), false)
    }

    func testTheSharedAccountQuestionNamesTheProvider() async {
        let (app, _) = createTestClient()
        let auth = AuthService(app: app)
        var body: [String: Any]?
        MockURLProtocol.requestHandler = { request in
            body = self.bodyJSON(request)
            return TestFixtures.envelopedResponse(json: #"{"registered": true}"#)
        }
        let result = await auth.emailHasAccount("reader@example.com", kind: .shared)
        XCTAssertEqual(assertApiSuccess(result), true)
        XCTAssertEqual(body?["provider"] as? String, "ledvery")
    }

    func testARefusalIsAFailureTheAppCanIgnore() async {
        let (app, _) = createTestClient()
        let auth = AuthService(app: app)
        var calls = 0
        MockURLProtocol.requestHandler = { _ in
            calls += 1
            return TestFixtures.mockResponse(statusCode: 429, json: """
            {"success": false, "error": {"code": "EMAIL_STATUS_LIMIT", "message": "Too many checks from this network. Continue to create your account, or sign in."}}
            """)
        }
        let result = await auth.emailHasAccount("reader@example.com")
        guard case .failure(let error) = result else { return XCTFail("a refusal is a failure") }
        XCTAssertEqual(error.rawCode, "EMAIL_STATUS_LIMIT")
        XCTAssertEqual(calls, 1, "never retried")
    }
}
