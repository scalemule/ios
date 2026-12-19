import Foundation
import ScaleMuleCore

// MARK: - Contest

/// A contest an app runs ("Pet of the Month"), with the rules the app set for it.
public struct Contest: Sendable, Decodable, Equatable {
    public let slug: String
    public let title: String
    /// The kind of shared entity people enter (`pet`).
    public let subjectKind: String
    /// `week` or `month`.
    public let period: String
    /// `all`: one round for everyone. `area`: one round per area.
    public let scope: String
    /// The time zone a day, a week and a month begin in.
    public let timezone: String
    public let votesPerDay: Int
    public let entriesPerPerson: Int
    /// The official rules. Show them before a person enters.
    public let rulesURL: URL?
    public let rulesVersion: String
    /// `active`, `paused` or `ended`.
    public let status: String

    public var isActive: Bool { status == "active" }
    public var isByArea: Bool { scope == "area" }

    private enum CodingKeys: String, CodingKey {
        case slug, title, period, scope, timezone, status
        case subjectKind = "subject_kind"
        case votesPerDay = "votes_per_day"
        case entriesPerPerson = "entries_per_person"
        case rulesURL = "rules_url"
        case rulesVersion = "rules_version"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        title = try c.decode(String.self, forKey: .title)
        subjectKind = try c.decodeIfPresent(String.self, forKey: .subjectKind) ?? ""
        period = try c.decodeIfPresent(String.self, forKey: .period) ?? "month"
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "all"
        timezone = try c.decodeIfPresent(String.self, forKey: .timezone) ?? "UTC"
        votesPerDay = try c.decodeIfPresent(Int.self, forKey: .votesPerDay) ?? 1
        entriesPerPerson = try c.decodeIfPresent(Int.self, forKey: .entriesPerPerson) ?? 1
        rulesURL = ContestDecoding.url(try c.decodeIfPresent(String.self, forKey: .rulesURL))
        rulesVersion = try c.decodeIfPresent(String.self, forKey: .rulesVersion) ?? "1"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
    }
}

/// One round of a contest: a month or a week, for everyone or for one area.
public struct ContestRound: Sendable, Decodable, Equatable {
    /// Nil until the round has its first entry.
    public let id: String?
    /// `2026-12` for a month; the Monday (`2026-12-14`) for a week.
    public let periodKey: String
    public let areaKey: String?
    public let areaName: String?
    public let startsAt: Date?
    public let endsAt: Date?
    /// `open` or `final`.
    public let status: String
    public let entryCount: Int
    public let voteCount: Int

    public var isOpen: Bool { status == "open" }

    private enum CodingKeys: String, CodingKey {
        case id, status
        case periodKey = "period_key"
        case areaKey = "area_key"
        case areaName = "area_name"
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case entryCount = "entry_count"
        case voteCount = "vote_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        periodKey = try c.decodeIfPresent(String.self, forKey: .periodKey) ?? ""
        areaKey = try c.decodeIfPresent(String.self, forKey: .areaKey)
        areaName = try c.decodeIfPresent(String.self, forKey: .areaName)
        startsAt = ContestDecoding.date(try c.decodeIfPresent(String.self, forKey: .startsAt))
        endsAt = ContestDecoding.date(try c.decodeIfPresent(String.self, forKey: .endsAt))
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "open"
        entryCount = try c.decodeIfPresent(Int.self, forKey: .entryCount) ?? 0
        voteCount = try c.decodeIfPresent(Int.self, forKey: .voteCount) ?? 0
    }
}

// MARK: - Entry

/// One size of an entry's photo on the public CDN.
public struct ContestPhotoCopy: Sendable, Decodable, Equatable {
    public let url: URL
    public let width: Int
    public let height: Int
    /// `jpeg` or `webp`.
    public let format: String

    private enum CodingKeys: String, CodingKey { case url, width, height, format }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let address = ContestDecoding.url(try c.decode(String.self, forKey: .url)) else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "not an https address")
        }
        url = address
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? "jpeg"
    }
}

/// An entry's photo: Photos' own copies, ready to load as they are.
public struct ContestPhoto: Sendable, Decodable, Equatable {
    /// The widest JPEG: a share image, a full-width picture.
    public let url: URL?
    /// The narrowest JPEG: a card or a tile.
    public let thumbURL: URL?
    /// The photo at its own shape, narrowest first.
    public let gallery: [ContestPhotoCopy]
    /// Square crops, smallest first.
    public let thumbnail: [ContestPhotoCopy]

    /// The narrowest JPEG of the photo's own shape at least `points * scale` wide, else the widest.
    public func url(forWidth points: CGFloat, scale: CGFloat) -> URL? {
        let wanted = Int((points * scale).rounded(.up))
        let jpegs = gallery.filter { $0.format == "jpeg" }.sorted { $0.width < $1.width }
        return jpegs.first { $0.width >= wanted }?.url ?? jpegs.last?.url ?? url
    }

    private enum CodingKeys: String, CodingKey {
        case url, renditions
        case thumbURL = "thumb_url"
    }
    private enum CopyKeys: String, CodingKey { case gallery, thumbnail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = ContestDecoding.url(try c.decodeIfPresent(String.self, forKey: .url))
        thumbURL = ContestDecoding.url(try c.decodeIfPresent(String.self, forKey: .thumbURL))
        if c.contains(.renditions), let copies = try? c.nestedContainer(keyedBy: CopyKeys.self, forKey: .renditions) {
            gallery = (try? copies.decodeIfPresent([ContestPhotoCopy].self, forKey: .gallery)) ?? []
            thumbnail = (try? copies.decodeIfPresent([ContestPhotoCopy].self, forKey: .thumbnail)) ?? []
        } else {
            gallery = []
            thumbnail = []
        }
    }
}

/// One entry in a round.
public struct ContestEntry: Sendable, Decodable, Identifiable, Equatable {
    public let id: String
    /// The short code in the entry's link.
    public let shareCode: String
    /// The entry's public page: what a person sends to friends.
    public let shareURL: URL?
    /// The shared entity entered (the pet).
    public let entityId: String
    public let name: String
    /// A short line under the name ("Tabby, 4 years").
    public let detail: String?
    public let caption: String?
    public let areaKey: String?
    public let areaName: String?
    /// Nil until Photos has finished the photo.
    public let photo: ContestPhoto?
    /// `pending` while Photos works, then `ready`; `refused` when another photo is needed.
    public let photoState: String
    /// Why the photo was refused, in words for the entrant. Only on their own entry.
    public let photoRefusal: String?
    /// `listed`, `hidden` (by staff) or `withdrawn`.
    public let status: String
    public let votes: Int
    /// 1 for the leader. Nil while the entry is not shown to readers.
    public let rank: Int?
    /// The signed-in person made this entry.
    public let isMine: Bool
    public let enteredAt: Date?

    /// Readers can see this entry and vote for it.
    public var isPublic: Bool { status == "listed" && photoState == "ready" }
    public var isWaitingForPhoto: Bool { status == "listed" && photoState == "pending" }
    public var needsAnotherPhoto: Bool { status == "listed" && photoState == "refused" }

    private enum CodingKeys: String, CodingKey {
        case id, name, detail, caption, photo, status, votes, rank
        case shareCode = "share_code"
        case shareURL = "share_url"
        case entityId = "entity_id"
        case areaKey = "area_key"
        case areaName = "area_name"
        case photoState = "photo_state"
        case photoRefusal = "photo_refusal"
        case isMine = "is_mine"
        case enteredAt = "entered_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        shareCode = try c.decodeIfPresent(String.self, forKey: .shareCode) ?? ""
        shareURL = ContestDecoding.url(try c.decodeIfPresent(String.self, forKey: .shareURL))
        entityId = try c.decodeIfPresent(String.self, forKey: .entityId) ?? ""
        name = try c.decode(String.self, forKey: .name)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        caption = try c.decodeIfPresent(String.self, forKey: .caption)
        areaKey = try c.decodeIfPresent(String.self, forKey: .areaKey)
        areaName = try c.decodeIfPresent(String.self, forKey: .areaName)
        photo = try c.decodeIfPresent(ContestPhoto.self, forKey: .photo)
        photoState = try c.decodeIfPresent(String.self, forKey: .photoState) ?? "pending"
        photoRefusal = try c.decodeIfPresent(String.self, forKey: .photoRefusal)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "listed"
        votes = try c.decodeIfPresent(Int.self, forKey: .votes) ?? 0
        rank = try c.decodeIfPresent(Int.self, forKey: .rank)
        isMine = try c.decodeIfPresent(Bool.self, forKey: .isMine) ?? false
        enteredAt = ContestDecoding.date(try c.decodeIfPresent(String.self, forKey: .enteredAt))
    }
}

/// What the signed-in person may still do today.
public struct ContestVoter: Sendable, Decodable, Equatable {
    public let signedIn: Bool
    public let votesLeftToday: Int
    /// The entries they voted for today in this round.
    public let votedToday: [String]
    /// When their next vote is free. Nil while they still have one.
    public let nextVoteAt: Date?
    /// Days in a row they have voted in this contest.
    public let streak: Int

    public var canVote: Bool { signedIn && votesLeftToday > 0 }

    private enum CodingKeys: String, CodingKey {
        case streak
        case signedIn = "signed_in"
        case votesLeftToday = "votes_left_today"
        case votedToday = "voted_today"
        case nextVoteAt = "next_vote_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signedIn = try c.decodeIfPresent(Bool.self, forKey: .signedIn) ?? false
        votesLeftToday = try c.decodeIfPresent(Int.self, forKey: .votesLeftToday) ?? 0
        votedToday = try c.decodeIfPresent([String].self, forKey: .votedToday) ?? []
        nextVoteAt = ContestDecoding.date(try c.decodeIfPresent(String.self, forKey: .nextVoteAt))
        streak = try c.decodeIfPresent(Int.self, forKey: .streak) ?? 0
    }
}

// MARK: - Pages

/// The round now: the entries ranked, the person's own entries, and their votes.
public struct ContestRoundPage: Sendable, Decodable, Equatable {
    public let contest: Contest
    public let round: ContestRound
    /// Listed entries, most votes first.
    public let entries: [ContestEntry]
    /// The signed-in person's entries, including one still waiting for its photo.
    public let mine: [ContestEntry]
    public let voter: ContestVoter
}

/// One entry with its round: what the page behind a shared link shows.
public struct ContestEntryPage: Sendable, Decodable, Equatable {
    public let contest: Contest
    public let round: ContestRound
    public let entry: ContestEntry
    public let voter: ContestVoter
}

/// How a finished round ended.
public struct ContestResult: Sendable, Decodable, Equatable {
    public let contest: Contest
    public let round: ContestRound
    public let winner: ContestEntry?
    public let runnersUp: [ContestEntry]
    /// People who voted in the round.
    public let voters: Int

    private enum CodingKeys: String, CodingKey {
        case contest, round, winner, voters
        case runnersUp = "runners_up"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contest = try c.decode(Contest.self, forKey: .contest)
        round = try c.decode(ContestRound.self, forKey: .round)
        winner = try c.decodeIfPresent(ContestEntry.self, forKey: .winner)
        runnersUp = try c.decodeIfPresent([ContestEntry].self, forKey: .runnersUp) ?? []
        voters = try c.decodeIfPresent(Int.self, forKey: .voters) ?? 0
    }
}

/// What a person enters.
public struct ContestEntryDraft: Sendable, Equatable {
    /// The shared entity (the pet). The person must be its owner, admin or member.
    public var entityId: String
    public var name: String
    public var detail: String?
    public var caption: String?
    /// The id `ContestsService.uploadEntryPhoto` returned.
    public var photoFileId: String
    /// The person's area. Needed for a contest by area; kept with the entry otherwise.
    public var areaKey: String?
    public var areaName: String?

    public init(
        entityId: String,
        name: String,
        detail: String? = nil,
        caption: String? = nil,
        photoFileId: String,
        areaKey: String? = nil,
        areaName: String? = nil
    ) {
        self.entityId = entityId
        self.name = name
        self.detail = detail
        self.caption = caption
        self.photoFileId = photoFileId
        self.areaKey = areaKey
        self.areaName = areaName
    }
}

// MARK: - Errors

/// Why a contest call was refused, read from its `ApiError`:
///
/// ```swift
/// case .failure(let error):
///     switch ContestError(error) {
///     case .dailyVoteUsed(let message): show(message)       // "You have voted today. Come back tomorrow."
///     case .notSignedIn: askToSignIn()
///     default: show(error.userFacingMessage)
///     }
/// ```
///
/// Each `message` is a sentence a person can be shown.
public enum ContestError: Error, Sendable, Equatable {
    /// Entering and voting need an account.
    case notSignedIn
    /// Today's votes are spent.
    case dailyVoteUsed(message: String)
    /// This one is already in the round.
    case alreadyEntered(message: String)
    /// The person has as many entries as the contest allows.
    case entryLimit(message: String)
    /// The rules were not accepted.
    case rulesNotAccepted(message: String)
    /// The contest's rules changed after the person read them: show the new ones and ask again.
    case rulesChanged(message: String)
    /// The person does not look after what they tried to enter.
    case notYours(message: String)
    /// The photo cannot be used; choose another.
    case photoRefused(message: String)
    /// The round has ended, the contest is paused, or the entry is not taking votes.
    case closed(message: String)
    /// A contest by area was asked for without an area.
    case areaRequired(message: String)
    /// A value was refused. `field` is the server's name for it (`name`, `caption`).
    case invalid(field: String?, message: String)
    /// The contest or the entry does not exist.
    case notFound
    case other(ApiError)

    public init(_ error: ApiError) {
        let message = error.message
        switch error.rawCode ?? "" {
        case "DAILY_VOTE_USED": self = .dailyVoteUsed(message: message)
        case "ALREADY_ENTERED": self = .alreadyEntered(message: message)
        case "ENTRY_LIMIT": self = .entryLimit(message: message)
        case "RULES_NOT_ACCEPTED": self = .rulesNotAccepted(message: message)
        case "RULES_CHANGED": self = .rulesChanged(message: message)
        case "NOT_YOURS_TO_ENTER": self = .notYours(message: message)
        case "PHOTO_REFUSED": self = .photoRefused(message: message)
        case "ROUND_CLOSED", "CONTEST_PAUSED", "ENTRY_NOT_OPEN": self = .closed(message: message)
        case "AREA_REQUIRED": self = .areaRequired(message: message)
        case ContestsService.notSignedInCode: self = .notSignedIn
        default:
            switch error.statusCode {
            case 401: self = .notSignedIn
            case 404: self = .notFound
            case 400, 422: self = .invalid(field: error.field, message: message)
            default: self = .other(error)
            }
        }
    }
}

// MARK: - Decoding helpers

enum ContestDecoding {
    static func date(_ text: String?) -> Date? {
        text.flatMap(DateFormatting.parseISO8601)
    }

    /// Only https addresses are kept: these are opened and loaded as they are.
    static func url(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil else {
            return nil
        }
        return url
    }
}
