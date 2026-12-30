import Foundation
import ScaleMuleCore

/// Resolve a pick against the current published listing before showing a store action.
public struct DailyAppPick: Decodable, Equatable, Sendable {
    public let day: String
    public let picksEnabled: Bool
    public let listingID: UUID?
    public let canSave: Bool

    private enum CodingKeys: String, CodingKey {
        case day
        case picksEnabled = "picks_enabled"
        case listingID = "listing_id"
        case canSave = "can_save"
    }
}

extension EngagementService {
    /// Public. Deliberately excludes the member credential.
    public func dailyPick(locale: String = "und") async -> ApiResponse<DailyAppPick> {
        await client.request(RequestOptions(
            method: .get, path: "/v1/engagement/picks/daily",
            query: ["locale": locale], credential: .none
        ))
    }
}

/// Read-only projection from your app's own server. Daily win proofs, debits and
/// award operations stay on the server. Never use this view to authorize a benefit.
public struct DailyRewardProgress: Decodable, Sendable, Equatable {
    public let level: Int
    public let days: Int
    public let next: Int?
    public let remaining: Int

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        level = try values.decode(Int.self, forKey: .level)
        days = try values.decode(Int.self, forKey: .days)
        next = try values.decode(Int?.self, forKey: .next)
        remaining = try values.decode(Int.self, forKey: .remaining)
        guard days >= 0, level > 0, next.map({ $0 > days && $0 - days == remaining }) ?? (remaining == 0) else {
            throw DecodingError.dataCorruptedError(forKey: .remaining, in: values, debugDescription: "Invalid reward milestone")
        }
    }

    private enum CodingKeys: String, CodingKey { case level, days, next, remaining }
}

/// For public, shared campaigns only. A tap does not establish an install or earn a reward.
public struct StoreCampaign: Sendable {
    public let provider: UInt64
    public let campaign: String

    public init?(provider: UInt64, campaign: String) {
        guard provider > 0, (1...40).contains(campaign.utf8.count), campaign.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        self.provider = provider
        self.campaign = campaign
    }

    public func link(appleID: UInt64, consent: Bool = false) -> URL? {
        guard appleID > 0 else { return nil }
        let base = "https://apps.apple.com/app/"
        if !consent { return URL(string: base + "id\(appleID)") }
        return URL(string: base + "apple-store/id\(appleID)?pt=\(provider)&ct=\(campaign)&mt=8")
    }
}
