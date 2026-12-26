import Foundation
import ScaleMuleCore

// MARK: - Stamps

/// One thing to do towards a stamp that is earned by doing several different things.
public struct EngagementStep: Sendable, Decodable, Equatable, Identifiable {
    public let activityKey: String
    public let title: String
    public let done: Bool

    public var id: String { activityKey }

    private enum CodingKeys: String, CodingKey {
        case title, done
        case activityKey = "activity_key"
    }

    public init(activityKey: String, title: String, done: Bool) {
        self.activityKey = activityKey
        self.title = title
        self.done = done
    }
}

/// A stamp on a shelf: earned, or still open with how far along its owner is.
///
/// A stamp belongs to a person (`subjectKind == "user"`) or to a shared entity
/// such as a pet (`"entity"`). The same key can sit on many shelves, so `id`
/// names the stamp on one shelf.
public struct EngagementStamp: Sendable, Decodable, Equatable, Identifiable {
    public let key: String
    /// `user` or `entity`.
    public let subjectKind: String
    public let subjectId: String
    public let title: String
    /// What it says once earned.
    public let detail: String
    /// How to earn it.
    public let hint: String
    /// A name the app maps to its own artwork (`star`, `paw`, `map`).
    public let icon: String
    public let category: String
    public let earned: Bool
    public let earnedAt: Date?
    /// Present on an earned stamp; pass it to `markSeen`.
    public let awardId: String?
    /// Earned and not yet shown to its owner.
    public let isNew: Bool
    public let have: Int
    public let need: Int
    public let steps: [EngagementStep]

    public var id: String { "\(subjectKind):\(subjectId):\(key)" }
    public var isForEntity: Bool { subjectKind == "entity" }
    /// 0 to 1.
    public var progress: Double { need > 0 ? min(1, Double(have) / Double(need)) : 0 }

    private enum CodingKeys: String, CodingKey {
        case key, title, hint, icon, category, earned, have, need, steps
        case detail = "description"
        case subjectKind = "subject_kind"
        case subjectId = "subject_id"
        case earnedAt = "earned_at"
        case awardId = "award_id"
        case isNew = "is_new"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        subjectKind = try c.decodeIfPresent(String.self, forKey: .subjectKind) ?? "user"
        subjectId = try c.decodeIfPresent(String.self, forKey: .subjectId) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        hint = try c.decodeIfPresent(String.self, forKey: .hint) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "star"
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        earned = try c.decodeIfPresent(Bool.self, forKey: .earned) ?? false
        earnedAt = EngagementDecoding.date(try c.decodeIfPresent(String.self, forKey: .earnedAt))
        awardId = try c.decodeIfPresent(String.self, forKey: .awardId)
        isNew = try c.decodeIfPresent(Bool.self, forKey: .isNew) ?? false
        have = try c.decodeIfPresent(Int.self, forKey: .have) ?? 0
        need = try c.decodeIfPresent(Int.self, forKey: .need) ?? 1
        steps = try c.decodeIfPresent([EngagementStep].self, forKey: .steps) ?? []
    }
}

// MARK: - Streak

/// One week of a streak's recent history.
public struct EngagementWeek: Sendable, Decodable, Equatable, Identifiable {
    public enum State: String, Sendable, Decodable {
        /// Something that counts happened that week.
        case done
        /// Missed, and the streak went on.
        case protected
        case missed
        /// The week now, with nothing done yet.
        case open
        /// Before the streak could be counted.
        case before
    }

    /// The Monday, as `2026-12-14`.
    public let weekStart: String
    public let state: State

    public var id: String { weekStart }

    private enum CodingKeys: String, CodingKey {
        case state
        case weekStart = "week_start"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try c.decode(String.self, forKey: .weekStart)
        state = State(rawValue: try c.decodeIfPresent(String.self, forKey: .state) ?? "") ?? .before
    }
}

/// Something that keeps a streak's week when done once in it.
public struct EngagementKeep: Sendable, Decodable, Equatable, Identifiable {
    public let activityKey: String
    public let title: String

    public var id: String { activityKey }

    private enum CodingKeys: String, CodingKey {
        case title
        case activityKey = "activity_key"
    }
}

/// A weekly streak: weeks in a row with at least one thing done.
public struct EngagementStreak: Sendable, Decodable, Equatable {
    public let ruleKey: String
    public let title: String
    /// Weeks in a row. A protected week keeps the row and is not counted.
    public let current: Int
    public let longest: Int
    public let thisWeekDone: Bool
    /// The Monday of the week now, as `2026-12-14`, in the app's time zone.
    public let weekStart: String
    /// Missed weeks this month that would still not end the streak.
    public let protectedLeft: Int
    public let protectedPerMonth: Int
    /// Oldest first; the week now is last.
    public let weeks: [EngagementWeek]
    /// Any one of these in a week keeps the week.
    public let keeps: [EngagementKeep]

    private enum CodingKeys: String, CodingKey {
        case title, current, longest, weeks, keeps
        case ruleKey = "rule_key"
        case thisWeekDone = "this_week_done"
        case weekStart = "week_start"
        case protectedLeft = "protected_left"
        case protectedPerMonth = "protected_per_month"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruleKey = try c.decodeIfPresent(String.self, forKey: .ruleKey) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        current = try c.decodeIfPresent(Int.self, forKey: .current) ?? 0
        longest = try c.decodeIfPresent(Int.self, forKey: .longest) ?? 0
        thisWeekDone = try c.decodeIfPresent(Bool.self, forKey: .thisWeekDone) ?? false
        weekStart = try c.decodeIfPresent(String.self, forKey: .weekStart) ?? ""
        protectedLeft = try c.decodeIfPresent(Int.self, forKey: .protectedLeft) ?? 0
        protectedPerMonth = try c.decodeIfPresent(Int.self, forKey: .protectedPerMonth) ?? 0
        weeks = try c.decodeIfPresent([EngagementWeek].self, forKey: .weeks) ?? []
        keeps = try c.decodeIfPresent([EngagementKeep].self, forKey: .keeps) ?? []
    }
}

// MARK: - Weekly picks

/// One of the week's picks: something to discover, learn or play.
public struct EngagementPick: Sendable, Decodable, Equatable, Identifiable {
    public let id: String
    /// `discover`, `learn` or `play`.
    public let slot: String
    /// What it opens: `quiz`, `poll`, `place`, `rescue`, `event`, `contest`.
    public let kind: String
    /// The id of that thing where it lives.
    public let refId: String
    public let title: String
    public let body: String
    public let minutes: Int
    public let actionLabel: String
    /// The signed-in person has done it this week.
    public let done: Bool

    private enum CodingKeys: String, CodingKey {
        case id, slot, kind, title, body, minutes, done
        case refId = "ref_id"
        case actionLabel = "action_label"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slot = try c.decodeIfPresent(String.self, forKey: .slot) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        refId = try c.decodeIfPresent(String.self, forKey: .refId) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 1
        actionLabel = try c.decodeIfPresent(String.self, forKey: .actionLabel) ?? "Open"
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
    }
}

/// The picks of one week.
public struct EngagementPicks: Sendable, Decodable, Equatable {
    /// Monday and Sunday, as `2026-12-14`.
    public let weekStart: String
    public let weekEnd: String
    public let picks: [EngagementPick]
    public let doneCount: Int

    public var allDone: Bool { !picks.isEmpty && doneCount >= picks.count }

    private enum CodingKeys: String, CodingKey {
        case picks
        case weekStart = "week_start"
        case weekEnd = "week_end"
        case doneCount = "done_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try c.decodeIfPresent(String.self, forKey: .weekStart) ?? ""
        weekEnd = try c.decodeIfPresent(String.self, forKey: .weekEnd) ?? ""
        picks = try c.decodeIfPresent([EngagementPick].self, forKey: .picks) ?? []
        doneCount = try c.decodeIfPresent(Int.self, forKey: .doneCount) ?? 0
    }
}

// MARK: - Summary

/// What the app has switched on. A part that is off should not be shown.
public struct EngagementSwitches: Sendable, Decodable, Equatable {
    public let awards: Bool
    public let streaks: Bool
    public let picks: Bool
    public let quizzes: Bool
    public let collections: Bool
    public let sharing: Bool
    public let reminders: Bool
    public let challenges: Bool
    /// The yearly summary.
    public let recaps: Bool
    /// Pet friends and their private comparison.
    public let comparisons: Bool
    /// Perks a stamp opens.
    public let rewards: Bool

    public var anyOn: Bool { awards || streaks || picks || quizzes || collections || challenges || recaps || comparisons || rewards }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        awards = try c.decodeIfPresent(Bool.self, forKey: .awards) ?? false
        streaks = try c.decodeIfPresent(Bool.self, forKey: .streaks) ?? false
        picks = try c.decodeIfPresent(Bool.self, forKey: .picks) ?? false
        quizzes = try c.decodeIfPresent(Bool.self, forKey: .quizzes) ?? false
        collections = try c.decodeIfPresent(Bool.self, forKey: .collections) ?? false
        sharing = try c.decodeIfPresent(Bool.self, forKey: .sharing) ?? false
        reminders = try c.decodeIfPresent(Bool.self, forKey: .reminders) ?? false
        challenges = try c.decodeIfPresent(Bool.self, forKey: .challenges) ?? false
        recaps = try c.decodeIfPresent(Bool.self, forKey: .recaps) ?? false
        comparisons = try c.decodeIfPresent(Bool.self, forKey: .comparisons) ?? false
        rewards = try c.decodeIfPresent(Bool.self, forKey: .rewards) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case awards, streaks, picks, quizzes, collections, sharing, reminders, challenges, recaps, comparisons, rewards
    }
}

/// Everything a home screen needs, in one read.
public struct EngagementSummary: Sendable, Decodable, Equatable {
    public let switches: EngagementSwitches
    /// Nil when streaks are off or the app has no streak rule.
    public let streak: EngagementStreak?
    /// The person's own stamps, earned and open.
    public let stamps: [EngagementStamp]
    /// Earned stamps nobody has been shown yet: the person's, and those of
    /// the entities asked about. Show them, then call `markSeen`.
    public let newStamps: [EngagementStamp]
    /// Nil when picks are off or the week has none.
    public let picks: EngagementPicks?
    /// Open challenges, and those that ended in the last week.
    public let challenges: [EngagementChallenge]
    /// Pets asked about that are not this person's to manage, or could not be checked just now.
    public let entitiesSkipped: [String]
    public let savedCount: Int

    public func stamp(_ key: String) -> EngagementStamp? { stamps.first { $0.key == key } }

    private enum CodingKeys: String, CodingKey {
        case switches, streak, stamps, picks, challenges
        case entitiesSkipped = "entities_skipped"
        case newStamps = "new_stamps"
        case savedCount = "saved_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switches = try c.decode(EngagementSwitches.self, forKey: .switches)
        streak = try c.decodeIfPresent(EngagementStreak.self, forKey: .streak)
        stamps = try c.decodeIfPresent([EngagementStamp].self, forKey: .stamps) ?? []
        newStamps = try c.decodeIfPresent([EngagementStamp].self, forKey: .newStamps) ?? []
        picks = try c.decodeIfPresent(EngagementPicks.self, forKey: .picks)
        challenges = try c.decodeIfPresent([EngagementChallenge].self, forKey: .challenges) ?? []
        entitiesSkipped = try c.decodeIfPresent([String].self, forKey: .entitiesSkipped) ?? []
        savedCount = try c.decodeIfPresent(Int.self, forKey: .savedCount) ?? 0
    }
}

// MARK: - Quizzes

public struct EngagementQuestion: Sendable, Decodable, Equatable, Identifiable {
    /// From 1.
    public let position: Int
    public let prompt: String
    public let choices: [String]
    /// What the person chose (from 0); nil until they answer.
    public let chosen: Int?
    /// The right answer (from 0); nil until the person has answered.
    public let correctIndex: Int?
    public let explanation: String?

    public var id: Int { position }
    public var isAnswered: Bool { chosen != nil }

    private enum CodingKeys: String, CodingKey {
        case position, prompt, choices, chosen, explanation
        case correctIndex = "correct_index"
    }
}

public struct EngagementQuiz: Sendable, Decodable, Equatable, Identifiable {
    public let id: String
    public let slug: String
    public let title: String
    public let intro: String
    public let questionCount: Int
    public let questions: [EngagementQuestion]
    public let answered: Int
    public let correctCount: Int
    public let completed: Bool
    /// A personality game: no right answers, and an outcome at the end.
    public let isPersonality: Bool
    public let outcome: EngagementOutcome?

    /// The next question to answer, or nil when the quiz is finished.
    public var next: EngagementQuestion? { questions.first { !$0.isAnswered } }

    private enum CodingKeys: String, CodingKey {
        case id, slug, title, intro, questions, answered, completed, kind, outcome
        case questionCount = "question_count"
        case correctCount = "correct_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        intro = try c.decodeIfPresent(String.self, forKey: .intro) ?? ""
        questionCount = try c.decodeIfPresent(Int.self, forKey: .questionCount) ?? 0
        questions = try c.decodeIfPresent([EngagementQuestion].self, forKey: .questions) ?? []
        answered = try c.decodeIfPresent(Int.self, forKey: .answered) ?? 0
        correctCount = try c.decodeIfPresent(Int.self, forKey: .correctCount) ?? 0
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        isPersonality = try c.decodeIfPresent(String.self, forKey: .kind) == "personality"
        outcome = try c.decodeIfPresent(EngagementOutcome.self, forKey: .outcome)
    }
}

/// What came of one answer.
public struct EngagementAnswer: Sendable, Decodable, Equatable {
    public let position: Int
    /// What is stored for the question. When it was answered before, this is
    /// the earlier answer, not the one just sent.
    public let chosen: Int
    public let correct: Bool
    public let correctIndex: Int
    public let explanation: String
    public let answered: Int
    public let correctCount: Int
    public let questionCount: Int
    public let completed: Bool
    /// Stamps this answer earned.
    public let newStamps: [EngagementStamp]
    /// What a personality game says, with its last answer.
    public let outcome: EngagementOutcome?

    private enum CodingKeys: String, CodingKey {
        case position, chosen, correct, explanation, answered, completed, outcome
        case correctIndex = "correct_index"
        case correctCount = "correct_count"
        case questionCount = "question_count"
        case newStamps = "new_stamps"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decode(Int.self, forKey: .position)
        chosen = try c.decode(Int.self, forKey: .chosen)
        correct = try c.decodeIfPresent(Bool.self, forKey: .correct) ?? false
        correctIndex = try c.decodeIfPresent(Int.self, forKey: .correctIndex) ?? 0
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation) ?? ""
        answered = try c.decodeIfPresent(Int.self, forKey: .answered) ?? 0
        correctCount = try c.decodeIfPresent(Int.self, forKey: .correctCount) ?? 0
        questionCount = try c.decodeIfPresent(Int.self, forKey: .questionCount) ?? 0
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        newStamps = try c.decodeIfPresent([EngagementStamp].self, forKey: .newStamps) ?? []
        outcome = try c.decodeIfPresent(EngagementOutcome.self, forKey: .outcome)
    }
}

// MARK: - Collection

/// Something a person saved, by reference: the place or rescue itself is read
/// where it lives.
public struct EngagementSavedItem: Sendable, Decodable, Equatable, Identifiable {
    public let kind: String
    public let refId: String
    public let savedAt: Date?

    public var id: String { "\(kind):\(refId)" }

    private enum CodingKeys: String, CodingKey {
        case kind
        case refId = "ref_id"
        case savedAt = "saved_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        refId = try c.decode(String.self, forKey: .refId)
        savedAt = EngagementDecoding.date(try c.decodeIfPresent(String.self, forKey: .savedAt))
    }
}

public struct EngagementCollection: Sendable, Decodable, Equatable {
    /// Newest first; 500 at most.
    public let items: [EngagementSavedItem]
    /// How many are saved of each kind, whatever kind was asked for.
    public let counts: [String: Int]

    public func contains(kind: String, refId: String) -> Bool {
        items.contains { $0.kind == kind && $0.refId == refId }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([EngagementSavedItem].self, forKey: .items) ?? []
        counts = try c.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
    }

    private enum CodingKeys: String, CodingKey { case items, counts }
}

/// What came of saving or removing something.
public struct EngagementSaveResult: Sendable, Decodable, Equatable {
    public let kind: String
    public let refId: String
    public let saved: Bool
    /// Stamps the save earned.
    public let newStamps: [EngagementStamp]

    private enum CodingKeys: String, CodingKey {
        case kind, saved
        case refId = "ref_id"
        case newStamps = "new_stamps"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        refId = try c.decodeIfPresent(String.self, forKey: .refId) ?? ""
        saved = try c.decodeIfPresent(Bool.self, forKey: .saved) ?? false
        newStamps = try c.decodeIfPresent([EngagementStamp].self, forKey: .newStamps) ?? []
    }
}

// MARK: - Errors

/// Why the service refused, from an error's `rawCode`.
public enum EngagementError: Error, Equatable, Sendable {
    /// No one is signed in.
    case notSignedIn
    /// The app has not switched this part on. Hide it.
    case featureOff
    /// Quiz questions are answered in order.
    case answerInOrder
    /// The account was deleted while its session was still open. Sign the person out.
    case accountDeleted
    /// The person has saved as many things as one collection holds.
    case collectionFull(String)
    /// Whether the person looks after this pet could not be checked. Try again.
    case tryAgain(String)
    /// The pet has other owners now: what was agreed to is over. Ask again.
    case ownersChanged(String)
    /// What was asked for is not there (any more): a quiz that has ended, a pet
    /// the person does not look after.
    case notFound(String)
    case other(String)

    public init(_ error: ApiError) {
        switch error.rawCode ?? "" {
        case EngagementService.notSignedInCode: self = .notSignedIn
        case "FEATURE_OFF": self = .featureOff
        case "ANSWER_IN_ORDER": self = .answerInOrder
        case "ACCOUNT_DELETED": self = .accountDeleted
        case "COLLECTION_FULL": self = .collectionFull(error.message)
        case "ENTITY_ACCESS_NOT_READY": self = .tryAgain(error.message)
        case "OWNERS_CHANGED": self = .ownersChanged(error.message)
        default:
            switch error.statusCode {
            case 401: self = .notSignedIn
            case 404: self = .notFound(error.message)
            default: self = .other(error.message)
            }
        }
    }
}

// MARK: - Decoding helpers

enum EngagementDecoding {
    static func date(_ text: String?) -> Date? {
        text.flatMap(DateFormatting.parseISO8601)
    }
}
