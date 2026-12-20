import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleEngagement

/// Challenges, sharing, pet friends, the reminder and the year. The answers are the service's
/// own, taken from it on 2026-12-20.
final class EngagementCommunityTests: XCTestCase {
    private static let challengesJSON = """
    [{"activity_key": "collection.saved", "activity_title": "Save a rescue or a place", "body": "Save three this month.", "days_left": 14,
      "done": false, "ended": false, "ends_on": "2027-01-03", "goal": 3, "icon": "map", "key": "holiday-places", "kind": "personal", "mine": 1,
      "people": null, "reached": false, "starts_on": "2026-12-14", "title": "Праздник 🐾", "total": null, "towns": []},
     {"activity_key": "collection.saved", "activity_title": "Save a rescue or a place", "body": "Together.", "days_left": 42, "done": false,
      "ended": false, "ends_on": "2027-01-31", "goal": 500, "icon": "heart", "key": "town-places", "kind": "towns", "mine": 1, "people": 6,
      "reached": false, "starts_on": "2026-12-14", "title": "Towns for rescues", "total": 6,
      "towns": [{"amount": 6, "area_key": "walnut-creek", "mine": true, "name": "Walnut Creek", "people": 6}]}]
    """

    private func service(signedIn: Bool = true) async -> EngagementService {
        let (app, _) = createTestClient()
        if signedIn {
            try? await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        }
        return EngagementService(client: app.client)
    }

    private func answer(_ data: String, status: Int = 200) -> (HTTPURLResponse, Data) {
        TestFixtures.mockResponse(statusCode: status, json: "{\"success\": true, \"data\": \(data)}")
    }

    private func refuse(_ status: Int, _ code: String) -> (HTTPURLResponse, Data) {
        TestFixtures.mockResponse(statusCode: status, json: "{\"success\": false, \"error\": {\"code\": \"\(code)\", \"message\": \"No.\"}}")
    }

    private func value<T>(_ response: ApiResponse<T>, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        switch response {
        case .success(let value): return value
        case .failure(let error):
            XCTFail("\(error)", file: file, line: line)
            throw error
        }
    }

    func testChallengesAreReadByAnyoneAndSayHowFarAlongTheyAre() async throws {
        let engagement = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/engagement/challenges")
            return self.answer("{\"challenges\": \(Self.challengesJSON)}")
        }
        let list = try value(await engagement.challenges())
        XCTAssertEqual(list.map(\.kind), [.personal, .towns])
        XCTAssertEqual(list[0].title, "Праздник 🐾")
        XCTAssertEqual(list[0].progress, 1.0 / 3, accuracy: 0.001)
        XCTAssertNil(list[0].total)
        XCTAssertEqual(list[1].progress, 6.0 / 500, accuracy: 0.0001)
        XCTAssertEqual(list[1].towns.first, try JSONDecoder().decode(EngagementTownStanding.self, from: Data("""
        {"amount": 6, "area_key": "walnut-creek", "mine": true, "name": "Walnut Creek", "people": 6}
        """.utf8)))
    }

    func testAnEndedSessionDoesNotHideWhatIsForEveryone() async throws {
        let engagement = await service()
        var credentials: [String?] = []
        MockURLProtocol.requestHandler = { request in
            credentials.append(request.value(forHTTPHeaderField: "Authorization"))
            return credentials.count == 1 ? self.refuse(401, "UNAUTHORIZED") : self.answer("{\"areas\": [{\"area_key\": \"danville\", \"name\": \"Danville\"}], \"mine\": null}")
        }
        let areas = try value(await engagement.areas())
        XCTAssertEqual(areas.areas.map(\.id), ["danville"])
        XCTAssertNil(areas.mine)
        XCTAssertNil(credentials.last ?? "x")
    }

    func testWhatIsAPersonsOwnIsRefusedBeforeAnythingIsSentWithoutAnAccount() async {
        let engagement = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTFail("sent \(String(describing: request.url))")
            return self.refuse(500, "")
        }
        func refused<T>(_ response: ApiResponse<T>, line: UInt = #line) {
            guard case .failure(let error) = response else { return XCTFail("not refused", line: line) }
            XCTAssertEqual(EngagementError(error), .notSignedIn, line: line)
        }
        refused(await engagement.setArea("danville"))
        refused(await engagement.reminder())
        refused(await engagement.setReminder(on: true, weekday: 4, hour: 17))
        refused(await engagement.recap())
        refused(await engagement.share(stamp: "a"))
        refused(await engagement.shares())
        refused(await engagement.withdrawShare(id: "s"))
        refused(await engagement.friends(entityId: "p"))
        refused(await engagement.compare(friendshipId: "f"))
        refused(await engagement.takeAgain(quizId: "q"))
    }

    func testTheReminderAndTheYear() async throws {
        let engagement = await service()
        MockURLProtocol.requestHandler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("PUT", "/v1/engagement/me/reminder"):
                let body = try self.bodyJSON(request)
                XCTAssertEqual(body["on"] as? Bool, true)
                XCTAssertEqual(body["weekday"] as? Int, 4)
                XCTAssertEqual(body["hour"] as? Int, 17)
                return self.answer("{\"hour\": 17, \"on\": true, \"weekday\": 4}")
            case ("GET", "/v1/engagement/entities/pet-1/recap"):
                XCTAssertEqual(request.url?.query, "year=2026")
                return self.answer("""
                {"year": 2026, "subject_kind": "entity", "so_far": true, "activities": [{"activity_key": "walk", "title": "Go on a walk", "count": 12}],
                 "weeks_active": 9, "best_run": 4, "places": 5, "towns": 2, "stamps": [{"key": "first-walk", "title": "First walk", "icon": "walk", "earned_at": "2026-12-01T00:00:00Z"}]}
                """)
            default:
                XCTFail("\(String(describing: request.url))")
                return self.refuse(500, "")
            }
        }
        XCTAssertTrue(try value(await engagement.setReminder(on: true, weekday: 4, hour: 17)).on)
        let year = try value(await engagement.recap(year: 2026, entityId: "pet-1"))
        XCTAssertEqual([year.weeksActive, year.bestRun, year.places, year.towns], [9, 4, 5, 2])
        XCTAssertEqual(year.stamps.first?.title, "First walk")
        XCTAssertFalse(year.isEmpty)
    }

    func testAPetsStampWaitsForItsOwnersAndHasNoLinkUntilThen() async throws {
        let engagement = await service()
        let card = "\"card\": {\"title\": \"First portrait\"}, \"subject_kind\": \"entity\", \"subject_id\": \"pet-1\", \"item\": \"stamp\", \"needed\": 2"
        MockURLProtocol.requestHandler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/engagement/shares"):
                XCTAssertEqual(try self.bodyJSON(request)["award_id"] as? String, "award-1")
                return self.answer("{\"id\": \"s1\", \"state\": \"waiting\", \"token\": null, \"agreed\": 1, \"agreed_by_me\": true, \(card)}")
            case ("POST", "/v1/engagement/shares/s1/approve"):
                return self.answer("{\"id\": \"s1\", \"state\": \"on\", \"token\": \"176bd0faaccd4183857514a69c68d401\", \"agreed\": 2, \"agreed_by_me\": true, \(card)}")
            case ("DELETE", "/v1/engagement/shares/s1"):
                return self.answer("{\"state\": \"off\"}")
            default:
                return self.refuse(409, "OWNERS_CHANGED")
            }
        }
        let asked = try value(await engagement.share(stamp: "award-1"))
        XCTAssertEqual(asked.state, .waiting)
        XCTAssertNil(asked.token)
        XCTAssertEqual([asked.agreed, asked.needed], [1, 2])
        XCTAssertNotNil(try value(await engagement.approveShare(id: "s1")).token)
        _ = try value(await engagement.withdrawShare(id: "s1"))
        guard case .failure(let error) = await engagement.approveShare(id: "other") else { return XCTFail("not refused") }
        XCTAssertEqual(EngagementError(error), .ownersChanged("No."))
    }

    func testPetFriends() async throws {
        let engagement = await service()
        let row = "\"entity_id\": \"rex\", \"friend_id\": \"luna\", \"agreed\": 1, \"needed\": 1, \"agreed_by_me\": true, \"asked_by_us\": true, \"id\": \"f1\""
        MockURLProtocol.requestHandler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/engagement/entities/rex/friends"):
                XCTAssertEqual(try self.bodyJSON(request)["entity_id"] as? String, "luna")
                return self.answer("{\(row), \"state\": \"waiting\"}")
            case ("GET", "/v1/engagement/entities/rex/friends"):
                return self.answer("{\"friends\": [{\(row), \"state\": \"on\"}, {\(row.replacingOccurrences(of: "f1", with: "f2")), \"state\": \"a-later-state\"}]}")
            case ("GET", "/v1/engagement/friendships/f1/compare"):
                return self.answer("""
                {"pets": [{"entity_id": "rex", "stamps": [{"key": "first-walk", "title": "First walk", "icon": "walk"}], "done": [{"title": "Go on a walk", "count": 3}]},
                          {"entity_id": "luna", "stamps": [{"key": "first-walk", "title": "First walk", "icon": "walk"}], "done": []}], "both": ["first-walk"]}
                """)
            default:
                return self.refuse(404, "NOT_FOUND")
            }
        }
        XCTAssertEqual(try value(await engagement.askToCompare(entityId: "rex", with: "luna")).state, .waiting)
        // A state a later service may add shows nothing rather than failing the list.
        XCTAssertEqual(try value(await engagement.friends(entityId: "rex")).map(\.state), [.on, .ended])
        let compared = try value(await engagement.compare(friendshipId: "f1"))
        XCTAssertEqual(compared.pets.map(\.id), ["rex", "luna"])
        XCTAssertEqual(compared.both, ["first-walk"])
        XCTAssertEqual(compared.pets[0].done.first?.count, 3)
    }

    func testAPersonalityGameEndsWithAnOutcome() async throws {
        let engagement = await service()
        MockURLProtocol.requestHandler = { request in
            if request.httpMethod == "POST", request.url?.path == "/v1/engagement/quizzes/q1/answers" {
                return self.answer("""
                {"position": 1, "chosen": 2, "correct": true, "correct_index": 2, "explanation": "", "answered": 1, "correct_count": 1, "question_count": 1,
                 "completed": true, "new_stamps": [], "outcome": {"title": "Главный 🐾", "body": "Runs the park.", "icon": "walk"}}
                """)
            }
            return self.answer("""
            {"id": "q1", "slug": "who", "title": "Who is your pet?", "intro": "", "question_count": 1, "kind": "personality", "answered": 0, "correct_count": 0,
             "completed": false, "outcome": null, "questions": [{"position": 1, "prompt": "At the park", "choices": ["a", "b", "c"], "chosen": null, "correct_index": null, "explanation": null}]}
            """)
        }
        let game = try value(await engagement.takeAgain(quizId: "q1"))
        XCTAssertTrue(game.isPersonality)
        XCTAssertNil(game.outcome)
        XCTAssertEqual(try value(await engagement.answer(quizId: "q1", position: 1, choice: 2)).outcome?.title, "Главный 🐾")
    }

    private func bodyJSON(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
