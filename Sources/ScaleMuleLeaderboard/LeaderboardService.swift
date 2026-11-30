import Foundation
import ScaleMuleCore

/// Boards, scores and the name a player is shown with (ScaleMule Leaderboard).
///
/// A board has periods (none, a day, a week or a month): a score belongs to
/// one period and nothing is reset when the next one starts. Each app sets
/// its boards' rules in ScaleMule: which score is kept, the bounds a score
/// must be within, whether players may send their own score, and whether the
/// board can be read with no one signed in.
///
/// Reading a board, its rankings, team standings and records needs no
/// sign-in when the board allows it. `myStanding`, `submitScore`, `player`
/// and `savePlayer` are always the signed-in player's own; with no one signed
/// in they fail at once, before anything is sent.
///
/// Failures are `ApiError`, as everywhere in the SDK. `LeaderboardError(error)`
/// says which kind of refusal it was.
public final class LeaderboardService: ServiceModule, @unchecked Sendable {
    public let client: HTTPClient

    /// Where the service's routes are reached on the gateway: the gateway
    /// forwards `/v1/leaderboard` to the service, whose own routes begin
    /// `/v1/leaderboards`.
    public static let defaultBasePath = "/v1/leaderboard/v1/leaderboards"

    /// How long a player's name may be, in characters, once trimmed.
    public static let displayNameLength = 2...24
    /// How long a team may be, in characters, once trimmed.
    public static let teamLength = 2...40

    private let base: String

    public required init(client: HTTPClient) {
        self.client = client
        self.base = Self.defaultBasePath
    }

    /// For an app whose gateway reaches the service under another path.
    public init(client: HTTPClient, basePath: String) {
        self.client = client
        self.base = basePath
    }

    public convenience init(app: ScaleMuleApp) {
        self.init(client: app.client)
    }

    // MARK: - Boards

    /// The board with this name, with its settings. A board that does not
    /// exist and a board that cannot be read without signing in both answer
    /// "not found".
    public func board(named name: String) async -> ApiResponse<Leaderboard> {
        guard let name = Self.segment(name) else { return .failure(Self.refused("Enter the name of the board.", field: "name")) }
        return await client.request(RequestOptions(
            method: .get,
            path: "\(base)/by-name/\(name)",
            credential: .accessToken
        ))
    }

    /// One page of a board's rankings, best first.
    ///
    /// `period` is the key of the period to read (see `LeaderboardPeriod.key`);
    /// nil reads the current one as the server sees it, by the UTC date. To
    /// show a daily board's "today" as the person sees it, pass
    /// `LeaderboardPeriod.dayKey()`. `team` keeps only that team's players.
    /// `limit` is capped at 100 by the server.
    public func rankings(
        boardId: String,
        period: String? = nil,
        team: String? = nil,
        limit: Int = 10,
        page: Int = 1
    ) async -> ApiResponse<LeaderboardRankings> {
        guard let board = Self.segment(boardId) else { return .failure(Self.unknownBoard) }
        var query = ["limit": String(min(max(limit, 1), 100)), "page": String(max(page, 1))]
        if let period = Self.filled(period) { query["period"] = period }
        if let team = Self.filled(team) { query["team"] = team }
        return await client.request(RequestOptions(
            method: .get,
            path: "\(base)/\(board)/rankings",
            query: query,
            credential: .accessToken
        ))
    }

    /// The signed-in player's own place in a period, with up to `around`
    /// rows on each side (5 at most). `entry` is nil when they have no score
    /// in that period.
    public func myStanding(boardId: String, period: String? = nil, around: Int = 2) async -> ApiResponse<LeaderboardStanding> {
        guard let board = Self.segment(boardId) else { return .failure(Self.unknownBoard) }
        if let refusal = await notSignedIn() { return .failure(refusal) }
        var query = ["around": String(min(max(around, 0), 5))]
        if let period = Self.filled(period) { query["period"] = period }
        return await client.request(RequestOptions(
            method: .get,
            path: "\(base)/\(board)/me",
            query: query,
            credential: .accessToken
        ))
    }

    /// The board's team standings for a period, best first: each team's
    /// average over its best scores. `limit` nil leaves the number of teams
    /// to the server.
    public func teamStandings(boardId: String, period: String? = nil, limit: Int? = nil) async -> ApiResponse<LeaderboardTeamStandings> {
        guard let board = Self.segment(boardId) else { return .failure(Self.unknownBoard) }
        var query: [String: String] = [:]
        if let period = Self.filled(period) { query["period"] = period }
        if let limit { query["limit"] = String(min(max(limit, 1), 100)) }
        return await client.request(RequestOptions(
            method: .get,
            path: "\(base)/\(board)/teams",
            query: query.isEmpty ? nil : query,
            credential: .accessToken
        ))
    }

    /// The best score each player has ever kept on the board, across all
    /// periods, best first. Each row says which period it was set in.
    /// `limit` is capped at 100 by the server.
    public func records(boardId: String, limit: Int = 100) async -> ApiResponse<[LeaderboardEntry]> {
        guard let board = Self.segment(boardId) else { return .failure(Self.unknownBoard) }
        let result: ApiResponse<RecordsEnvelope> = await client.request(RequestOptions(
            method: .get,
            path: "\(base)/\(board)/records",
            query: ["limit": String(min(max(limit, 1), 100))],
            credential: .accessToken
        ))
        switch result {
        case .success(let envelope): return .success(envelope.records)
        case .failure(let error): return .failure(error)
        }
    }

    // MARK: - Scores

    /// Send the signed-in player's score.
    ///
    /// On a daily board pass `period: LeaderboardPeriod.dayKey()`, the
    /// calendar day where the person is; the server refuses a day that is not
    /// "today" anywhere on Earth. With nil the server uses the UTC date.
    ///
    /// The answer holds the score the board keeps now and whether it is the
    /// one sent: a board that keeps the first or the best score answers
    /// `accepted == false` with the kept score, and that is a success. A
    /// score outside the board's bounds, and a board that takes scores only
    /// from the app's server, are refusals.
    ///
    /// Sending the same score again is safe. After a lost connection a score
    /// may be sent twice; a board that keeps the first score then answers
    /// `accepted == false` with a kept score equal to the one sent.
    ///
    /// `metadata` is the app's own JSON kept with the score.
    public func submitScore(
        boardId: String,
        score: Int,
        period: String? = nil,
        metadata: [String: Any]? = nil
    ) async -> ApiResponse<LeaderboardScoreResult> {
        guard let board = Self.segment(boardId) else { return .failure(Self.unknownBoard) }
        if let refusal = await notSignedIn() { return .failure(refusal) }
        var body: [String: Any] = ["score": score]
        if let period = Self.filled(period) { body["period"] = period }
        if let metadata {
            guard JSONSerialization.isValidJSONObject(metadata) else {
                return .failure(Self.refused("The details sent with the score must be JSON.", field: "metadata"))
            }
            body["metadata"] = metadata
        }
        return await client.request(RequestOptions(
            method: .post,
            path: "\(base)/\(board)/scores",
            body: body,
            credential: .accessToken
        ))
    }

    // MARK: - Player

    /// The name and team the signed-in player is shown with; both nil until
    /// they choose.
    public func player() async -> ApiResponse<LeaderboardPlayer> {
        if let refusal = await notSignedIn() { return .failure(refusal) }
        return await client.request(RequestOptions(
            method: .get,
            path: "\(base)/players/me",
            credential: .accessToken
        ))
    }

    /// Save the name and team the signed-in player is shown with on every
    /// board of the app.
    ///
    /// `team` is what the player has after the call: pass the team they
    /// already have to keep it, nil (or blank) to take it off. A player may
    /// change to another team once in 7 days; sooner is refused, and
    /// `LeaderboardError(error)` is then `.teamChangeTooSoon` with the days
    /// left. Taking the team off is always allowed. A name or team the server
    /// does not accept is `.invalid` with the field it belongs next to.
    public func savePlayer(displayName: String, team: String?) async -> ApiResponse<LeaderboardPlayer> {
        if let refusal = await notSignedIn() { return .failure(refusal) }
        guard let name = Self.filled(displayName) else {
            return .failure(Self.refused("Enter the name to show on boards.", field: "display_name"))
        }
        let body: [String: Any] = ["display_name": name, "team": Self.filled(team) ?? NSNull()]
        return await client.request(RequestOptions(
            method: .put,
            path: "\(base)/players/me",
            body: body,
            credential: .accessToken
        ))
    }

    // MARK: - Private

    /// The refusal to answer with when no one is signed in; nil when someone is.
    private func notSignedIn() async -> ApiError? {
        if await client.sessionManager.sessionToken != nil { return nil }
        return ApiError(
            code: .unauthorized,
            message: "Sign in to do this.",
            rawCode: LeaderboardErrorCode.notSignedIn
        )
    }

    private static let unknownBoard = refused("This board cannot be found.", field: "leaderboard_id")

    /// A refusal made here, before anything is sent, in the server's shape.
    private static func refused(_ message: String, field: String) -> ApiError {
        ApiError(code: .validationError, message: message, field: field)
    }

    /// Trimmed text, or nil when nothing is left.
    private static func filled(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// A value that can stand as one part of a path. The client encodes the
    /// path itself, so the value goes in as typed; one that would read as
    /// several parts (it holds `/`) or as a step in the path cannot be sent.
    private static func segment(_ value: String) -> String? {
        guard let value = filled(value), !value.contains("/"), value != ".", value != ".." else { return nil }
        return value
    }
}

private struct RecordsEnvelope: Sendable, Decodable {
    let records: [LeaderboardEntry]

    private enum CodingKeys: String, CodingKey {
        case records
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        records = try c.decodeIfPresent([LeaderboardEntry].self, forKey: .records) ?? []
    }
}
