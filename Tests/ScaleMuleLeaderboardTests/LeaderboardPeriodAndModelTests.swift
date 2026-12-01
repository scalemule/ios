import XCTest
@testable import ScaleMuleCore
@testable import ScaleMuleLeaderboard

final class LeaderboardPeriodAndModelTests: XCTestCase {
    private func instant(_ text: String) -> Date {
        guard let date = DateFormatting.parseISO8601(text) else {
            XCTFail("bad test date \(text)")
            return Date(timeIntervalSince1970: 0)
        }
        return date
    }

    private func calendar(_ zone: String, _ identifier: Calendar.Identifier = .gregorian, locale: String? = nil) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        if let locale { calendar.locale = Locale(identifier: locale) }
        return calendar
    }

    // MARK: - The local day

    func testTheDayIsTheOneWhereThePersonIs() {
        // One instant, three calendar days.
        let now = instant("2026-11-30T10:30:00Z")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: now, calendar: calendar("UTC")), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: now, calendar: calendar("Pacific/Kiritimati")), "2026-12-01", "UTC+14")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: now, calendar: calendar("Etc/GMT+12")), "2026-11-29", "UTC-12")

        // A minute either side of midnight in Los Angeles; the UTC date does not change.
        let la = calendar("America/Los_Angeles")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-12-01T07:59:59Z"), calendar: la), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-12-01T08:00:00Z"), calendar: la), "2026-12-01")

        // A zone off the hour (UTC+5:45).
        let kathmandu = calendar("Asia/Kathmandu")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-30T18:14:59Z"), calendar: kathmandu), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-30T18:15:00Z"), calendar: kathmandu), "2026-12-01")

        // The end of a year and of a short month.
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2027-01-01T07:59:59Z"), calendar: la), "2026-12-31")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2028-02-29T12:00:00Z"), calendar: calendar("UTC")), "2028-02-29")
    }

    func testTheDayHoldsAcrossAClockChange() {
        let la = calendar("America/Los_Angeles")

        // Clocks go forward on 2026-03-08: that day has 23 hours.
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-03-08T07:59:59Z"), calendar: la), "2026-03-07")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-03-08T08:00:00Z"), calendar: la), "2026-03-08")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-03-08T09:59:59Z"), calendar: la), "2026-03-08", "01:59 before the change")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-03-08T10:00:00Z"), calendar: la), "2026-03-08", "03:00 after it")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-03-09T06:59:59Z"), calendar: la), "2026-03-08")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-03-09T07:00:00Z"), calendar: la), "2026-03-09")

        // Clocks go back on 2026-11-01: that day has 25 hours.
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-01T06:59:59Z"), calendar: la), "2026-10-31")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-01T07:00:00Z"), calendar: la), "2026-11-01")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-01T08:30:00Z"), calendar: la), "2026-11-01", "the first 01:30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-01T09:30:00Z"), calendar: la), "2026-11-01", "the second 01:30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-02T07:59:59Z"), calendar: la), "2026-11-01")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: instant("2026-11-02T08:00:00Z"), calendar: la), "2026-11-02")
    }

    func testTheKeyIsGregorianWithPlainDigitsWhateverTheDeviceUses() {
        let now = instant("2026-11-30T10:30:00Z")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: now, calendar: calendar("Asia/Bangkok", .buddhist, locale: "th_TH")), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: now, calendar: calendar("Asia/Riyadh", .islamicUmmAlQura, locale: "ar_SA")), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.dayKey(for: now, calendar: calendar("Asia/Tokyo", .japanese, locale: "ja_JP")), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.monthly.key(for: now, calendar: calendar("Asia/Bangkok", .buddhist, locale: "th_TH")), "2026-11")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: now, calendar: calendar("Asia/Riyadh", .islamicUmmAlQura, locale: "ar_SA")), "2026-W49")
    }

    func testKeysForEveryKindOfPeriod() {
        let utc = calendar("UTC")
        let monday = instant("2026-11-30T12:00:00Z")
        XCTAssertEqual(LeaderboardPeriod.allTime.key(for: monday, calendar: utc), "")
        XCTAssertEqual(LeaderboardPeriod.daily.key(for: monday, calendar: utc), "2026-11-30")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: monday, calendar: utc), "2026-W49")
        XCTAssertEqual(LeaderboardPeriod.monthly.key(for: monday, calendar: utc), "2026-11")
        XCTAssertNil(LeaderboardPeriod(rawValue: "yearly").key(for: monday, calendar: utc))

        // ISO weeks start on Monday and belong to the year of their Thursday,
        // whatever day the device starts its week on.
        var sundayFirst = calendar("UTC")
        sundayFirst.firstWeekday = 1
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: instant("2026-11-29T12:00:00Z"), calendar: sundayFirst), "2026-W48")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: instant("2027-01-01T12:00:00Z"), calendar: utc), "2026-W53")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: instant("2024-12-30T12:00:00Z"), calendar: utc), "2025-W01")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: instant("2021-01-03T12:00:00Z"), calendar: utc), "2020-W53")
        XCTAssertEqual(LeaderboardPeriod.monthly.key(for: instant("2027-01-01T12:00:00Z"), calendar: utc), "2027-01")

        // The week and month are the person's too: Monday has begun in
        // Kiritimati while it is still Sunday, and November, in Los Angeles.
        let turn = instant("2026-11-29T10:30:00Z")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: turn, calendar: calendar("Pacific/Kiritimati")), "2026-W49")
        XCTAssertEqual(LeaderboardPeriod.weekly.key(for: turn, calendar: calendar("America/Los_Angeles")), "2026-W48")
        let monthTurn = instant("2026-12-01T02:00:00Z")
        XCTAssertEqual(LeaderboardPeriod.monthly.key(for: monthTurn, calendar: utc), "2026-12")
        XCTAssertEqual(LeaderboardPeriod.monthly.key(for: monthTurn, calendar: calendar("America/Los_Angeles")), "2026-11")
    }

    // MARK: - Models

    func testModelsSurviveEncodingAndDecoding() throws {
        let board = Leaderboard(
            id: "b1", name: "Daily Board", scoreOrder: .lowest, period: .daily, keep: .best,
            playersCanSubmit: false, minScore: 0, maxScore: 5000, publicRead: true,
            teamTopCount: 7, teamMinPlayers: 4, createdAt: "2026-11-30T08:00:00Z"
        )
        let entry = LeaderboardEntry(
            rank: 1, userId: "u1", displayName: "Ada 🌊", team: "東京", score: 980,
            achievedAt: "2026-11-30T18:04:05Z", period: "2026-11-30", metadata: ["seconds": AnyCodable(42)],
            avatarURL: URL(string: "https://cdn-public.scalemule.com/app/anonymous/photos/p1/w256_h256_cover_q85_jpeg.jpeg")
        )
        let bare = LeaderboardEntry(rank: 2, userId: "u2", score: 0)
        let player = LeaderboardPlayer(displayName: "Ada", team: nil, canChangeTeamAt: "2026-12-05T10:00:00Z")

        XCTAssertEqual(try roundTrip(board), board)
        XCTAssertEqual(try roundTrip(entry), entry)
        XCTAssertEqual(try roundTrip(bare), bare)
        XCTAssertEqual(try roundTrip(LeaderboardRankings(period: "2026-11-30", entries: [entry, bare])), LeaderboardRankings(period: "2026-11-30", entries: [entry, bare]))
        XCTAssertEqual(try roundTrip(LeaderboardStanding(period: "", entry: entry, surrounding: [entry, bare])), LeaderboardStanding(period: "", entry: entry, surrounding: [entry, bare]))
        XCTAssertEqual(try roundTrip(LeaderboardStanding(period: "", entry: nil)), LeaderboardStanding(period: "", entry: nil))
        let teams = LeaderboardTeamStandings(period: "2026-W49", teams: [LeaderboardTeamEntry(rank: 1, team: "Night Owls", score: 912.4, playersCounted: 5)])
        XCTAssertEqual(try roundTrip(teams), teams)
        let result = LeaderboardScoreResult(userId: "u1", period: "2026-11-30", score: 500, accepted: false, rank: 2)
        XCTAssertEqual(try roundTrip(result), result)
        XCTAssertEqual(try roundTrip(player), player)

        XCTAssertNotEqual(entry, bare)
        XCTAssertNotEqual(entry, LeaderboardEntry(
            rank: 1, userId: "u1", displayName: "Ada 🌊", team: "東京", score: 980,
            achievedAt: "2026-11-30T18:04:05Z", period: "2026-11-30", metadata: ["seconds": AnyCodable(42)]
        ))
        XCTAssertNotEqual(player, LeaderboardPlayer(displayName: "Ada", team: "Night Owls", canChangeTeamAt: "2026-12-05T10:00:00Z"))
    }

    func testModelsAreWrittenWithTheServersFieldNames() throws {
        let board = Leaderboard(id: "b1", name: "Daily Board", period: .weekly, minScore: 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(board)) as? [String: Any])
        XCTAssertEqual(json["leaderboard_name"] as? String, "Daily Board")
        XCTAssertEqual(json["score_type"] as? String, "highest")
        XCTAssertEqual(json["period"] as? String, "weekly")
        XCTAssertEqual(json["keep"] as? String, "last")
        XCTAssertEqual(json["user_writes"] as? Bool, true)
        XCTAssertEqual(json["min_score"] as? Int, 1)
        XCTAssertEqual(json["team_top_n"] as? Int, 5)
        XCTAssertEqual(json["team_min_players"] as? Int, 3)

        let entry = LeaderboardEntry(rank: 1, userId: "u1", displayName: "Ada", score: 9, achievedAt: "2026-11-30T18:04:05Z")
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        XCTAssertEqual(row["user_id"] as? String, "u1")
        XCTAssertEqual(row["display_name"] as? String, "Ada")
        XCTAssertEqual(row["achieved_at"] as? String, "2026-11-30T18:04:05Z")
        XCTAssertNil(row["avatar_url"])
    }

    func testARowCarriesThePlayersPhotoWhenItIsASafeLink() throws {
        func photo(_ value: String) throws -> URL? {
            let json = #"{"rank": 1, "user_id": "u1", "score": 5, "avatar_url": \#(value)}"#
            return try JSONDecoder().decode(LeaderboardEntry.self, from: Data(json.utf8)).avatarURL
        }
        let link = "https://cdn-public.scalemule.com/01a22e45-65b7-7310-a1d8-b72c74b04ba7/anonymous/photos/01a2c0de-1111-7222-8333-944455556666/w256_h256_cover_q85_jpeg.jpeg"
        XCTAssertEqual(try photo("\"\(link)\""), URL(string: link))
        XCTAssertEqual(try photo("\"  \(link) \""), URL(string: link))
        XCTAssertNil(try photo("null"))
        XCTAssertNil(try photo("\"\""))
        XCTAssertNil(try photo("\"http://cdn-public.scalemule.com/a.jpeg\""))
        XCTAssertNil(try photo("\"javascript:alert(1)\""))
        XCTAssertNil(try photo("\"not a link\""))
        XCTAssertNil(try photo("42"), "an odd value never fails the row")
        let missing = try JSONDecoder().decode(LeaderboardEntry.self, from: Data(#"{"rank": 1, "user_id": "u1", "score": 5}"#.utf8))
        XCTAssertNil(missing.avatarURL)

        let shown = LeaderboardEntry(rank: 1, userId: "u1", score: 5, avatarURL: URL(string: link))
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(shown)) as? [String: Any])
        XCTAssertEqual(row["avatar_url"] as? String, link)
    }

    func testARowWithoutAUserOrAScoreIsNotARow() {
        XCTAssertThrowsError(try JSONDecoder().decode(LeaderboardEntry.self, from: Data(#"{"rank": 1, "score": 5}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(LeaderboardEntry.self, from: Data(#"{"rank": 1, "user_id": "u1"}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(Leaderboard.self, from: Data(#"{"leaderboard_name": "No id"}"#.utf8)))
    }

    func testRefusalsReadFromAnyApiError() {
        XCTAssertEqual(LeaderboardError(.network("offline")), .other)
        XCTAssertEqual(LeaderboardError(.timeout()), .other)
        XCTAssertEqual(LeaderboardError(ApiError(code: .rateLimited, message: "Rate limited", statusCode: 429)), .other)
        XCTAssertEqual(LeaderboardError(.unauthorized()), .notSignedIn)
        XCTAssertEqual(LeaderboardError(ApiError(code: .sessionExpired, message: "x")), .notSignedIn)
        XCTAssertEqual(
            LeaderboardError(ApiError(code: .conflict, message: "Not yet.", statusCode: 409, details: ["retry_after_days": AnyCodable(-2)])),
            .teamChangeTooSoon(daysLeft: 0, message: "Not yet.")
        )
        XCTAssertEqual(LeaderboardField(serverName: "display_name"), .displayName)
        XCTAssertEqual(LeaderboardField(serverName: "team"), .team)
        XCTAssertEqual(LeaderboardField(serverName: "score"), .score)
        XCTAssertEqual(LeaderboardField(serverName: "period"), .period)
        XCTAssertEqual(LeaderboardField(serverName: "metadata"), .metadata)
        XCTAssertEqual(LeaderboardField(serverName: "nickname"), .other("nickname"))
        XCTAssertEqual(LeaderboardError.notSignedIn.localizedDescription, "Sign in to do this.")
        XCTAssertEqual(LeaderboardError.notFound.localizedDescription, "This board cannot be found.")
    }

    /// The shape the README shows: a screen puts each message next to its field.
    func testRefusalsCanBeSwitchedOnByField() {
        func place(_ error: ApiError) -> String {
            switch LeaderboardError(error) {
            case .invalid(.displayName, let message): return "name: \(message)"
            case .invalid(.team, let message): return "team: \(message)"
            case .teamChangeTooSoon(let daysLeft, let message): return "team: \(message) [\(daysLeft ?? -1)]"
            case .notSignedIn: return "sign in"
            default: return "banner: \(error.userFacingMessage)"
            }
        }
        XCTAssertEqual(place(ApiError(code: .invalidFormat, message: "Too short.", statusCode: 400, field: "display_name")), "name: Too short.")
        XCTAssertEqual(place(ApiError(code: .invalidFormat, message: "Too long.", statusCode: 400, field: "team")), "team: Too long.")
        XCTAssertEqual(
            place(ApiError(code: .conflict, message: "Not yet.", statusCode: 409, details: ["retry_after_days": AnyCodable(6)])),
            "team: Not yet. [6]"
        )
        XCTAssertEqual(place(ApiError(code: .unauthorized, message: "x", rawCode: LeaderboardErrorCode.notSignedIn)), "sign in")
        XCTAssertEqual(place(ApiError(code: .invalidFormat, message: "Out of range.", statusCode: 400, field: "score")), "banner: Out of range.")
        XCTAssertEqual(place(.network("offline")), "banner: You seem to be offline. Check your connection and try again.")
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }
}
