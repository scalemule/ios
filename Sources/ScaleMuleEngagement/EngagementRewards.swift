import Foundation
import ScaleMuleCore

// Perks: something of value that a stamp opens, given by a partner. Off until the app switches
// it on (`EngagementSwitches.rewards`).

public struct EngagementReward: Sendable, Decodable, Equatable, Identifiable {
    public enum State: String, Sendable, Decodable, Equatable {
        /// The stamp is not earned yet.
        case locked
        /// The person can ask for it.
        case open
        /// They asked: `reward(key:)` gives the code.
        case yours
        case used
        case expired
        /// Taken back.
        case gone

        /// A state this build does not know offers nothing to tap.
        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .gone
        }
    }

    public let key: String
    public let title: String
    public let body: String
    /// What applies, in the partner's words. Empty when nothing does.
    public let terms: String
    /// The stamp that opens it.
    public let stampKey: String
    public let stampTitle: String
    public let state: State
    /// Only from `reward(key:)` and `claimReward(key:)`, and only while it can be used.
    public let code: String?
    public let expiresAt: Date?

    public var id: String { key }

    private enum CodingKeys: String, CodingKey {
        case key, title, body, terms, state, code
        case stampKey = "stamp_key"
        case stampTitle = "stamp_title"
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = try c.decode(String.self, forKey: .title)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        terms = try c.decodeIfPresent(String.self, forKey: .terms) ?? ""
        stampKey = try c.decodeIfPresent(String.self, forKey: .stampKey) ?? ""
        stampTitle = try c.decodeIfPresent(String.self, forKey: .stampTitle) ?? ""
        state = try c.decode(State.self, forKey: .state)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt).flatMap(DateFormatting.parseISO8601)
    }
}

extension EngagementService {
    /// The perks there are, and where the person stands with each. Without codes.
    public func rewards() async -> ApiResponse<[EngagementReward]> {
        struct List: Sendable, Decodable { let rewards: [EngagementReward] }
        let answer: ApiResponse<List> = await send(.get, "me/rewards")
        return answer.map(\.rewards)
    }

    /// One the person asked for, with its code as it stands now.
    public func reward(key: String) async -> ApiResponse<EngagementReward> { await send(.get, "me/rewards/\(Self.segment(key))") }

    /// Ask for it. The same code however often it is asked.
    public func claimReward(key: String) async -> ApiResponse<EngagementReward> { await send(.post, "me/rewards/\(Self.segment(key))") }
}
