import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMulePolls

final class PollsServiceTests: XCTestCase {
    private static func pollJSON(mine: String = "null", votable: Bool = true) -> String {
        """
        {"id": "01a2", "slug": "best-trail", "question": "Лучшая тропа? 🐾", "description": null, "media": [], "ballot": "account", "status": "open",
         "choices": [{"id": "a", "label": "Shell Ridge", "media": [], "votes": 3}, {"id": "b", "label": "Larkey Park", "media": [], "votes": 1}],
         "opens_at": null, "closes_at": "2026-12-27T08:00:00Z", "total_votes": 4, "votable": \(votable), "my_choice_id": \(mine)}
        """
    }

    private func service(signedIn: Bool) async -> PollsService {
        let (app, _) = createTestClient()
        if signedIn {
            try? await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        }
        return PollsService(client: app.client)
    }

    func testAnyoneReadsThePublishedPolls() async throws {
        let polls = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/polls/public")
            XCTAssertEqual(request.url?.query, "limit=50")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\": true, \"data\": [\(Self.pollJSON())]}")
        }
        guard case .success(let list) = await polls.list(limit: 500), let poll = list.first else { return XCTFail("no polls") }
        XCTAssertEqual(poll.question, "Лучшая тропа? 🐾")
        XCTAssertTrue(poll.isForAccounts && poll.votable && !poll.hasAnswered)
        XCTAssertEqual(poll.share(of: poll.choices[0]), 0.75, accuracy: 0.001)
        XCTAssertNotNil(poll.closesAt)
    }

    func testTakingPartNeedsAnAccountAndSendsOnlyTheChoice() async {
        let nobody = await service(signedIn: false)
        MockURLProtocol.requestHandler = { _ in
            XCTFail("sent without an account")
            return TestFixtures.mockResponse(statusCode: 500, json: "{}")
        }
        guard case .failure(let error) = await nobody.vote(slug: "best-trail", choiceId: "b") else { return XCTFail("not refused") }
        XCTAssertEqual(error.rawCode, PollsService.notSignedInCode)

        let member = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/polls/public/best-trail/votes")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\": true, \"data\": \(Self.pollJSON(mine: "\"b\""))}")
        }
        guard case .success(let after) = await member.vote(slug: "best-trail", choiceId: "b") else { return XCTFail("refused") }
        XCTAssertEqual(after.myChoiceId, "b")
        XCTAssertTrue(after.hasAnswered)
    }
}
