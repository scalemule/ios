import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore

/// A 401 ends only the session it was sent with. Another account's token, a
/// caller's own Authorization header or no credential never signs out the
/// person on screen. A 401 for the SDK's own session clears it and the app's
/// auth state becomes unauthenticated, so no screen stays signed in without a
/// session behind it.
final class UnauthorizedSessionTests: XCTestCase {
    private let alice = AuthUser(id: "u-alice", email: "alice@example.com", fullName: "Алиса 山田 🌉")
    private let bob = AuthUser(id: "u-bob", email: "bob@example.com", fullName: "Bob")
    private let rejected = #"{"success":false,"error":{"code":"UNAUTHORIZED","message":"Session expired"}}"#

    private func signedIn(_ credentials: CredentialSet? = nil, maxRetries: Int = 0) async -> ScaleMuleApp {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockURLProtocol.self]
        let app = ScaleMuleApp(
            config: Configuration(apiKey: "pk_test_abc123", environment: .development, maxRetries: maxRetries),
            urlSession: URLSession(configuration: sessionConfig))
        await app.sessionManager.clear()
        await app.setCredentials(
            credentials ?? CredentialSet(sessionToken: "alice-session", sessionExpiresAt: Date().addingTimeInterval(3600)),
            user: alice
        )
        return app
    }

    override func tearDown() async throws {
        MockURLProtocol.requestHandler = nil
        let (app, _) = createTestClient()
        await app.sessionManager.clear()
    }

    func testRejectedTokenOfAnotherAccountKeepsTheSessionOnScreen() async {
        let cases: [(CredentialStrategy, [String: String])] = [
            (.none, ["Authorization": "Bearer expired-bob-session"]),
            (.none, ["authorization": "Bearer expired-bob-session"]),
            // The caller's header goes out next to the session in the body;
            // the 401 cannot be pinned on the SDK's session.
            (.sessionBody, ["Authorization": "Bearer expired-bob-session"]),
        ]
        for (credential, headers) in cases {
            let app = await signedIn()
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer expired-bob-session")
                return TestFixtures.mockResponse(statusCode: 401, json: self.rejected)
            }
            let result = await app.client.requestVoid(RequestOptions(
                method: .post, path: "/v1/test", credential: credential, headers: headers))
            XCTAssertEqual(result.error?.statusCode, 401)
            let token = await app.sessionManager.sessionToken
            XCTAssertEqual(token, "alice-session", "\(credential) \(headers)")
            let state = await app.authState.state
            XCTAssertEqual(state, .authenticated(alice))
            let remembered = await app.sessionManager.rememberedUser()
            XCTAssertEqual(remembered, alice)
        }
    }

    /// A wrong password while adding a second account, for example.
    func testRejectedRequestWithoutCredentialKeepsTheSessionOnScreen() async {
        let app = await signedIn()
        MockURLProtocol.requestHandler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return TestFixtures.mockResponse(statusCode: 401, json: self.rejected)
        }
        let result = await app.client.requestVoid(RequestOptions(
            method: .post, path: "/v1/auth/login", credential: .none, retryable: false))
        XCTAssertEqual(result.error?.statusCode, 401)
        let token = await app.sessionManager.sessionToken
        XCTAssertEqual(token, "alice-session")
        let state = await app.authState.state
        XCTAssertEqual(state, .authenticated(alice))
    }

    func testRejectedOwnSessionSignsOutAndTellsTheApp() async {
        for credential in [CredentialStrategy.accessToken, .sessionToken, .sessionBody] {
            let app = await signedIn()
            let stream = await app.authStateStream()
            let signedOut = expectation(description: "observers see the sign-out (\(credential))")
            let observer = Task {
                var seen: [AuthState] = []
                for await state in stream {
                    seen.append(state)
                    if state == .unauthenticated { signedOut.fulfill(); break }
                }
                return seen
            }
            MockURLProtocol.requestHandler = { request in
                if credential == .sessionBody {
                    XCTAssertEqual(self.bodyJSON(request)?["session_token"] as? String, "alice-session")
                } else {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alice-session")
                }
                return TestFixtures.mockResponse(statusCode: 401, json: self.rejected)
            }
            let result = await app.client.requestVoid(RequestOptions(
                method: .post, path: "/v1/test", credential: credential))
            XCTAssertEqual(result.error?.statusCode, 401)
            let token = await app.sessionManager.sessionToken
            XCTAssertNil(token, "\(credential)")
            let remembered = await app.sessionManager.rememberedUser()
            XCTAssertNil(remembered, "the profile goes with the session")
            let state = await app.authState.state
            XCTAssertEqual(state, .unauthenticated, "\(credential)")
            await fulfillment(of: [signedOut], timeout: 2)
            observer.cancel()
            let seen = await observer.value
            XCTAssertEqual(seen, [.authenticated(alice), .unauthenticated], "\(credential)")
        }
    }

    func testFailedTokenRefreshSignsOutAndTellsTheApp() async {
        let app = await signedIn(CredentialSet(
            sessionToken: "alice-session", accessToken: "alice-jwt", refreshToken: "alice-refresh",
            sessionExpiresAt: Date().addingTimeInterval(3600)))
        var paths: [String] = []
        MockURLProtocol.requestHandler = { request in
            paths.append(request.url?.path ?? "")
            return TestFixtures.mockResponse(statusCode: 401, json: self.rejected)
        }
        let result = await app.client.requestVoid(RequestOptions(method: .get, path: "/v1/test"))
        XCTAssertEqual(result.error?.statusCode, 401)
        XCTAssertEqual(paths, ["/v1/test", "/v1/auth/token/refresh"])
        let token = await app.sessionManager.sessionToken
        XCTAssertNil(token)
        let state = await app.authState.state
        XCTAssertEqual(state, .unauthenticated)
    }

    /// The retry after a refresh uses the next attempt, so it needs a retry
    /// budget (the default configuration has two).
    func testSuccessfulTokenRefreshRetriesAndKeepsTheSession() async {
        let app = await signedIn(CredentialSet(
            sessionToken: "alice-session", accessToken: "alice-jwt", refreshToken: "alice-refresh",
            sessionExpiresAt: Date().addingTimeInterval(3600)), maxRetries: 1)
        var sent: [String] = []
        MockURLProtocol.requestHandler = { request in
            if request.url?.path == "/v1/auth/token/refresh" {
                XCTAssertEqual(self.bodyJSON(request)?["refresh_token"] as? String, "alice-refresh")
                return TestFixtures.envelopedResponse(json: #"{"access_token":"alice-jwt-2","token_type":"Bearer","expires_in":3600}"#)
            }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            sent.append(auth)
            return auth == "Bearer alice-jwt-2"
                ? TestFixtures.envelopedResponse(json: "{}")
                : TestFixtures.mockResponse(statusCode: 401, json: self.rejected)
        }
        let result = await app.client.requestVoid(RequestOptions(method: .get, path: "/v1/test"))
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(sent, ["Bearer alice-jwt", "Bearer alice-jwt-2"])
        let access = await app.sessionManager.accessToken
        XCTAssertEqual(access, "alice-jwt-2")
        let state = await app.authState.state
        XCTAssertEqual(state, .authenticated(alice))
    }

    func testRejectionArrivingAfterAnAccountSwitchKeepsTheNewSession() async {
        let app = await signedIn()
        let bob = self.bob
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alice-session")
            // The person switches to Bob while Alice's request is in flight.
            let switched = DispatchSemaphore(value: 0)
            Task {
                await app.setCredentials(
                    CredentialSet(sessionToken: "bob-session", sessionExpiresAt: Date().addingTimeInterval(3600)),
                    user: bob)
                switched.signal()
            }
            switched.wait()
            return TestFixtures.mockResponse(statusCode: 401, json: self.rejected)
        }
        let result = await app.client.requestVoid(RequestOptions(
            method: .get, path: "/v1/test", credential: .sessionToken))
        XCTAssertEqual(result.error?.statusCode, 401)
        let token = await app.sessionManager.sessionToken
        XCTAssertEqual(token, "bob-session")
        let state = await app.authState.state
        XCTAssertEqual(state, .authenticated(bob))
        let remembered = await app.sessionManager.rememberedUser()
        XCTAssertEqual(remembered, bob)
    }
}
