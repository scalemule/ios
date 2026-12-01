import Foundation
import ScaleMuleCore

// MARK: - Board settings

/// How a board divides time. A score belongs to one period of its board;
/// nothing is reset when a new period starts.
///
/// A value this SDK does not know keeps its `rawValue`, so a board with a
/// newer kind of period still decodes.
public struct LeaderboardPeriod: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// One list for all time. Its period key is the empty string.
    public static let allTime = LeaderboardPeriod(rawValue: "none")
    /// One list per calendar day, keyed `2026-11-30`.
    public static let daily = LeaderboardPeriod(rawValue: "daily")
    /// One list per ISO week, keyed `2026-W49`.
    public static let weekly = LeaderboardPeriod(rawValue: "weekly")
    /// One list per calendar month, keyed `2026-11`.
    public static let monthly = LeaderboardPeriod(rawValue: "monthly")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The key of the calendar day `date` falls on where the person is:
    /// `2026-11-30`. This is the `period` to send with a score on a daily
    /// board, and to read "today" as the person sees it.
    ///
    /// The day is taken in the calendar's time zone and always written in the
    /// Gregorian calendar with plain digits, whatever calendar and language
    /// the device uses.
    public static func dayKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let day = gregorian(in: calendar.timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// The key of the period `date` falls in where the person is, for this
    /// kind of period: `""`, `2026-11-30`, `2026-W49` (ISO week) or `2026-11`.
    /// Nil for a kind this SDK does not know.
    public func key(for date: Date = Date(), calendar: Calendar = .current) -> String? {
        switch self {
        case .allTime:
            return ""
        case .daily:
            return Self.dayKey(for: date, calendar: calendar)
        case .weekly:
            var iso = Calendar(identifier: .iso8601)
            iso.timeZone = calendar.timeZone
            let week = iso.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            return String(format: "%04d-W%02d", week.yearForWeekOfYear ?? 0, week.weekOfYear ?? 0)
        case .monthly:
            let month = Self.gregorian(in: calendar.timeZone).dateComponents([.year, .month], from: date)
            return String(format: "%04d-%02d", month.year ?? 0, month.month ?? 0)
        default:
            return nil
        }
    }

    private static func gregorian(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

/// Which score ranks first on a board.
public struct LeaderboardScoreOrder: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The highest score is first.
    public static let highest = LeaderboardScoreOrder(rawValue: "highest")
    /// The lowest score is first (a time, a number of moves).
    public static let lowest = LeaderboardScoreOrder(rawValue: "lowest")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Which of a player's scores a board keeps within one period.
public struct LeaderboardKeepRule: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// A new score replaces the one before it.
    public static let last = LeaderboardKeepRule(rawValue: "last")
    /// A new score replaces the kept one only when it is better.
    public static let best = LeaderboardKeepRule(rawValue: "best")
    /// The first score of a period stands. A later one is answered with the
    /// kept score and `LeaderboardScoreResult.accepted == false`.
    public static let first = LeaderboardKeepRule(rawValue: "first")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - Board

/// A board and its settings, as the app set them in ScaleMule.
public struct Leaderboard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Which score ranks first.
    public let scoreOrder: LeaderboardScoreOrder
    /// How the board divides time.
    public let period: LeaderboardPeriod
    /// Which of a player's scores is kept within one period.
    public let keep: LeaderboardKeepRule
    /// Whether a signed-in player may send their own score. When false only
    /// the app's server writes scores and `submitScore` is refused.
    public let playersCanSubmit: Bool
    /// The lowest score the board accepts, when it has a limit.
    public let minScore: Int?
    /// The highest score the board accepts, when it has a limit.
    public let maxScore: Int?
    /// Whether the board can be read with no one signed in.
    public let publicRead: Bool
    /// How many of a team's best scores make its standing.
    public let teamTopCount: Int
    /// How many of a team's players must have a score before the team is listed.
    public let teamMinPlayers: Int
    /// ISO 8601 timestamp; nil when the server did not send one.
    public let createdAt: String?

    /// `createdAt` as a date, when it parses.
    public var createdDate: Date? { createdAt.flatMap(DateFormatting.parseISO8601) }

    public init(
        id: String,
        name: String,
        scoreOrder: LeaderboardScoreOrder = .highest,
        period: LeaderboardPeriod = .allTime,
        keep: LeaderboardKeepRule = .last,
        playersCanSubmit: Bool = true,
        minScore: Int? = nil,
        maxScore: Int? = nil,
        publicRead: Bool = false,
        teamTopCount: Int = 5,
        teamMinPlayers: Int = 3,
        createdAt: String? = nil
    ) {
        self.id = id
        self.name = name
        self.scoreOrder = scoreOrder
        self.period = period
        self.keep = keep
        self.playersCanSubmit = playersCanSubmit
        self.minScore = minScore
        self.maxScore = maxScore
        self.publicRead = publicRead
        self.teamTopCount = teamTopCount
        self.teamMinPlayers = teamMinPlayers
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name = "leaderboard_name"
        case scoreOrder = "score_type"
        case period, keep
        case playersCanSubmit = "user_writes"
        case minScore = "min_score"
        case maxScore = "max_score"
        case publicRead = "public_read"
        case teamTopCount = "team_top_n"
        case teamMinPlayers = "team_min_players"
        case createdAt = "created_at"
    }

    private enum AlternateKeys: String, CodingKey {
        case name
    }

    /// Settings the server leaves out read as the service's defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        if let value = try c.decodeIfPresent(String.self, forKey: .name) {
            name = value
        } else {
            name = try decoder.container(keyedBy: AlternateKeys.self).decodeIfPresent(String.self, forKey: .name) ?? ""
        }
        scoreOrder = try c.decodeIfPresent(LeaderboardScoreOrder.self, forKey: .scoreOrder) ?? .highest
        period = try c.decodeIfPresent(LeaderboardPeriod.self, forKey: .period) ?? .allTime
        keep = try c.decodeIfPresent(LeaderboardKeepRule.self, forKey: .keep) ?? .last
        playersCanSubmit = try c.decodeIfPresent(Bool.self, forKey: .playersCanSubmit) ?? true
        minScore = try c.decodeIfPresent(Int.self, forKey: .minScore)
        maxScore = try c.decodeIfPresent(Int.self, forKey: .maxScore)
        publicRead = try c.decodeIfPresent(Bool.self, forKey: .publicRead) ?? false
        teamTopCount = try c.decodeIfPresent(Int.self, forKey: .teamTopCount) ?? 5
        teamMinPlayers = try c.decodeIfPresent(Int.self, forKey: .teamMinPlayers) ?? 3
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

// MARK: - Rows

/// One player's place on a board: a row of the rankings, of the rows around
/// the signed-in player, or of the all-time records.
///
/// Names and teams are the player's as they are now, so a renamed player's
/// older scores show the new name.
public struct LeaderboardEntry: Codable, Sendable, Equatable, Identifiable {
    /// The place, starting at 1. Ties are ordered by who got the score first.
    public let rank: Int
    public let userId: String
    /// The name the player chose to be shown with; nil when they chose none.
    /// Show as plain text.
    public let displayName: String?
    /// The team the player stated; nil when they stated none. Show as plain text.
    public let team: String?
    public let score: Int
    /// When the kept score was set: an ISO 8601 timestamp.
    public let achievedAt: String?
    /// The period the score belongs to. Sent with all-time records; nil in
    /// rankings, whose period is on the list.
    public let period: String?
    /// The app's own JSON sent with the score.
    public let metadata: [String: AnyCodable]?
    /// The player's current profile photo (a small square on the public
    /// CDN), filled in by the board on every read; nil when there is none to
    /// show. Only HTTPS links are kept.
    public let avatarURL: URL?

    public var id: String { userId }

    /// `achievedAt` as a date, when it parses.
    public var achievedDate: Date? { achievedAt.flatMap(DateFormatting.parseISO8601) }

    public init(
        rank: Int,
        userId: String,
        displayName: String? = nil,
        team: String? = nil,
        score: Int,
        achievedAt: String? = nil,
        period: String? = nil,
        metadata: [String: AnyCodable]? = nil,
        avatarURL: URL? = nil
    ) {
        self.rank = rank
        self.userId = userId
        self.displayName = displayName
        self.team = team
        self.score = score
        self.achievedAt = achievedAt
        self.period = period
        self.metadata = metadata
        self.avatarURL = avatarURL
    }

    private enum CodingKeys: String, CodingKey {
        case rank
        case userId = "user_id"
        case displayName = "display_name"
        case team, score
        case achievedAt = "achieved_at"
        case period, metadata
        case avatarURL = "avatar_url"
    }

    private enum AlternateKeys: String, CodingKey {
        case rankPosition = "rank_position"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decode(String.self, forKey: .userId)
        score = try c.decode(Int.self, forKey: .score)
        if let value = try c.decodeIfPresent(Int.self, forKey: .rank) {
            rank = value
        } else {
            rank = try decoder.container(keyedBy: AlternateKeys.self).decodeIfPresent(Int.self, forKey: .rankPosition) ?? 0
        }
        displayName = LeaderboardText.shown(try c.decodeIfPresent(String.self, forKey: .displayName))
        team = LeaderboardText.shown(try c.decodeIfPresent(String.self, forKey: .team))
        achievedAt = try c.decodeIfPresent(String.self, forKey: .achievedAt)
        period = try c.decodeIfPresent(String.self, forKey: .period)
        metadata = LeaderboardMetadata.decode(from: c, forKey: .metadata)
        avatarURL = LeaderboardText.photo(try? c.decodeIfPresent(String.self, forKey: .avatarURL))
    }
}

/// One page of a board's rankings for one period.
public struct LeaderboardRankings: Codable, Sendable, Equatable {
    /// The key of the period the rows belong to (`""` on a board without periods).
    public let period: String
    public let entries: [LeaderboardEntry]

    public init(period: String, entries: [LeaderboardEntry]) {
        self.period = period
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey {
        case period
        case entries = "rankings"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        period = try c.decodeIfPresent(String.self, forKey: .period) ?? ""
        entries = try c.decodeIfPresent([LeaderboardEntry].self, forKey: .entries) ?? []
    }
}

/// The signed-in player's own place in one period, with the rows around it.
public struct LeaderboardStanding: Codable, Sendable, Equatable {
    public let period: String
    /// The player's row; nil when they have no score in the period.
    public let entry: LeaderboardEntry?
    /// The rows just above and below, in rank order, with the player's own
    /// row among them.
    public let surrounding: [LeaderboardEntry]

    public init(period: String, entry: LeaderboardEntry?, surrounding: [LeaderboardEntry] = []) {
        self.period = period
        self.entry = entry
        self.surrounding = surrounding
    }

    private enum CodingKeys: String, CodingKey {
        case period, entry, surrounding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        period = try c.decodeIfPresent(String.self, forKey: .period) ?? ""
        entry = try c.decodeIfPresent(LeaderboardEntry.self, forKey: .entry)
        surrounding = try c.decodeIfPresent([LeaderboardEntry].self, forKey: .surrounding) ?? []
    }
}

// MARK: - Teams

/// One team's standing in one period: the average of its best scores.
public struct LeaderboardTeamEntry: Codable, Sendable, Equatable, Identifiable {
    public let rank: Int
    /// The team as its players stated it. Show as plain text.
    public let team: String
    /// The average of the team's best scores, to one decimal.
    public let score: Double
    /// How many scores the average was taken over. This is not how many
    /// players the team has.
    public let playersCounted: Int

    public var id: String { team }

    public init(rank: Int, team: String, score: Double, playersCounted: Int) {
        self.rank = rank
        self.team = team
        self.score = score
        self.playersCounted = playersCounted
    }

    private enum CodingKeys: String, CodingKey {
        case rank, team, score
        case playersCounted = "players_counted"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rank = try c.decodeIfPresent(Int.self, forKey: .rank) ?? 0
        team = try c.decode(String.self, forKey: .team)
        score = try c.decode(Double.self, forKey: .score)
        playersCounted = try c.decodeIfPresent(Int.self, forKey: .playersCounted) ?? 0
    }
}

/// A board's team standings for one period. Only teams with enough players
/// who have a score are listed (`Leaderboard.teamMinPlayers`).
public struct LeaderboardTeamStandings: Codable, Sendable, Equatable {
    public let period: String
    public let teams: [LeaderboardTeamEntry]

    public init(period: String, teams: [LeaderboardTeamEntry]) {
        self.period = period
        self.teams = teams
    }

    private enum CodingKeys: String, CodingKey {
        case period, teams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        period = try c.decodeIfPresent(String.self, forKey: .period) ?? ""
        teams = try c.decodeIfPresent([LeaderboardTeamEntry].self, forKey: .teams) ?? []
    }
}

// MARK: - Scores

/// The answer to sending a score.
public struct LeaderboardScoreResult: Codable, Sendable, Equatable {
    public let userId: String
    /// The key of the period the score went to.
    public let period: String
    /// The score the board keeps now. It differs from the score sent when
    /// the board's rule kept an earlier or a better one.
    public let score: Int
    /// Whether the score sent is the one kept.
    public let accepted: Bool
    /// The player's place in the period now; nil when the server did not say.
    public let rank: Int?
    /// The app's own JSON kept with the score.
    public let metadata: [String: AnyCodable]?

    public init(
        userId: String,
        period: String,
        score: Int,
        accepted: Bool,
        rank: Int? = nil,
        metadata: [String: AnyCodable]? = nil
    ) {
        self.userId = userId
        self.period = period
        self.score = score
        self.accepted = accepted
        self.rank = rank
        self.metadata = metadata
    }

    private enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case period, score, accepted, rank, metadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? ""
        period = try c.decodeIfPresent(String.self, forKey: .period) ?? ""
        score = try c.decode(Int.self, forKey: .score)
        accepted = try c.decodeIfPresent(Bool.self, forKey: .accepted) ?? true
        rank = try c.decodeIfPresent(Int.self, forKey: .rank)
        metadata = LeaderboardMetadata.decode(from: c, forKey: .metadata)
    }
}

// MARK: - Player

/// The name and team the signed-in player is shown with on every board of
/// the app. Teams are stated by players and not checked.
public struct LeaderboardPlayer: Codable, Sendable, Equatable {
    /// Nil until the player chooses a name.
    public let displayName: String?
    /// Nil when the player states no team.
    public let team: String?
    /// When the player may next change team: an ISO 8601 timestamp. Nil when
    /// they may change now. Taking the team off is always allowed.
    public let canChangeTeamAt: String?

    /// `canChangeTeamAt` as a date, when it parses.
    public var canChangeTeamDate: Date? { canChangeTeamAt.flatMap(DateFormatting.parseISO8601) }

    /// Whole days until the player may change team, counted up; 0 when they
    /// may change now.
    public func daysUntilTeamChange(from now: Date = Date()) -> Int {
        guard let date = canChangeTeamDate else { return 0 }
        let seconds = date.timeIntervalSince(now)
        return seconds > 0 ? Int((seconds / 86_400).rounded(.up)) : 0
    }

    public init(displayName: String? = nil, team: String? = nil, canChangeTeamAt: String? = nil) {
        self.displayName = displayName
        self.team = team
        self.canChangeTeamAt = canChangeTeamAt
    }

    private enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case team
        case canChangeTeamAt = "can_change_team_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displayName = LeaderboardText.shown(try c.decodeIfPresent(String.self, forKey: .displayName))
        team = LeaderboardText.shown(try c.decodeIfPresent(String.self, forKey: .team))
        canChangeTeamAt = try c.decodeIfPresent(String.self, forKey: .canChangeTeamAt)
    }
}

// MARK: - Decoding helpers

enum LeaderboardText {
    /// A name or team to show: trimmed, and nil when nothing is left.
    static func shown(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// A photo link to show: HTTPS with a host, else nil. An odd value never
    /// fails a row.
    static func photo(_ text: String?) -> URL? {
        guard let trimmed = shown(text), let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

enum LeaderboardMetadata {
    /// Metadata arrives as a JSON object, or as that object written into a
    /// string. Anything else reads as none, so one odd row never fails a list.
    static func decode<Key: CodingKey>(from container: KeyedDecodingContainer<Key>, forKey key: Key) -> [String: AnyCodable]? {
        if let object = try? container.decodeIfPresent([String: AnyCodable].self, forKey: key) {
            return object
        }
        guard let text = try? container.decodeIfPresent(String.self, forKey: key),
              let object = try? JSONDecoder().decode([String: AnyCodable].self, from: Data(text.utf8)) else {
            return nil
        }
        return object
    }
}
