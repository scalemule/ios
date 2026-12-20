import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleBookings

final class GroupBookingsServiceTests: XCTestCase {
    private static func walkJSON(you: String = "") -> String {
        """
        {"id": "w1", "kind": "walk", "community": "walnut-creek-times", "title": "Утринна разходка 🐕", "location": "Heather Farm", "area": "us-ca-walnut-creek",
         "place_id": null, "start_at": "2027-01-09T17:00:00Z", "end_at": "2027-01-09T18:00:00.250Z", "cancelled": false, "open": true, "capacity": 8, "joined": 3,
         "remaining": 5, "details": {"leash": "Short leash, please"}\(you)}
        """
    }

    private func service(signedIn: Bool = true) async -> GroupBookingsService {
        let (app, _) = createTestClient()
        if signedIn {
            try? await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        }
        return GroupBookingsService(client: app.client)
    }

    func testAnyoneSeesWhatIsComingNearSomeTowns() async {
        let walks = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/bookings/groups")
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("kind=walk") && query.contains("us-ca-walnut-creek"), query)
            // This service answers without an envelope.
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"groups\": [\(Self.walkJSON())]}")
        }
        guard case .success(let list) = await walks.upcoming(areas: ["us-ca-walnut-creek", "us-ca-concord"]), let walk = list.first else { return XCTFail("no walks") }
        XCTAssertEqual(walk.title, "Утринна разходка 🐕")
        XCTAssertEqual(walk.remaining, 5)
        XCTAssertEqual(walk.leash, "Short leash, please")
        XCTAssertEqual(walk.accessibility, "")
        XCTAssertEqual(walk.endsAt.timeIntervalSince(walk.startsAt), 3600.25, accuracy: 0.01)
        XCTAssertNil(walk.mine)
        XCTAssertTrue(walk.isOpen && !walk.isCancelled)
    }

    func testJoiningSendsThePetsAndTheWordAboutAge() async {
        let walks = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/bookings/groups/w1/join")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            let body = self.bodyJSON(request)
            XCTAssertEqual(body?["entity_ids"] as? [String], ["rex"])
            XCTAssertEqual(body?["adult"] as? Bool, true)
            let you = ", \"you\": {\"host\": false, \"status\": \"joined\", \"entity_ids\": [\"rex\"], \"came\": null, \"came_entity_ids\": []}"
            return TestFixtures.mockResponse(statusCode: 200, json: Self.walkJSON(you: you))
        }
        guard case .success(let walk) = await walks.join(id: "w1", entityIds: ["rex"], isAdult: true) else { return XCTFail("refused") }
        XCTAssertEqual(walk.mine?.entityIds, ["rex"])
        XCTAssertNil(walk.mine?.came)
    }

    func testARefusalKeepsItsCode() async {
        let walks = await service()
        MockURLProtocol.requestHandler = { _ in
            TestFixtures.mockResponse(statusCode: 403, json: "{\"error\": {\"code\": \"PHONE_REQUIRED\", \"message\": \"Confirm your phone number first.\"}}")
        }
        guard case .failure(let error) = await walks.join(id: "w1", entityIds: [], isAdult: true) else { return XCTFail("not refused") }
        XCTAssertEqual(error.rawCode, GroupBookingsService.phoneRequiredCode)

        let nobody = await service(signedIn: false)
        MockURLProtocol.requestHandler = { _ in
            XCTFail("sent without an account")
            return TestFixtures.mockResponse(statusCode: 500, json: "{}")
        }
        guard case .failure(let refused) = await nobody.mine() else { return XCTFail("not refused") }
        XCTAssertEqual(refused.rawCode, GroupBookingsService.notSignedInCode)
    }

    func testTheHostSaysWhoCameAndNoPetOfSomeoneWhoDidNot() async {
        let walks = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/v1/bookings/groups/w1/attendance")
            let people = self.bodyJSON(request)?["people"] as? [[String: Any]]
            XCTAssertEqual(people?.count, 2)
            XCTAssertEqual(people?.first?["entity_ids"] as? [String], ["rex"])
            XCTAssertEqual(people?.last?["came"] as? Bool, false)
            XCTAssertEqual(people?.last?["entity_ids"] as? [String], [])
            // The walk as it stands, with its people.
            let answered = """
            , "people": [
              {"id": "p1", "first_name": "Ana", "host": false, "pets": [{"id": "rex", "name": "Рекс"}], "came": true, "came_entity_ids": ["rex"]},
              {"id": "p2", "first_name": "Bob", "host": false, "pets": [], "came": false, "came_entity_ids": []}], "can_confirm": true
            """
            return TestFixtures.mockResponse(statusCode: 200, json: Self.walkJSON(you: answered))
        }
        let answer = await walks.confirm(id: "w1", attendance: [
            GroupAttendance(personId: "p1", came: true, entityIds: ["rex"]), GroupAttendance(personId: "p2", came: false, entityIds: ["mochi"]),
        ])
        guard case .success(let people) = answer else { return XCTFail("refused") }
        XCTAssertEqual(people.first?.pets.first?.name, "Рекс")
        XCTAssertEqual(people.map(\.came), [true, false])
    }

    func testLeavingAndRemovingNeedNoAnswer() async {
        let walks = await service()
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            return TestFixtures.mockResponse(statusCode: 200, json: "{\"ok\": true}")
        }
        guard case .success = await walks.leave(id: "w1") else { return XCTFail("leave") }
        guard case .success = await walks.remove(personId: "p2", from: "w1") else { return XCTFail("remove") }
    }
}
