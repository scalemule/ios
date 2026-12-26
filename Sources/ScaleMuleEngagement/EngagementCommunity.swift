import Foundation
import ScaleMuleCore

// Challenges, towns, personality games, sharing, pet friends, the weekly reminder and the year.
// Each part is off until the app switches it on (`EngagementSwitches`).

// MARK: - Challenges

/// A town's part in a challenge. Only towns with enough people in it are listed.
public struct EngagementTownStanding: Sendable, Decodable, Equatable, Identifiable {
    public let areaKey: String
    public let name: String
    public let amount: Int
    public let people: Int
    /// The town the person chose to count for.
    public let mine: Bool

    public var id: String { areaKey }

    private enum CodingKeys: String, CodingKey {
        case name, amount, people, mine
        case areaKey = "area_key"
    }
}

public struct EngagementChallenge: Sendable, Decodable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Decodable, Equatable {
        /// A goal of one's own.
        case personal
        /// Everyone adds to one total.
        case together
        /// One total, shown by town too.
        case towns

        /// A kind this build does not know reads as one's own: it has no total to show.
        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .personal
        }
    }

    public let key: String
    public let kind: Kind
    public let title: String
    public let body: String
    public let icon: String
    /// What counts toward it.
    public let activityKey: String
    public let activityTitle: String
    /// First and last day that count, `YYYY-MM-DD` in the app's time zone.
    public let startsOn: String
    public let endsOn: String
    public let daysLeft: Int
    public let ended: Bool
    public let goal: Int
    /// What the person added.
    public let mine: Int
    /// Everyone's total, and how many people added to it; nil for one's own goal.
    public let total: Int?
    public let people: Int?
    /// The person finished it: their own goal, or a shared goal they added to.
    public let done: Bool
    /// A shared goal was reached.
    public let reached: Bool
    public let towns: [EngagementTownStanding]

    public var id: String { key }
    /// 0 to 1.
    public var progress: Double { goal > 0 ? min(1, Double(total ?? mine) / Double(goal)) : 0 }

    private enum CodingKeys: String, CodingKey {
        case key, kind, title, body, icon, ended, goal, mine, total, people, done, reached, towns
        case activityKey = "activity_key"
        case activityTitle = "activity_title"
        case startsOn = "starts_on"
        case endsOn = "ends_on"
        case daysLeft = "days_left"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .personal
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        activityKey = try c.decodeIfPresent(String.self, forKey: .activityKey) ?? ""
        activityTitle = try c.decodeIfPresent(String.self, forKey: .activityTitle) ?? ""
        startsOn = try c.decodeIfPresent(String.self, forKey: .startsOn) ?? ""
        endsOn = try c.decodeIfPresent(String.self, forKey: .endsOn) ?? ""
        daysLeft = try c.decodeIfPresent(Int.self, forKey: .daysLeft) ?? 0
        ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
        goal = try c.decodeIfPresent(Int.self, forKey: .goal) ?? 0
        mine = try c.decodeIfPresent(Int.self, forKey: .mine) ?? 0
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        people = try c.decodeIfPresent(Int.self, forKey: .people)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        reached = try c.decodeIfPresent(Bool.self, forKey: .reached) ?? false
        towns = try c.decodeIfPresent([EngagementTownStanding].self, forKey: .towns) ?? []
    }
}

public struct EngagementArea: Sendable, Decodable, Equatable, Identifiable {
    public let areaKey: String
    public let name: String

    public var id: String { areaKey }

    private enum CodingKeys: String, CodingKey {
        case name
        case areaKey = "area_key"
    }
}

/// The towns to choose from, and the one the person counts for.
public struct EngagementAreas: Sendable, Decodable, Equatable {
    public let areas: [EngagementArea]
    public let mine: String?
}

// MARK: - Personality games

/// What a finished personality game says.
public struct EngagementOutcome: Sendable, Decodable, Equatable {
    public let title: String
    public let body: String
    public let icon: String
}

// MARK: - The weekly reminder

public struct EngagementReminder: Sendable, Decodable, Equatable {
    public let on: Bool
    /// 1 Monday to 7 Sunday.
    public let weekday: Int
    /// 0 to 23, in the app's time zone.
    public let hour: Int
}

// MARK: - The year

public struct EngagementRecap: Sendable, Decodable, Equatable {
    public struct Line: Sendable, Decodable, Equatable, Identifiable {
        public let activityKey: String
        public let title: String
        public let count: Int
        public var id: String { activityKey }

        private enum CodingKeys: String, CodingKey {
            case title, count
            case activityKey = "activity_key"
        }
    }

    public struct Stamp: Sendable, Decodable, Equatable, Identifiable {
        public let key: String
        public let title: String
        public let icon: String
        public var id: String { key }
    }

    public let year: Int
    /// The year is not over.
    public let soFar: Bool
    /// Most done first.
    public let activities: [Line]
    public let weeksActive: Int
    /// The longest run of weeks with something in it.
    public let bestRun: Int
    public let places: Int
    public let towns: Int
    public let stamps: [Stamp]

    public var isEmpty: Bool { activities.isEmpty && stamps.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case year, activities, places, towns, stamps
        case soFar = "so_far"
        case weeksActive = "weeks_active"
        case bestRun = "best_run"
    }
}

// MARK: - Sharing

/// Something chosen to be shown by a link. A pet's waits until every owner agreed.
public struct EngagementShare: Sendable, Decodable, Equatable, Identifiable {
    public enum State: String, Sendable, Decodable, Equatable {
        case waiting, on, off

        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off
        }
    }

    public let id: String
    public let state: State
    /// What the link carries; nil until it is on.
    public let token: String?
    public let subjectKind: String
    public let subjectId: String
    /// `stamp` or `recap`.
    public let item: String
    /// The stamp's `awardId`, or the year.
    public let itemRef: String?
    /// Owners who agreed, and how many have to.
    public let agreed: Int
    public let needed: Int
    public let agreedByMe: Bool

    private enum CodingKeys: String, CodingKey {
        case id, state, token, item, agreed, needed
        case itemRef = "item_ref"
        case subjectKind = "subject_kind"
        case subjectId = "subject_id"
        case agreedByMe = "agreed_by_me"
    }
}

// MARK: - Pet friends

/// Two pets whose people compare, or were asked to compare, what they have done.
public struct EngagementFriendship: Sendable, Decodable, Equatable, Identifiable {
    public enum State: String, Sendable, Decodable, Equatable {
        case waiting, on, ended

        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .ended
        }
    }

    public let id: String
    /// The person's own pet, and the other.
    public let entityId: String
    public let friendId: String
    /// The other pet's name: told to who was asked, and to who asked once everyone agreed.
    public let friendName: String?
    public let state: State
    /// This side asked; otherwise it was asked.
    public let askedByUs: Bool
    /// Owners on this side who agreed, and how many have to. The other side's are not told.
    public let agreed: Int
    public let needed: Int
    public let agreedByMe: Bool

    private enum CodingKeys: String, CodingKey {
        case id, state, agreed, needed
        case entityId = "entity_id"
        case friendId = "friend_id"
        case friendName = "friend_name"
        case askedByUs = "asked_by_us"
        case agreedByMe = "agreed_by_me"
    }
}

public struct EngagementComparison: Sendable, Decodable, Equatable {
    public struct Side: Sendable, Decodable, Equatable, Identifiable {
        public struct Done: Sendable, Decodable, Equatable, Identifiable {
            public let title: String
            public let count: Int
            public var id: String { title }
        }

        public let entityId: String
        public let name: String?
        public let stamps: [EngagementRecap.Stamp]
        public let done: [Done]
        public var id: String { entityId }

        private enum CodingKeys: String, CodingKey {
            case stamps, done, name
            case entityId = "entity_id"
        }
    }

    public let pets: [Side]
    /// Keys of the stamps both hold.
    public let both: [String]
}

// MARK: - Calls

extension EngagementService {
    /// Open challenges, and those that ended in the last week. Needs no account; signed in,
    /// what the person added is filled in. `summary()` has the same list.
    public func challenges() async -> ApiResponse<[EngagementChallenge]> {
        struct Answer: Decodable, Sendable { let challenges: [EngagementChallenge] }
        let answer: ApiResponse<Answer> = await openRead("/v1/engagement/challenges")
        return answer.map(\.challenges)
    }

    /// The towns a person can count for.
    public func areas() async -> ApiResponse<EngagementAreas> { await openRead("/v1/engagement/areas") }

    /// Count for this town, or for none. What the person already added moves with them.
    public func setArea(_ areaKey: String?) async -> ApiResponse<String?> {
        struct Answer: Decodable, Sendable { let mine: String? }
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        let answer: ApiResponse<Answer> = await client.request(RequestOptions(
            method: .put, path: "/v1/engagement/me/area", body: ["area_key": areaKey ?? ""], credential: .accessToken
        ))
        return answer.map(\.mine)
    }

    /// Take a personality game from the start. It counts once, however often it is taken.
    public func takeAgain(quizId: String) async -> ApiResponse<EngagementQuiz> {
        await send(.post, "quizzes/\(Self.segment(quizId))/again", body: [:])
    }

    public func reminder() async -> ApiResponse<EngagementReminder> { await send(.get, "me/reminder") }

    public func setReminder(on: Bool, weekday: Int, hour: Int) async -> ApiResponse<EngagementReminder> {
        await send(.put, "me/reminder", body: ["on": on, "weekday": weekday, "hour": hour])
    }

    /// A person's year, or with `entityId` that of a pet they own or manage. Without a year: this one.
    public func recap(year: Int? = nil, entityId: String? = nil) async -> ApiResponse<EngagementRecap> {
        let path = entityId.map { "entities/\(Self.segment($0))/recap" } ?? "me/recap"
        return await send(.get, path, query: year.map { ["year": String($0)] })
    }

    /// Show an earned stamp by a link. A pet's waits for its other owners.
    public func share(stamp awardId: String) async -> ApiResponse<EngagementShare> {
        await send(.post, "shares", body: ["award_id": awardId])
    }

    public func share(year: Int, entityId: String? = nil) async -> ApiResponse<EngagementShare> {
        var body: [String: any Sendable] = ["year": year]
        if let entityId { body["entity_id"] = entityId }
        return await send(.post, "shares", body: body)
    }

    /// What is shown, or waits for someone to agree: the person's own, or a pet's.
    public func shares(entityId: String? = nil) async -> ApiResponse<[EngagementShare]> {
        struct Answer: Decodable, Sendable { let shares: [EngagementShare] }
        let answer: ApiResponse<Answer> = await send(.get, entityId.map { "entities/\(Self.segment($0))/shares" } ?? "me/shares")
        return answer.map(\.shares)
    }

    public func approveShare(id: String) async -> ApiResponse<EngagementShare> {
        await send(.post, "shares/\(Self.segment(id))/approve", body: [:])
    }

    /// Take it down. The link shows nothing from then on.
    public func withdrawShare(id: String) async -> ApiResponse<Void> {
        struct Answer: Decodable, Sendable { let state: String }
        let answer: ApiResponse<Answer> = await send(.delete, "shares/\(Self.segment(id))")
        return answer.map { _ in () }
    }

    public func friends(entityId: String) async -> ApiResponse<[EngagementFriendship]> {
        struct Answer: Decodable, Sendable { let friends: [EngagementFriendship] }
        let answer: ApiResponse<Answer> = await send(.get, "entities/\(Self.segment(entityId))/friends")
        return answer.map(\.friends)
    }

    /// Ask the people of another pet to compare. It starts once every owner on both sides agreed.
    public func askToCompare(entityId: String, with friendId: String) async -> ApiResponse<EngagementFriendship> {
        await send(.post, "entities/\(Self.segment(entityId))/friends", body: ["entity_id": friendId])
    }

    public func approveFriendship(id: String, for entityId: String) async -> ApiResponse<EngagementFriendship> {
        await send(.post, "friendships/\(Self.segment(id))/approve", body: ["entity_id": entityId])
    }

    /// End it, or turn it down. The other side's view is gone at once.
    public func endFriendship(id: String) async -> ApiResponse<Void> {
        struct Answer: Decodable, Sendable { let state: String }
        let answer: ApiResponse<Answer> = await send(.delete, "friendships/\(Self.segment(id))")
        return answer.map { _ in () }
    }

    public func compare(friendshipId: String) async -> ApiResponse<EngagementComparison> {
        await send(.get, "friendships/\(Self.segment(friendshipId))/compare")
    }

    private func send<T: Decodable & Sendable>(
        _ method: HTTPMethod, _ path: String, query: [String: String]? = nil, body: [String: any Sendable]? = nil
    ) async -> ApiResponse<T> {
        guard await isSignedIn() else { return .failure(Self.notSignedIn) }
        return await client.request(RequestOptions(
            method: method, path: "/v1/engagement/" + path, body: body, query: query, credential: .accessToken
        ))
    }

    /// For everyone, and with a session also what is the person's own. A session that has
    /// ended does not stand in the way.
    private func openRead<T: Decodable & Sendable>(_ path: String) async -> ApiResponse<T> {
        let first: ApiResponse<T> = await client.request(RequestOptions(method: .get, path: path, credential: .accessToken))
        guard case .failure(let error) = first, error.statusCode == 401 else { return first }
        return await client.request(RequestOptions(method: .get, path: path, credential: .none))
    }
}
