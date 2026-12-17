import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore

final class HTTPClientTests: XCTestCase {
    func testSuccessfulRequest() async {
        let (app, _) = createTestClient()

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "pk_test_abc123")
            XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.contains("ScaleMule-SDK-Swift") ?? false)
            return TestFixtures.envelopedResponse(json: TestFixtures.userJSON)
        }

        let result: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
            method: .get,
            path: "/v1/auth/me",
            credential: .none
        ))

        let user = assertApiSuccess(result)
        XCTAssertEqual(user?.id, "usr_abc123")
        XCTAssertEqual(user?.email, "test@example.com")
    }

    func testQueryValuesSurviveFormStyleDecoding() async {
        let (app, _) = createTestClient()
        let values = [
            "2026-11-25T18:00:00+00:00|019b0000-0000-7000-8000-000000000011",
            "person+alerts@example.com", "C++ & 東京 👋", "Привет + мир", "literal%2Bvalue"
        ]
        defer { MockURLProtocol.requestHandler = nil }
        for value in values {
            MockURLProtocol.requestHandler = { request in
                let raw = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.percentEncodedQuery!
                let encoded = String(raw.dropFirst("cursor=".count))
                XCTAssertFalse(encoded.contains("+"))
                XCTAssertEqual(encoded.replacingOccurrences(of: "+", with: " ").removingPercentEncoding, value)
                return TestFixtures.envelopedResponse(json: TestFixtures.userJSON)
            }
            let result: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
                method: .get, path: "/v1/test", query: ["cursor": value], credential: .none))
            XCTAssertTrue(result.isSuccess)
        }
    }

    func testErrorResponse() async {
        let (app, _) = createTestClient()

        MockURLProtocol.requestHandler = { _ in
            TestFixtures.mockResponse(statusCode: 401, json: """
            {"code": "UNAUTHORIZED", "message": "Invalid session"}
            """)
        }

        let result: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
            method: .get,
            path: "/v1/auth/me",
            credential: .none
        ))

        let error = assertApiFailure(result, code: .unauthorized)
        XCTAssertEqual(error?.message, "Invalid session")
    }

    /// Registration answers 409 for a taken email and for a taken username;
    /// only the field tells an app which one to ask the person about.
    func testEnvelopeErrorKeepsTheRefusedField() async {
        let (app, _) = createTestClient()
        defer { MockURLProtocol.requestHandler = nil }

        for field in ["email", "username"] {
            MockURLProtocol.requestHandler = { _ in
                TestFixtures.mockResponse(statusCode: 409, json: """
                {"success": false, "error": {"code": "ALREADY_EXISTS", "message": "User with this \(field) already exists", "field": "\(field)"}}
                """)
            }
            let result: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
                method: .post, path: "/v1/auth/register", credential: .none, retryable: false))
            guard case .failure(let error) = result else { return XCTFail("expected a refusal") }
            XCTAssertEqual(error.statusCode, 409)
            XCTAssertEqual(error.rawCode, "ALREADY_EXISTS")
            XCTAssertEqual(error.field, field)
        }

        MockURLProtocol.requestHandler = { _ in
            TestFixtures.mockResponse(statusCode: 409, json: """
            {"success": false, "error": {"code": "CONFLICT", "message": "Not now"}}
            """)
        }
        let plain: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
            method: .post, path: "/v1/auth/register", credential: .none, retryable: false))
        guard case .failure(let error) = plain else { return XCTFail("expected a refusal") }
        XCTAssertNil(error.field)
    }

    /// A refusal's extra fields arrive in the envelope's `data` object or in
    /// the error's own `details`; both reach `ApiError.details`.
    func testEnvelopeErrorKeepsItsDetails() async {
        let (app, _) = createTestClient()
        defer { MockURLProtocol.requestHandler = nil }

        let bodies = [
            #"{"success": false, "error": {"code": "CONFLICT", "message": "Not yet", "details": {"retry_after_days": 3}}}"#,
            #"{"success": false, "data": {"retry_after_days": 3}, "error": {"code": "CONFLICT", "message": "Not yet"}}"#,
            #"{"success": false, "data": {"retry_after_days": 3}, "error": {"code": "CONFLICT", "message": "Not yet", "details": {"retry_after_days": 9}}}"#,
        ]
        for body in bodies {
            MockURLProtocol.requestHandler = { _ in TestFixtures.mockResponse(statusCode: 409, json: body) }
            let result: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
                method: .put, path: "/v1/test", credential: .none))
            guard case .failure(let error) = result else { return XCTFail("expected a refusal") }
            XCTAssertEqual(error.details?["retry_after_days"]?.value as? Int, 3, body)
            XCTAssertEqual(error.message, "Not yet")
        }

        MockURLProtocol.requestHandler = { _ in
            TestFixtures.mockResponse(statusCode: 409, json: #"{"success": false, "error": {"code": "CONFLICT", "message": "Not yet"}}"#)
        }
        let plain: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
            method: .put, path: "/v1/test", credential: .none))
        guard case .failure(let error) = plain else { return XCTFail("expected a refusal") }
        XCTAssertNil(error.details)
    }

    func test204NoContent() async {
        let (app, _) = createTestClient()

        MockURLProtocol.requestHandler = { _ in
            let response = HTTPURLResponse(
                url: URL(string: "https://api.scalemule.com")!,
                statusCode: 204,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        let result = await app.client.requestVoid(RequestOptions(
            method: .delete,
            path: "/v1/workspaces/ws_1",
            credential: .none
        ))

        XCTAssertTrue(result.isSuccess)
    }

    func testMFAChallengeResponse() async {
        let (app, _) = createTestClient()

        MockURLProtocol.requestHandler = { _ in
            TestFixtures.mockResponse(statusCode: 202, json: TestFixtures.mfaChallengeJSON)
        }

        let result: ApiResponse<AuthUser> = await app.client.request(RequestOptions(
            method: .post,
            path: "/v1/auth/login",
            credential: .none
        ))

        let error = assertApiFailure(result, code: .mfaRequired)
        XCTAssertNotNil(error?.details?["pending_token"])
    }
}

extension HTTPClientTests {
    func testCommandKeySurvivesFirstAttemptAndExplicitRetry() async {
        let (app, _) = createTestClient()
        let key = UUID().uuidString
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-idempotency-key"), key)
            return TestFixtures.envelopedResponse(json: TestFixtures.userJSON)
        }
        for method in [HTTPMethod.post, .patch, .delete] {
            let options = RequestOptions(method: method, path: "/v1/test", credential: .none,
                                         headers: ["X-Idempotency-Key": key])
            for _ in 0..<2 {
                let result: ApiResponse<AuthUser> = await app.client.request(options)
                XCTAssertTrue(result.isSuccess)
            }
        }
    }
}
