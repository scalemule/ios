import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleLeaderboard

@MainActor
final class LeaderboardServiceTests: XCTestCase {
    private let base = "/v1/leaderboard"
    private let board = "019b0000-0000-7000-8000-00000000b001"
    private let me = "019b0000-0000-7000-8000-0000000000aa"
    private let them = "019b0000-0000-7000-8000-0000000000bb"

    private struct Call {
        let method: String
        /// The path as the server reads it (decoded).
        let path: String
        /// The path as it is written on the wire.
        let encodedPath: String
        let query: [String: String]
        let body: [String: Any]?
        let authorization: String?
        let apiKey: String?
    }

    private var calls: [Call] = []
    private var answer: (HTTPURLResponse, Data) = TestFixtures.envelopedResponse(json: "{}")

    override func tearDown() async throws {
        MockURLProtocol.requestHandler = nil
    }

    private func service(signedIn: Bool) async -> LeaderboardService {
        let (app, _) = createTestClient()
        if signedIn {
            try? await app.sessionManager.setCredentials(
                CredentialSet(sessionToken: "sess_board_1", sessionExpiresAt: Date().addingTimeInterval(3600))
            )
            let token = await app.sessionManager.sessionToken
            XCTAssertNotNil(token, "the test session was stored")
        }
        calls = []
        MockURLProtocol.requestHandler = { [unowned self] request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let items = components?.queryItems ?? []
            self.calls.append(Call(
                method: request.httpMethod ?? "",
                path: request.url?.path ?? "",
                encodedPath: components?.percentEncodedPath ?? "",
                query: Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }),
                body: self.bodyJSON(request),
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                apiKey: request.value(forHTTPHeaderField: "x-api-key")
            ))
            return self.answer
        }
        return LeaderboardService(app: app)
    }

    private func ok(_ json: String) -> (HTTPURLResponse, Data) { TestFixtures.envelopedResponse(json: json) }

    private func refusal(_ status: Int, _ code: String, _ message: String, field: String? = nil) -> (HTTPURLResponse, Data) {
        let named = field.map { ", \"field\": \"\($0)\"" } ?? ""
        return TestFixtures.mockResponse(statusCode: status, json: """
        {"success": false, "error": {"code": "\(code)", "message": "\(message)"\(named)}, "meta": {"request_id": "req_test"}}
        """)
    }

    private func row(_ rank: Int, _ user: String, name: String, team: String, score: Int) -> String {
        """
        {"rank": \(rank), "rank_position": \(rank), "user_id": "\(user)", "display_name": "\(name)", "team": "\(team)",
         "score": \(score), "achieved_at": "2026-11-30T18:04:05.123456789Z", "metadata": {"seconds": 42, "mode": "timed"},
         "a_field_added_later": [1, 2, 3]}
        """
    }

    // MARK: - Board

    func testBoardByNameIsReadWithOnlyTheAppKeyAndDecodesEverySetting() async {
        let boards = await service(signedIn: false)
        answer = ok("""
        {"id": "\(board)", "leaderboard_name": "Daily Board", "score_type": "lowest", "reset_frequency": "never",
         "period": "daily", "keep": "first", "user_writes": false, "min_score": 0, "max_score": 5000,
         "public_read": true, "team_top_n": 7, "team_min_players": 4, "metadata": {"any": "thing"},
         "created_at": "2026-11-30T08:00:00Z", "a_field_added_later": true}
        """)
        let found = assertApiSuccess(await boards.board(named: "  Daily Board  "))

        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "\(base)/by-name/Daily Board")
        XCTAssertEqual(calls[0].encodedPath, "\(base)/by-name/Daily%20Board", "encoded once")
        XCTAssertEqual(calls[0].query, [:])
        XCTAssertNil(calls[0].body)
        XCTAssertNil(calls[0].authorization, "no one is signed in")
        XCTAssertEqual(calls[0].apiKey, "pk_test_abc123")

        XCTAssertEqual(found, Leaderboard(
            id: board, name: "Daily Board", scoreOrder: .lowest, period: .daily, keep: .first,
            playersCanSubmit: false, minScore: 0, maxScore: 5000, publicRead: true,
            teamTopCount: 7, teamMinPlayers: 4, createdAt: "2026-11-30T08:00:00Z"
        ))
        XCTAssertEqual(found?.createdDate, Date(timeIntervalSince1970: 1_796_025_600))
    }

    func testBoardWithOnlyAnIdAndNameReadsAsTheServiceDefaults() async {
        let boards = await service(signedIn: false)
        answer = ok("{\"id\": \"\(board)\", \"leaderboard_name\": \"All time\"}")
        let found = assertApiSuccess(await boards.board(named: "All time"))
        XCTAssertEqual(found, Leaderboard(id: board, name: "All time"))
        XCTAssertEqual(found?.scoreOrder, .highest)
        XCTAssertEqual(found?.period, LeaderboardPeriod.allTime)
        XCTAssertEqual(found?.keep, .last)
        XCTAssertEqual(found?.playersCanSubmit, true)
        XCTAssertNil(found?.minScore)
        XCTAssertNil(found?.maxScore)
        XCTAssertEqual(found?.publicRead, false)
        XCTAssertEqual(found?.teamTopCount, 5)
        XCTAssertEqual(found?.teamMinPlayers, 3)
        XCTAssertNil(found?.createdDate)

        answer = ok("{\"id\": \"\(board)\", \"name\": \"Short key\", \"period\": \"yearly\", \"keep\": \"median\", \"score_type\": \"closest\"}")
        let newer = assertApiSuccess(await boards.board(named: "Short key"))
        XCTAssertEqual(newer?.name, "Short key")
        XCTAssertEqual(newer?.period.rawValue, "yearly", "a period this SDK does not know still decodes")
        XCTAssertNil(newer?.period.key())
        XCTAssertEqual(newer?.keep.rawValue, "median")
        XCTAssertEqual(newer?.scoreOrder.rawValue, "closest")
    }

    func testBoardNamesAreSentAsTypedAndOnesThatCannotBeAPathPartAreNotSent() async {
        let boards = await service(signedIn: false)
        answer = ok("{\"id\": \"\(board)\", \"leaderboard_name\": \"x\"}")
        _ = await boards.board(named: "Été 100% ? #1 日本")
        XCTAssertEqual(calls.last?.path, "\(base)/by-name/Été 100% ? #1 日本")
        XCTAssertEqual(calls.last?.query, [:], "a question mark in the name is not read as a query")
        XCTAssertEqual(calls.count, 1)

        for name in ["", "   ", "a/b", ".", ".."] {
            let error = assertApiFailure(await boards.board(named: name))
            XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .other("name"), message: "Enter the name of the board."))
        }
        XCTAssertEqual(calls.count, 1, "nothing was sent")
    }

    func testAMissingBoardAndOneClosedToThePublicAreBothNotFound() async {
        let boards = await service(signedIn: false)
        answer = refusal(404, "RESOURCE_NOT_FOUND", "Leaderboard not found")
        let error = assertApiFailure(await boards.board(named: "Members only"), code: .notFound)
        XCTAssertEqual(error?.rawCode, "RESOURCE_NOT_FOUND")
        XCTAssertEqual(error.map(LeaderboardError.init), .notFound)
    }

    // MARK: - Rankings

    func testRankingsSendExactlyTheContractQuery() async {
        let boards = await service(signedIn: false)
        answer = ok("{\"period\": \"2026-11-30\", \"rankings\": []}")

        _ = assertApiSuccess(await boards.rankings(boardId: board))
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "\(base)/\(board)/rankings")
        XCTAssertEqual(calls[0].query, ["limit": "10", "page": "1"])
        XCTAssertNil(calls[0].body)
        XCTAssertNil(calls[0].authorization)
        XCTAssertEqual(calls[0].apiKey, "pk_test_abc123")

        _ = await boards.rankings(boardId: board, period: "2026-11-29", team: "  Night Owls & Co  ", limit: 50, page: 3)
        XCTAssertEqual(calls[1].query, ["period": "2026-11-29", "team": "Night Owls & Co", "limit": "50", "page": "3"])

        _ = await boards.rankings(boardId: board, period: "", team: "   ", limit: 5000, page: 0)
        XCTAssertEqual(calls[2].query, ["limit": "100", "page": "1"], "blank filters are left out; limit and page are kept in range")

        _ = await boards.rankings(boardId: board, limit: -4, page: -1)
        XCTAssertEqual(calls[3].query, ["limit": "1", "page": "1"])
    }

    func testRankingsDecodeFullRowsAndSendTheSessionWhenSomeoneIsSignedIn() async {
        let boards = await service(signedIn: true)
        answer = ok("""
        {"period": "2026-11-30", "rankings": [
            \(row(1, them, name: "Ada 🌊", team: "Night Owls", score: 980)),
            \(row(2, me, name: "Привет", team: "東京", score: 975))
        ], "a_field_added_later": "x"}
        """)
        let page = assertApiSuccess(await boards.rankings(boardId: board))
        XCTAssertEqual(calls[0].authorization, "Bearer sess_board_1")
        XCTAssertEqual(page?.period, "2026-11-30")
        XCTAssertEqual(page?.entries.count, 2)
        XCTAssertEqual(page?.entries.first, LeaderboardEntry(
            rank: 1, userId: them, displayName: "Ada 🌊", team: "Night Owls", score: 980,
            achievedAt: "2026-11-30T18:04:05.123456789Z",
            metadata: ["seconds": AnyCodable(42), "mode": AnyCodable("timed")]
        ))
        XCTAssertEqual(page?.entries.last?.displayName, "Привет")
        XCTAssertEqual(page?.entries.last?.team, "東京")
        XCTAssertEqual(page?.entries.first?.id, them)
        XCTAssertNotNil(page?.entries.first?.achievedDate)
        XCTAssertEqual(page?.entries.first?.achievedDate.map { Int($0.timeIntervalSince1970) }, 1_796_061_845)
    }

    func testRankingsDecodeMinimalAndOlderRows() async {
        let boards = await service(signedIn: false)
        answer = ok("""
        {"rankings": [
            {"user_id": "\(them)", "score": 12, "rank_position": 4, "metadata": "{\\"seconds\\": 7}"},
            {"user_id": "\(me)", "score": -3, "rank": 5, "display_name": null, "team": "  ", "achieved_at": null, "metadata": null},
            {"user_id": "u3", "score": 1, "metadata": "not json"},
            {"user_id": "u4", "score": 0, "rank": 7, "metadata": [1, 2]}
        ]}
        """)
        let page = assertApiSuccess(await boards.rankings(boardId: board))
        XCTAssertEqual(page?.period, "", "an older server sends no period")
        XCTAssertEqual(page?.entries.map(\.rank), [4, 5, 0, 7], "rank_position stands in for rank")
        XCTAssertEqual(page?.entries[0].metadata, ["seconds": AnyCodable(7)], "metadata written into a string is read")
        XCTAssertEqual(page?.entries[1], LeaderboardEntry(rank: 5, userId: me, score: -3))
        XCTAssertNil(page?.entries[1].team, "a blank team is no team")
        XCTAssertNil(page?.entries[1].achievedDate)
        XCTAssertNil(page?.entries[2].metadata)
        XCTAssertNil(page?.entries[3].metadata)

        answer = ok("{}")
        let empty = assertApiSuccess(await boards.rankings(boardId: board))
        XCTAssertEqual(empty, LeaderboardRankings(period: "", entries: []))
    }

    func testReadingAClosedBoardWithoutSigningInAsksToSignIn() async {
        let boards = await service(signedIn: false)
        answer = refusal(401, "UNAUTHORIZED", "Sign in to do this.")
        let error = assertApiFailure(await boards.rankings(boardId: board), code: .unauthorized)
        XCTAssertEqual(calls.count, 1, "a read is always tried: the board may be open")
        XCTAssertEqual(error.map(LeaderboardError.init), .notSignedIn)
    }

    func testBoardIdsThatCannotBeAPathPartAreNotSent() async {
        let boards = await service(signedIn: true)
        let expected = LeaderboardError.invalid(field: .other("leaderboard_id"), message: "This board cannot be found.")
        for id in ["", " ", "a/b", ".."] {
            do {
                let outcome = assertApiFailure(await boards.rankings(boardId: id))
                XCTAssertEqual(outcome.map(LeaderboardError.init), expected)
            }
            do {
                let outcome = assertApiFailure(await boards.myStanding(boardId: id))
                XCTAssertEqual(outcome.map(LeaderboardError.init), expected)
            }
            do {
                let outcome = assertApiFailure(await boards.teamStandings(boardId: id))
                XCTAssertEqual(outcome.map(LeaderboardError.init), expected)
            }
            do {
                let outcome = assertApiFailure(await boards.records(boardId: id))
                XCTAssertEqual(outcome.map(LeaderboardError.init), expected)
            }
            do {
                let outcome = assertApiFailure(await boards.submitScore(boardId: id, score: 1))
                XCTAssertEqual(outcome.map(LeaderboardError.init), expected)
            }
        }
        XCTAssertEqual(calls.count, 0)
    }

    // MARK: - My standing

    func testMyStandingNeedsASessionAndSendsNothingWithoutOne() async {
        let boards = await service(signedIn: false)
        let error = assertApiFailure(await boards.myStanding(boardId: board), code: .unauthorized)
        XCTAssertEqual(calls.count, 0, "nothing was sent")
        XCTAssertEqual(error?.rawCode, LeaderboardErrorCode.notSignedIn)
        XCTAssertNil(error?.statusCode)
        XCTAssertEqual(error.map(LeaderboardError.init), .notSignedIn)
        XCTAssertEqual(error?.userFacingMessage, "Sign in to do this.")
    }

    func testMyStandingSendsPeriodAndAroundAndDecodesTheNeighbours() async {
        let boards = await service(signedIn: true)
        let mine = row(2, me, name: "Me", team: "Night Owls", score: 975)
        answer = ok("""
        {"period": "2026-W49", "entry": \(mine), "surrounding": [\(row(1, them, name: "Ada", team: "Night Owls", score: 980)), \(mine)]}
        """)
        let standing = assertApiSuccess(await boards.myStanding(boardId: board, period: "2026-W49", around: 4))
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "\(base)/\(board)/me")
        XCTAssertEqual(calls[0].query, ["period": "2026-W49", "around": "4"])
        XCTAssertNil(calls[0].body)
        XCTAssertEqual(calls[0].authorization, "Bearer sess_board_1")
        XCTAssertEqual(standing?.period, "2026-W49")
        XCTAssertEqual(standing?.entry?.userId, me)
        XCTAssertEqual(standing?.entry?.rank, 2)
        XCTAssertEqual(standing?.surrounding.map(\.userId), [them, me])
        XCTAssertEqual(standing?.surrounding.last, standing?.entry)

        _ = await boards.myStanding(boardId: board)
        XCTAssertEqual(calls[1].query, ["around": "2"])
        _ = await boards.myStanding(boardId: board, around: 99)
        XCTAssertEqual(calls[2].query, ["around": "5"])
        _ = await boards.myStanding(boardId: board, around: -1)
        XCTAssertEqual(calls[3].query, ["around": "0"])
    }

    func testMyStandingWithNoScoreInThePeriodHasNoEntry() async {
        let boards = await service(signedIn: true)
        answer = ok("{\"period\": \"2026-11-30\", \"entry\": null, \"surrounding\": []}")
        do {
            let outcome = assertApiSuccess(await boards.myStanding(boardId: board))
            XCTAssertEqual(outcome, LeaderboardStanding(period: "2026-11-30", entry: nil))
        }

        answer = ok("{}")
        do {
            let outcome = assertApiSuccess(await boards.myStanding(boardId: board))
            XCTAssertEqual(outcome, LeaderboardStanding(period: "", entry: nil))
        }
    }

    // MARK: - Teams

    func testTeamStandingsSendPeriodAndLimitAndDecodeAverages() async {
        let boards = await service(signedIn: false)
        answer = ok("""
        {"period": "2026-11-30", "teams": [
            {"rank": 1, "team": "Night Owls", "score": 912.4, "players_counted": 5, "a_field_added_later": 1},
            {"rank": 2, "team": "東京 Crew", "score": 880, "players_counted": 3},
            {"team": "Bare", "score": 1.5}
        ]}
        """)
        let standings = assertApiSuccess(await boards.teamStandings(boardId: board, period: "2026-11-30", limit: 20))
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "\(base)/\(board)/teams")
        XCTAssertEqual(calls[0].query, ["period": "2026-11-30", "limit": "20"])
        XCTAssertNil(calls[0].authorization)
        XCTAssertEqual(standings?.period, "2026-11-30")
        XCTAssertEqual(standings?.teams.first, LeaderboardTeamEntry(rank: 1, team: "Night Owls", score: 912.4, playersCounted: 5))
        XCTAssertEqual(standings?.teams[1].score, 880.0, "a whole number is still an average")
        XCTAssertEqual(standings?.teams[2], LeaderboardTeamEntry(rank: 0, team: "Bare", score: 1.5, playersCounted: 0))
        XCTAssertEqual(standings?.teams.first?.id, "Night Owls")

        _ = await boards.teamStandings(boardId: board)
        XCTAssertEqual(calls[1].query, [:], "the number of teams is left to the server")
        _ = await boards.teamStandings(boardId: board, limit: 1000)
        XCTAssertEqual(calls[2].query, ["limit": "100"])

        answer = ok("{}")
        do {
            let outcome = assertApiSuccess(await boards.teamStandings(boardId: board))
            XCTAssertEqual(outcome, LeaderboardTeamStandings(period: "", teams: []))
        }
    }

    // MARK: - Records

    func testRecordsSendTheLimitAndDecodeThePeriodOfEachRecord() async {
        let boards = await service(signedIn: false)
        answer = ok("""
        {"records": [
            {"rank": 1, "user_id": "\(them)", "display_name": "Ada", "team": "Night Owls", "score": 999, "period": "2026-11-12", "achieved_at": "2026-11-12T09:00:00Z"},
            {"rank": 2, "user_id": "\(me)", "display_name": null, "team": null, "score": 990, "period": "", "achieved_at": "2026-10-01T09:00:00.5Z"}
        ]}
        """)
        let records = assertApiSuccess(await boards.records(boardId: board))
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "\(base)/\(board)/records")
        XCTAssertEqual(calls[0].query, ["limit": "100"])
        XCTAssertNil(calls[0].authorization)
        XCTAssertEqual(records?.first, LeaderboardEntry(
            rank: 1, userId: them, displayName: "Ada", team: "Night Owls", score: 999,
            achievedAt: "2026-11-12T09:00:00Z", period: "2026-11-12"
        ))
        XCTAssertEqual(records?.last?.period, "")
        XCTAssertNil(records?.last?.displayName)
        XCTAssertNotNil(records?.last?.achievedDate)

        _ = await boards.records(boardId: board, limit: 25)
        XCTAssertEqual(calls[1].query, ["limit": "25"])
        _ = await boards.records(boardId: board, limit: 101)
        XCTAssertEqual(calls[2].query, ["limit": "100"])

        answer = ok("{}")
        do {
            let outcome = assertApiSuccess(await boards.records(boardId: board))
            XCTAssertEqual(outcome, [])
        }
    }

    // MARK: - Scores

    func testSubmitScoreNeedsASessionAndSendsNothingWithoutOne() async {
        let boards = await service(signedIn: false)
        let error = assertApiFailure(await boards.submitScore(boardId: board, score: 420, period: "2026-11-30"))
        XCTAssertEqual(calls.count, 0, "nothing was sent")
        XCTAssertEqual(error.map(LeaderboardError.init), .notSignedIn)
    }

    func testSubmitScoreSendsExactlyTheContractBody() async {
        let boards = await service(signedIn: true)
        answer = ok("""
        {"user_id": "\(me)", "period": "2026-11-30", "score": 420, "accepted": true, "rank": 3,
         "metadata": {"seconds": 42}, "a_field_added_later": {}}
        """)
        let result = assertApiSuccess(await boards.submitScore(
            boardId: board, score: 420, period: "2026-11-30", metadata: ["seconds": 42]
        ))
        XCTAssertEqual(calls[0].method, "POST")
        XCTAssertEqual(calls[0].path, "\(base)/\(board)/scores")
        XCTAssertEqual(calls[0].query, [:])
        XCTAssertEqual(calls[0].authorization, "Bearer sess_board_1")
        XCTAssertEqual(calls[0].body as NSDictionary?, ["score": 420, "period": "2026-11-30", "metadata": ["seconds": 42]] as NSDictionary)
        XCTAssertEqual(result, LeaderboardScoreResult(
            userId: me, period: "2026-11-30", score: 420, accepted: true, rank: 3, metadata: ["seconds": AnyCodable(42)]
        ))

        _ = await boards.submitScore(boardId: board, score: -7)
        XCTAssertEqual(calls[1].body as NSDictionary?, ["score": -7] as NSDictionary, "no period, no metadata, never a user id or a reason")

        _ = await boards.submitScore(boardId: board, score: 1, period: "  ")
        XCTAssertEqual(calls[2].body as NSDictionary?, ["score": 1] as NSDictionary)
    }

    func testAScoreTheBoardDoesNotKeepIsStillASuccess() async {
        let boards = await service(signedIn: true)
        answer = ok("{\"user_id\": \"\(me)\", \"period\": \"2026-11-30\", \"score\": 500, \"accepted\": false, \"rank\": 2, \"metadata\": null}")
        let result = assertApiSuccess(await boards.submitScore(boardId: board, score: 420, period: "2026-11-30"))
        XCTAssertEqual(result?.accepted, false)
        XCTAssertEqual(result?.score, 500, "the score now kept, not the one sent")
        XCTAssertEqual(result?.rank, 2)
        XCTAssertNil(result?.metadata)

        answer = ok("{\"score\": 420}")
        let minimal = assertApiSuccess(await boards.submitScore(boardId: board, score: 420))
        XCTAssertEqual(minimal, LeaderboardScoreResult(userId: "", period: "", score: 420, accepted: true))
        XCTAssertNil(minimal?.rank)
    }

    func testScoreRefusalsAreTyped() async {
        let boards = await service(signedIn: true)

        answer = refusal(400, "INVALID_INPUT", "The score must be between 0 and 5000.", field: "score")
        var error = assertApiFailure(await boards.submitScore(boardId: board, score: 9000))
        XCTAssertEqual(error?.rawCode, "INVALID_INPUT")
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .score, message: "The score must be between 0 and 5000."))

        answer = refusal(400, "INVALID_INPUT", "That day is not today anywhere.", field: "period")
        error = assertApiFailure(await boards.submitScore(boardId: board, score: 1, period: "2026-11-20"))
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .period, message: "That day is not today anywhere."))

        answer = refusal(400, "INVALID_FORMAT", "That cannot be used.")
        error = assertApiFailure(await boards.submitScore(boardId: board, score: 1))
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: nil, message: "That cannot be used."))

        answer = refusal(422, "VALIDATION_ERROR", "Too large.", field: "something_new")
        error = assertApiFailure(await boards.submitScore(boardId: board, score: 1))
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .other("something_new"), message: "Too large."))

        answer = refusal(403, "FORBIDDEN", "This board takes scores from the app only.")
        error = assertApiFailure(await boards.submitScore(boardId: board, score: 1), code: .forbidden)
        XCTAssertEqual(error.map(LeaderboardError.init), .notAllowed(message: "This board takes scores from the app only."))

        answer = refusal(404, "RESOURCE_NOT_FOUND", "Leaderboard not found")
        error = assertApiFailure(await boards.submitScore(boardId: board, score: 1))
        XCTAssertEqual(error.map(LeaderboardError.init), .notFound)

        answer = refusal(503, "SERVICE_UNAVAILABLE", "x")
        error = assertApiFailure(await boards.submitScore(boardId: board, score: 1))
        XCTAssertEqual(error.map(LeaderboardError.init), .other)
        XCTAssertEqual(error?.userFacingMessage, "Something went wrong on our side. Please try again in a minute.")
    }

    func testMetadataThatIsNotJSONIsRefusedBeforeAnythingIsSent() async {
        let boards = await service(signedIn: true)
        let error = assertApiFailure(await boards.submitScore(boardId: board, score: 1, metadata: ["when": Date()]))
        XCTAssertEqual(calls.count, 0)
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .metadata, message: "The details sent with the score must be JSON."))
    }

    // MARK: - Player

    func testPlayerNeedsASessionAndSendsNothingWithoutOne() async {
        let boards = await service(signedIn: false)
        do {
            let outcome = assertApiFailure(await boards.player())
            XCTAssertEqual(outcome.map(LeaderboardError.init), .notSignedIn)
        }
        do {
            let outcome = assertApiFailure(await boards.savePlayer(displayName: "Ada", team: nil))
            XCTAssertEqual(outcome.map(LeaderboardError.init), .notSignedIn)
        }
        XCTAssertEqual(calls.count, 0, "nothing was sent")
    }

    func testPlayerReadsNameTeamAndWhenTheTeamMayChange() async {
        let boards = await service(signedIn: true)
        answer = ok("""
        {"display_name": "Ada 🌊", "team": "Night Owls", "can_change_team_at": "2026-12-05T10:00:00Z", "a_field_added_later": 1}
        """)
        let player = assertApiSuccess(await boards.player())
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "\(base)/players/me")
        XCTAssertEqual(calls[0].query, [:])
        XCTAssertNil(calls[0].body)
        XCTAssertEqual(calls[0].authorization, "Bearer sess_board_1")
        XCTAssertEqual(player, LeaderboardPlayer(displayName: "Ada 🌊", team: "Night Owls", canChangeTeamAt: "2026-12-05T10:00:00Z"))

        let allowedAt = Date(timeIntervalSince1970: 1_796_464_800)
        XCTAssertEqual(player?.canChangeTeamDate, allowedAt)
        XCTAssertEqual(player?.daysUntilTeamChange(from: allowedAt.addingTimeInterval(-5 * 86_400)), 5)
        XCTAssertEqual(player?.daysUntilTeamChange(from: allowedAt.addingTimeInterval(-4 * 86_400 - 60)), 5, "part of a day counts as a day")
        XCTAssertEqual(player?.daysUntilTeamChange(from: allowedAt.addingTimeInterval(-1)), 1)
        XCTAssertEqual(player?.daysUntilTeamChange(from: allowedAt), 0)
        XCTAssertEqual(player?.daysUntilTeamChange(from: allowedAt.addingTimeInterval(86_400)), 0)
    }

    func testAPlayerWhoHasChosenNothingReadsAsNils() async {
        let boards = await service(signedIn: true)
        answer = ok("{\"display_name\": null, \"team\": null, \"can_change_team_at\": null}")
        let unset = assertApiSuccess(await boards.player())
        XCTAssertEqual(unset, LeaderboardPlayer())
        XCTAssertEqual(unset?.daysUntilTeamChange(), 0)

        answer = ok("{}")
        do {
            let outcome = assertApiSuccess(await boards.player())
            XCTAssertEqual(outcome, LeaderboardPlayer())
        }
    }

    func testSavePlayerSendsExactlyTheContractBody() async {
        let boards = await service(signedIn: true)
        answer = ok("{\"display_name\": \"Ada 🌊\", \"team\": \"Night Owls\", \"can_change_team_at\": \"2026-12-07T10:00:00Z\"}")
        let saved = assertApiSuccess(await boards.savePlayer(displayName: "  Ada 🌊 ", team: " Night Owls\n"))
        XCTAssertEqual(calls[0].method, "PUT")
        XCTAssertEqual(calls[0].path, "\(base)/players/me")
        XCTAssertEqual(calls[0].query, [:])
        XCTAssertEqual(calls[0].authorization, "Bearer sess_board_1")
        XCTAssertEqual(calls[0].body as NSDictionary?, ["display_name": "Ada 🌊", "team": "Night Owls"] as NSDictionary)
        XCTAssertEqual(saved?.team, "Night Owls")

        answer = ok("{\"display_name\": \"Ada\", \"team\": null, \"can_change_team_at\": null}")
        let cleared = assertApiSuccess(await boards.savePlayer(displayName: "Ada", team: nil))
        XCTAssertEqual(calls[1].body as NSDictionary?, ["display_name": "Ada", "team": NSNull()] as NSDictionary, "no team is sent as null")
        XCTAssertNil(cleared?.team)

        _ = await boards.savePlayer(displayName: "Ada", team: "   ")
        XCTAssertEqual(calls[2].body as NSDictionary?, ["display_name": "Ada", "team": NSNull()] as NSDictionary, "a blank team takes the team off")
    }

    func testChangingTeamTooSoonCarriesTheDaysLeftHoweverTheServerWritesThem() async {
        let boards = await service(signedIn: true)
        let message = "You can change team again in 5 days."
        let bodies = [
            "{\"success\": false, \"error\": {\"code\": \"CONFLICT\", \"message\": \"\(message)\", \"field\": \"team\", \"details\": {\"retry_after_days\": 5}}}",
            "{\"success\": false, \"data\": {\"retry_after_days\": 5}, \"error\": {\"code\": \"TEAM_CHANGE_TOO_SOON\", \"message\": \"\(message)\"}}",
            "{\"code\": \"CONFLICT\", \"message\": \"\(message)\", \"details\": {\"retry_after_days\": 5}}",
            "{\"success\": false, \"error\": {\"code\": \"CONFLICT\", \"message\": \"\(message)\", \"details\": {\"retry_after_days\": 4.2}}}",
            "{\"success\": false, \"error\": {\"code\": \"CONFLICT\", \"message\": \"\(message)\", \"details\": {\"retry_after_days\": \"5\"}}}",
        ]
        for body in bodies {
            answer = TestFixtures.mockResponse(statusCode: 409, json: body)
            let error = assertApiFailure(await boards.savePlayer(displayName: "Ada", team: "Early Birds"))
            XCTAssertEqual(error?.statusCode, 409)
            XCTAssertEqual(error.map(LeaderboardError.init), .teamChangeTooSoon(daysLeft: 5, message: message), body)
        }
        XCTAssertEqual(calls.count, bodies.count, "a refusal is not sent again")

        answer = refusal(409, "CONFLICT", message)
        let bare = assertApiFailure(await boards.savePlayer(displayName: "Ada", team: "Early Birds"), code: .conflict)
        XCTAssertEqual(bare.map(LeaderboardError.init), .teamChangeTooSoon(daysLeft: nil, message: message))
        XCTAssertEqual(bare.map(LeaderboardError.init)?.localizedDescription, message)
    }

    /// What the service answers today: the days only in a fixed sentence (409 TEAM_CHANGE_TOO_SOON).
    func testTheServersOwnTeamRefusalGivesTheDaysLeft() async {
        let boards = await service(signedIn: true)
        let message = "You can change team once every 7 days. Days left to wait: 3."
        answer = refusal(409, "TEAM_CHANGE_TOO_SOON", message)
        let error = assertApiFailure(await boards.savePlayer(displayName: "Ada", team: "Early Birds"))
        XCTAssertEqual(error.map(LeaderboardError.init), .teamChangeTooSoon(daysLeft: 3, message: message))

        // The sentence is read only for that code.
        answer = refusal(409, "CONFLICT", "Days left to wait: 3.")
        let other = assertApiFailure(await boards.savePlayer(displayName: "Ada", team: "Early Birds"))
        XCTAssertEqual(other.map(LeaderboardError.init), .teamChangeTooSoon(daysLeft: nil, message: "Days left to wait: 3."))
    }

    func testNameAndTeamRefusalsNameTheField() async {
        let boards = await service(signedIn: true)

        answer = refusal(400, "INVALID_INPUT", "A name has 2 to 24 characters.", field: "display_name")
        var error = assertApiFailure(await boards.savePlayer(displayName: "A", team: nil))
        XCTAssertEqual(error?.field, "display_name")
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .displayName, message: "A name has 2 to 24 characters."))

        answer = refusal(400, "INVALID_INPUT", "A team has 2 to 40 characters.", field: "team")
        error = assertApiFailure(await boards.savePlayer(displayName: "Ada", team: "X"))
        XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .team, message: "A team has 2 to 40 characters."))
        XCTAssertEqual(calls.count, 2)

        for blank in ["", "  \n "] {
            error = assertApiFailure(await boards.savePlayer(displayName: blank, team: "Night Owls"), code: .validationError)
            XCTAssertEqual(error.map(LeaderboardError.init), .invalid(field: .displayName, message: "Enter the name to show on boards."))
        }
        XCTAssertEqual(calls.count, 2, "an empty name is not sent")

        XCTAssertEqual(LeaderboardService.displayNameLength, 2...24)
        XCTAssertEqual(LeaderboardService.teamLength, 2...40)
    }

    func testAnEndedSessionAsksToSignIn() async {
        let boards = await service(signedIn: true)
        answer = refusal(401, "INVALID_SESSION", "Session expired")
        let error = assertApiFailure(await boards.player())
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(error.map(LeaderboardError.init), .notSignedIn)
    }

    // MARK: - Where the service is reached

    func testAnotherGatewayPathCanBeGiven() async {
        _ = await service(signedIn: false)
        let (app, _) = createTestClient()
        let boards = LeaderboardService(client: app.client, basePath: "/v1/leaderboards")
        answer = ok("{\"rankings\": []}")
        _ = await boards.rankings(boardId: board)
        XCTAssertEqual(calls.last?.path, "/v1/leaderboards/\(board)/rankings")
        XCTAssertEqual(LeaderboardService.defaultBasePath, base)
    }
}
