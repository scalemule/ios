import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleStorage
@testable import ScaleMuleContests

final class ContestsServiceTests: XCTestCase {
    private static let contestJSON = """
    {"slug": "pet-of-the-month", "title": "Pet of the Month", "subject_kind": "pet", "period": "month",
     "scope": "all", "timezone": "America/Los_Angeles", "votes_per_day": 1, "entries_per_person": 3,
     "rules_url": "https://bayareapaw.com/pet-of-the-month/rules", "rules_version": "2", "status": "active"}
    """

    private static let roundJSON = """
    {"id": "019b0000-0000-7000-8000-000000000001", "period_key": "2026-12", "area_key": null, "area_name": null,
     "starts_at": "2026-12-01T08:00:00Z", "ends_at": "2027-01-01T08:00:00Z", "status": "open",
     "entry_count": 2, "vote_count": 7}
    """

    private static func entryJSON(id: String = "entry-1", name: String = "Жучка 小猫 🐾", votes: Int = 5, rank: String = "1",
                                  mine: Bool = false, photoState: String = "ready") -> String {
        let photo = photoState == "ready" ? """
        {"url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w1200_h0_scaledown_q82_jpeg.jpeg",
         "thumb_url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w480_h0_scaledown_q82_jpeg.jpeg",
         "renditions": {"gallery": [
            {"url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w480_h0_scaledown_q82_jpeg.jpeg", "width": 480, "height": 360, "format": "jpeg"},
            {"url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w480_h0_scaledown_q82_webp.webp", "width": 480, "height": 360, "format": "webp"},
            {"url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w800_h0_scaledown_q82_jpeg.jpeg", "width": 800, "height": 600, "format": "jpeg"},
            {"url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w1200_h0_scaledown_q82_jpeg.jpeg", "width": 1200, "height": 900, "format": "jpeg"}
         ], "thumbnail": [
            {"url": "https://cdn-public.scalemule.com/a/anonymous/photos/p/w240_h240_cover_q82_jpeg.jpeg", "width": 240, "height": 240, "format": "jpeg"}
         ]}}
        """ : "null"
        return """
        {"id": "\(id)", "share_code": "k7m2pq9xwz", "share_url": "https://bayareapaw.com/pet-of-the-month/k7m2pq9xwz",
         "entity_id": "pet-1", "name": "\(name)", "detail": "Tabby, 4 years", "caption": "Loves the windowsill.",
         "area_key": "walnut-creek", "area_name": "Walnut Creek", "photo": \(photo), "photo_state": "\(photoState)",
         "photo_refusal": null, "status": "listed", "votes": \(votes), "rank": \(rank), "is_mine": \(mine),
         "entered_at": "2026-12-03T17:20:00Z"}
        """
    }

    private static func voterJSON(left: Int, voted: [String] = [], signedIn: Bool = true) -> String {
        let ids = voted.map { "\"\($0)\"" }.joined(separator: ",")
        let next = left == 0 && signedIn ? "\"2026-12-19T08:00:00Z\"" : "null"
        return """
        {"signed_in": \(signedIn), "votes_left_today": \(left), "voted_today": [\(ids)], "next_vote_at": \(next), "streak": 3}
        """
    }

    private func service(signedIn: Bool) async -> ContestsService {
        let (app, session) = createTestClient()
        if signedIn {
            let creds = CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600))
            try? await app.sessionManager.setCredentials(creds)
        }
        let storage = StorageService(
            client: app.client,
            conditions: NetworkConditions(fixed: NetworkSnapshot(interface: .wifi, isExpensive: false, isConstrained: false, measuredUplinkMbps: nil)),
            s3Session: session,
            resumeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("sm-contests-\(UUID().uuidString)"),
            retryDelays: [0, 0, 0]
        )
        return ContestsService(client: app.client, storage: storage)
    }

    private func refusal(_ status: Int, _ code: String, _ message: String, field: String? = nil) -> (HTTPURLResponse, Data) {
        let fieldJSON = field.map { ", \"field\": \"\($0)\"" } ?? ""
        return TestFixtures.mockResponse(statusCode: status, json: """
        {"success": false, "error": {"code": "\(code)", "message": "\(message)"\(fieldJSON)}}
        """)
    }

    // MARK: - Read

    func testTheRoundIsReadWithoutAnAccount() async {
        let contests = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/contests/public/pet-of-the-month/current")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "25")
            XCTAssertNil(query.first { $0.name == "area_key" })
            return TestFixtures.envelopedResponse(json: """
            {"contest": \(Self.contestJSON), "round": \(Self.roundJSON),
             "entries": [\(Self.entryJSON()), \(Self.entryJSON(id: "entry-2", name: "Waffles", votes: 2, rank: "2"))],
             "mine": [], "voter": \(Self.voterJSON(left: 0, signedIn: false))}
            """)
        }
        let page = assertApiSuccess(await contests.current("pet-of-the-month", limit: 25))
        XCTAssertEqual(page?.contest.title, "Pet of the Month")
        XCTAssertEqual(page?.contest.rulesURL?.absoluteString, "https://bayareapaw.com/pet-of-the-month/rules")
        XCTAssertEqual(page?.contest.rulesVersion, "2")
        XCTAssertEqual(page?.contest.isByArea, false)
        XCTAssertEqual(page?.round.periodKey, "2026-12")
        XCTAssertEqual(page?.round.isOpen, true)
        XCTAssertEqual(page?.round.endsAt, DateFormatting.parseISO8601("2027-01-01T08:00:00Z"))
        XCTAssertEqual(page?.entries.map(\.name), ["Жучка 小猫 🐾", "Waffles"])
        let first = page?.entries.first
        XCTAssertEqual(first?.rank, 1)
        XCTAssertEqual(first?.votes, 5)
        XCTAssertEqual(first?.isPublic, true)
        XCTAssertEqual(first?.shareURL?.absoluteString, "https://bayareapaw.com/pet-of-the-month/k7m2pq9xwz")
        XCTAssertEqual(first?.photo?.gallery.count, 4)
        XCTAssertEqual(first?.photo?.thumbURL?.lastPathComponent, "w480_h0_scaledown_q82_jpeg.jpeg")
        // The size for a 300 pt wide card on a 3x screen: the narrowest JPEG that covers it.
        XCTAssertEqual(first?.photo?.url(forWidth: 300, scale: 3)?.lastPathComponent, "w1200_h0_scaledown_q82_jpeg.jpeg")
        XCTAssertEqual(first?.photo?.url(forWidth: 200, scale: 2)?.lastPathComponent, "w480_h0_scaledown_q82_jpeg.jpeg")
        XCTAssertEqual(first?.photo?.url(forWidth: 900, scale: 3)?.lastPathComponent, "w1200_h0_scaledown_q82_jpeg.jpeg")
        XCTAssertEqual(page?.voter.signedIn, false)
        XCTAssertEqual(page?.voter.canVote, false)
    }

    func testASignedInReadSendsTheSessionAndAnAreaForAContestByArea() async {
        let contests = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/contests/public/pet-of-the-week/current")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "area_key" }?.value, "walnut-creek")
            XCTAssertEqual(query.first { $0.name == "area_name" }?.value, "Walnut Creek")
            XCTAssertEqual(query.first { $0.name == "offset" }?.value, "100")
            // A round nobody has entered yet has no id.
            return TestFixtures.envelopedResponse(json: """
            {"contest": \(Self.contestJSON), "round": {"id": null, "period_key": "2026-12-14", "area_key": "walnut-creek",
             "area_name": "Walnut Creek", "starts_at": "2026-12-14T08:00:00Z", "ends_at": "2026-12-21T08:00:00Z",
             "status": "open", "entry_count": 0, "vote_count": 0},
             "entries": [], "mine": [\(Self.entryJSON(mine: true, photoState: "pending"))],
             "voter": \(Self.voterJSON(left: 1))}
            """)
        }
        let page = assertApiSuccess(await contests.current("pet-of-the-week", areaKey: "walnut-creek", areaName: "Walnut Creek", offset: 100))
        XCTAssertNil(page?.round.id)
        XCTAssertEqual(page?.round.areaName, "Walnut Creek")
        XCTAssertEqual(page?.mine.first?.isWaitingForPhoto, true)
        XCTAssertNil(page?.mine.first?.photo)
        XCTAssertEqual(page?.voter.canVote, true)
        XCTAssertEqual(page?.voter.streak, 3)
    }

    func testAReadWithAnEndedSessionIsMadeAgainWithoutIt() async {
        let contests = await service(signedIn: true)
        var asked: [String?] = []
        MockURLProtocol.requestHandler = { request in
            if request.url?.path.hasPrefix("/v1/auth/") == true {
                return self.refusal(401, "UNAUTHORIZED", "Session ended")
            }
            asked.append(request.value(forHTTPHeaderField: "Authorization"))
            if request.value(forHTTPHeaderField: "Authorization") != nil {
                return self.refusal(401, "UNAUTHORIZED", "Session ended")
            }
            return TestFixtures.envelopedResponse(json: """
            {"contest": \(Self.contestJSON), "round": \(Self.roundJSON), "entry": \(Self.entryJSON()),
             "voter": \(Self.voterJSON(left: 0, signedIn: false))}
            """)
        }
        let page = assertApiSuccess(await contests.entry(code: "K7M2PQ9XWZ"))
        XCTAssertEqual(page?.entry.name, "Жучка 小猫 🐾")
        XCTAssertEqual(asked.last ?? "x", nil, "the last ask carried no session")
        XCTAssertGreaterThanOrEqual(asked.count, 2)
    }

    func testAnEntryIsReadByItsCodeInLowerCase() async {
        let contests = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/contests/public/entries/k7m2pq9xwz")
            return self.refusal(404, "NOT_FOUND", "No such entry.")
        }
        let error = assertApiFailure(await contests.entry(code: "K7M2PQ9XWZ"))
        XCTAssertEqual(error.map(ContestError.init), .notFound)
    }

    func testTheLatestResultIsNilUntilARoundHasFinished() async {
        let contests = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/v1/contests/public/pet-of-the-month/results/latest")
            return TestFixtures.envelopedResponse(json: #"{"result": null}"#)
        }
        let none = await contests.latestResult("pet-of-the-month")
        guard case .success(let nothing) = none else { return XCTFail("a contest with no finished round is not an error") }
        XCTAssertNil(nothing)

        MockURLProtocol.requestHandler = { _ in
            TestFixtures.envelopedResponse(json: """
            {"result": {"contest": \(Self.contestJSON),
              "round": {"id": "r", "period_key": "2026-11", "starts_at": "2026-11-01T07:00:00Z", "ends_at": "2026-12-01T08:00:00Z",
                        "status": "final", "entry_count": 12, "vote_count": 340},
              "winner": \(Self.entryJSON(votes: 120)), "runners_up": [\(Self.entryJSON(id: "entry-2", name: "Waffles", votes: 90, rank: "2"))],
              "voters": 151}}
            """)
        }
        let result = assertApiSuccess(await contests.latestResult("pet-of-the-month")) ?? nil
        XCTAssertEqual(result?.winner?.votes, 120)
        XCTAssertEqual(result?.runnersUp.map(\.name), ["Waffles"])
        XCTAssertEqual(result?.voters, 151)
        XCTAssertEqual(result?.round.isOpen, false)
    }

    // MARK: - Enter

    func testThePhotoIsUploadedAsAPublicFileAndItsFileIdReturned() async {
        let contests = await service(signedIn: true)
        var calls: [String] = []
        MockURLProtocol.requestHandler = { request in
            let url = request.url!
            if url.path.hasPrefix("/v1/logger") || url.path.hasPrefix("/v1/analytics") {
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{}}"#)
            }
            calls.append("\(request.httpMethod!) \(url.path)")
            if url.host == "s3.test" { return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data()) }
            switch url.path {
            case "/v1/storage/signed-url/upload":
                XCTAssertEqual(self.bodyJSON(request)?["visibility"] as? String, "anonymous_visible")
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"file_id":"file-1","upload_url":"https://s3.test/x","completion_token":"t"}}"#)
            case "/v1/storage/signed-url/complete":
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"file_id":"file-1","filename":"biscuit.jpg","size_bytes":6,"content_type":"image/jpeg","visibility":"anonymous_visible"}}"#)
            default:
                XCTFail("Unexpected \(url.path)")
                return TestFixtures.mockResponse(statusCode: 404, json: #"{"success":false}"#)
            }
        }
        let fileId = assertApiSuccess(await contests.uploadEntryPhoto(Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0]), filename: "biscuit.jpg"))
        XCTAssertEqual(fileId, "file-1", "the upload's file id, which the contest gives to Photos")
        XCTAssertFalse(calls.contains { $0.hasSuffix("/v1/photos/register") }, "the contest registers the photo under its own policy")
    }

    func testEnteringSendsTheDraftAndTheRulesVersionThePersonAccepted() async {
        let contests = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/contests/public/pet-of-the-month/entries")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sess_123")
            let body = self.bodyJSON(request)!
            XCTAssertEqual(body["entity_id"] as? String, "pet-1")
            XCTAssertEqual(body["name"] as? String, "Жучка 小猫 🐾")
            XCTAssertEqual(body["caption"] as? String, "Loves the windowsill.")
            XCTAssertEqual(body["photo_file_id"] as? String, "file-1")
            XCTAssertEqual(body["area_key"] as? String, "walnut-creek")
            XCTAssertEqual(body["rules_accepted"] as? Bool, true)
            XCTAssertEqual(body["rules_version"] as? String, "2")
            XCTAssertNil(body["detail"], "an empty line is left out")
            return TestFixtures.envelopedResponse(json: """
            {"contest": \(Self.contestJSON), "round": \(Self.roundJSON), "entries": [],
             "mine": [\(Self.entryJSON(votes: 0, rank: "null", mine: true, photoState: "pending"))],
             "voter": \(Self.voterJSON(left: 1))}
            """)
        }
        let draft = ContestEntryDraft(entityId: "pet-1", name: "Жучка 小猫 🐾", detail: "", caption: "Loves the windowsill.",
                                      photoFileId: "file-1", areaKey: "walnut-creek", areaName: "Walnut Creek")
        let page = assertApiSuccess(await contests.enter("pet-of-the-month", draft, acceptingRulesVersion: "2"))
        XCTAssertEqual(page?.mine.first?.isMine, true)
        XCTAssertNil(page?.mine.first?.rank)
    }

    func testRefusalsToEnterAreNamed() async {
        let contests = await service(signedIn: true)
        let draft = ContestEntryDraft(entityId: "pet-1", name: "Biscuit", photoFileId: "file-1")
        let cases: [(Int, String, String?, ContestError)] = [
            (409, "ALREADY_ENTERED", nil, .alreadyEntered(message: "m")),
            (409, "ENTRY_LIMIT", nil, .entryLimit(message: "m")),
            (409, "RULES_CHANGED", nil, .rulesChanged(message: "m")),
            (400, "RULES_NOT_ACCEPTED", nil, .rulesNotAccepted(message: "m")),
            (403, "NOT_YOURS_TO_ENTER", nil, .notYours(message: "m")),
            (422, "PHOTO_REFUSED", nil, .photoRefused(message: "m")),
            (409, "CONTEST_PAUSED", nil, .closed(message: "m")),
            (400, "AREA_REQUIRED", nil, .areaRequired(message: "m")),
            (400, "INVALID_INPUT", "name", .invalid(field: "name", message: "m")),
        ]
        for (status, code, field, expected) in cases {
            MockURLProtocol.requestHandler = { _ in self.refusal(status, code, "m", field: field) }
            let error = assertApiFailure(await contests.enter("pet-of-the-month", draft, acceptingRulesVersion: "1"))
            XCTAssertEqual(error.map(ContestError.init), expected, code)
        }
    }

    // MARK: - Vote

    func testVotingReturnsTheNewCountAndWhatIsLeftToday() async {
        let contests = await service(signedIn: true)
        var sent = 0
        MockURLProtocol.requestHandler = { request in
            sent += 1
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/contests/public/entries/entry-1/votes")
            XCTAssertEqual(self.bodyJSON(request)?["channel"] as? String, "app")
            return TestFixtures.envelopedResponse(json: """
            {"contest": \(Self.contestJSON), "round": \(Self.roundJSON), "entry": \(Self.entryJSON(votes: 6)),
             "voter": \(Self.voterJSON(left: 0, voted: ["entry-1"]))}
            """)
        }
        let voted = assertApiSuccess(await contests.vote(entryId: "entry-1"))
        XCTAssertEqual(voted?.entry.votes, 6)
        XCTAssertEqual(voted?.voter.votesLeftToday, 0)
        XCTAssertEqual(voted?.voter.votedToday, ["entry-1"])
        XCTAssertEqual(voted?.voter.nextVoteAt, DateFormatting.parseISO8601("2026-12-19T08:00:00Z"))
        XCTAssertEqual(sent, 1)
    }

    func testASecondVoteTheSameDayIsNamed() async {
        let contests = await service(signedIn: true)
        MockURLProtocol.requestHandler = { _ in
            self.refusal(409, "DAILY_VOTE_USED", "You have voted today. Come back tomorrow.")
        }
        let error = assertApiFailure(await contests.vote(entryId: "entry-1"))
        XCTAssertEqual(error.map(ContestError.init), .dailyVoteUsed(message: "You have voted today. Come back tomorrow."))
        MockURLProtocol.requestHandler = { _ in self.refusal(409, "ROUND_CLOSED", "Voting has ended for this round.") }
        let closed = assertApiFailure(await contests.vote(entryId: "entry-1"))
        XCTAssertEqual(closed.map(ContestError.init), .closed(message: "Voting has ended for this round."))
    }

    func testVotingEnteringWithdrawingAndUploadingNeedAnAccountAndSendNothingWithoutOne() async {
        let contests = await service(signedIn: false)
        MockURLProtocol.requestHandler = { request in
            XCTFail("Nothing is sent without an account: \(request.url?.path ?? "")")
            return self.refusal(401, "UNAUTHORIZED", "x")
        }
        let draft = ContestEntryDraft(entityId: "pet-1", name: "Biscuit", photoFileId: "file-1")
        let vote = await contests.vote(entryId: "entry-1")
        let enter = await contests.enter("pet-of-the-month", draft, acceptingRulesVersion: "1")
        let withdraw = await contests.withdraw(entryId: "entry-1")
        let upload = await contests.uploadEntryPhoto(Data([1]), filename: "a.jpg")
        XCTAssertEqual(assertApiFailure(vote).map(ContestError.init), .notSignedIn)
        XCTAssertEqual(assertApiFailure(enter).map(ContestError.init), .notSignedIn)
        XCTAssertEqual(assertApiFailure(withdraw).map(ContestError.init), .notSignedIn)
        XCTAssertEqual(assertApiFailure(upload).map(ContestError.init), .notSignedIn)
    }

    func testWithdrawingPostsToTheEntry() async {
        let contests = await service(signedIn: true)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/contests/public/entries/entry-1/withdraw")
            return TestFixtures.envelopedResponse(json: #"{"withdrawn": true}"#)
        }
        _ = assertApiSuccess(await contests.withdraw(entryId: "entry-1"))
    }

    // MARK: - Links and decoding

    func testTheCodeIsReadFromASharedLink() {
        let link = { URL(string: $0)! }
        XCTAssertEqual(ContestsService.shareCode(from: link("https://bayareapaw.com/pet-of-the-month/k7m2pq9xwz")), "k7m2pq9xwz")
        XCTAssertEqual(ContestsService.shareCode(from: link("https://bayareapaw.com/pet-of-the-month/K7M2PQ9XWZ?utm_source=share")), "k7m2pq9xwz")
        XCTAssertEqual(ContestsService.shareCode(from: link("https://bayareapaw.com/pet-of-the-month/k7m2pq9xwz/")), "k7m2pq9xwz")
        XCTAssertNil(ContestsService.shareCode(from: link("https://bayareapaw.com/pet-of-the-month/rules")))
        XCTAssertNil(ContestsService.shareCode(from: link("https://bayareapaw.com/pet-of-the-month/k7m2pq9xw1")), "1 is not in the alphabet")
        XCTAssertNil(ContestsService.shareCode(from: link("https://bayareapaw.com/pet-of-the-month/жжжжжжжжжж")))
        XCTAssertNil(ContestsService.shareCode(from: link("https://bayareapaw.com/")))
    }

    func testAddressesThatAreNotHttpsAreDropped() throws {
        let json = """
        {"id": "e", "name": "Biscuit", "share_url": "javascript:alert(1)",
         "photo": {"url": "http://cdn.example.com/a.jpg", "thumb_url": "https://cdn-public.scalemule.com/t.jpg",
                   "renditions": {"gallery": [{"url": "file:///etc/passwd", "width": 1, "height": 1, "format": "jpeg"}]}}}
        """
        let entry = try JSONDecoder().decode(ContestEntry.self, from: Data(json.utf8))
        XCTAssertNil(entry.shareURL)
        XCTAssertNil(entry.photo?.url)
        XCTAssertEqual(entry.photo?.thumbURL?.host, "cdn-public.scalemule.com")
        XCTAssertEqual(entry.photo?.gallery.count, 0, "a list with an address that cannot be used is left out")
        XCTAssertEqual(entry.votes, 0)
        XCTAssertEqual(entry.photoState, "pending")
    }
}
