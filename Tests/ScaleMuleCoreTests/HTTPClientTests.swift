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
