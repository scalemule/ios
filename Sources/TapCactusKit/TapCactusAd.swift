import Foundation

/// One ad, reviewed by TapCactus, for one ad space of an app. It holds words,
/// pictures and a link: nothing in it runs.
public struct TapCactusAd: Sendable, Identifiable, Equatable {
    public struct Picture: Sendable, Equatable {
        public let url: URL
        public let width: Int
        public let height: Int
        public let description: String
    }

    /// A short video, as an HLS playlist. `TapCactusAdCard` plays it without sound.
    public struct Video: Sendable, Equatable {
        public let url: URL
        public let seconds: Double
        public let width: Int
        public let height: Int
    }

    /// How many times a day one person may be shown an ad, by the ad's own name.
    struct Limit: Sendable, Equatable {
        let ad: String
        let aDay: Int
    }

    /// What Apple asks for with an ad for another app, signed by TapCactus. It says which ad it was, and nothing of the person.
    struct Store: Sendable, Equatable {
        let version: String
        let network: String
        let source: Int
        let item: Int64
        let from: Int64
        let nonce: UUID
        let at: Int64
        let signature: String
    }

    /// Snapshot of the non-personal request fields. Never retain test codes or excluded ad IDs here.
    struct RequestContext: Sendable, Equatable {
        let screen: String
        let spaces: [String]
        let system: String
        let excludedAds: Int
    }
    let context: RequestContext

    // Delivery IDs and redirect URLs rotate on refresh. The slot additionally
    // checks the flag, decision, permission and delivery mode before reuse.
    func continues(_ next: Self) -> Bool {
        space == "feed_card" && next.space == space && context.screen == next.context.screen &&
        isTest == next.isTest && limit?.ad == next.limit?.ad &&
        store?.item == next.store?.item && store?.source == next.store?.source &&
        advertiser == next.advertiser && headline == next.headline && text == next.text &&
        button == next.button && label == next.label && about == next.about &&
        picture == next.picture && logo == next.logo && video == next.video
    }

    /// Names this ad on this screen, once.
    public let id: UUID
    /// The ad space it was chosen for, as you named it in TapCactus.
    public let space: String
    /// "Advertisement" or "Sponsored". Always shown.
    public let label: String
    public let advertiser: String
    public let headline: String
    public let text: String
    public let button: String
    /// What the advertiser says of itself, such as that it owns the app. May be empty.
    public let about: String
    public let picture: Picture?
    public let logo: Picture?
    /// Its video, when it has one, and never without a picture, which stands in for it: before it starts, and when moving pictures are off.
    public let video: Video?
    /// Where a tap leads, through TapCactus, so that it is counted once.
    let link: URL
    let limit: Limit?
    /// For an ad of another iPhone app: a tap then opens the App Store's sheet inside this one.
    let store: Store?
    /// A test ad: shown on a test phone, never counted.
    public let isTest: Bool
}

/// The answer of TapCactus. Anything that is not as it should be is left out:
/// an app never shows half an ad.
struct AdsAnswer: Decodable {
    struct Item: Decodable {
        struct Picture: Decodable {
            let url: String
            let width: Int
            let height: Int
            let description: String?
        }

        struct Video: Decodable {
            let url: String
            let seconds: Double
            let width: Int
            let height: Int
        }

        struct Limit: Decodable {
            let ad: UUID
            let a_day: Int
        }

        struct Store: Decodable {
            let version: String
            let network: String
            let source: Int
            let item: Int64
            let from: Int64
            let nonce: UUID
            let at: Int64
            let signature: String
        }

        let id: UUID
        let label: String
        let advertiser: String
        let headline: String
        let text: String?
        let button: String?
        let about: String?
        let picture: Picture?
        let logo: Picture?
        let video: Video?
        let app_accounting: Bool?
        let link: String
        let limit: Limit?
        let store: Store?
    }

    let ads: [String: Item]
    let test: Bool?

    func ads(from site: URL, context: TapCactusAd.RequestContext) -> [String: TapCactusAd] {
        var out: [String: TapCactusAd] = [:]
        for (space, item) in ads {
            guard !item.label.isEmpty, !item.advertiser.isEmpty, !item.headline.isEmpty,
                  let link = Self.secure(item.link), link.host == site.host, link.port == site.port else { continue }
            out[space] = TapCactusAd(
                context: context, id: item.id, space: space, label: item.label, advertiser: item.advertiser, headline: item.headline,
                text: item.text ?? "", button: item.button ?? "", about: item.about ?? "", picture: Self.picture(item.picture), logo: Self.picture(item.logo),
                video: Self.picture(item.picture) == nil ? nil : Self.video(item.video),
                link: link, limit: item.limit.flatMap { $0.a_day > 0 ? .init(ad: $0.ad.uuidString.lowercased(), aDay: $0.a_day) : nil },
                store: item.store.map { .init(version: $0.version, network: $0.network, source: $0.source, item: $0.item, from: $0.from, nonce: $0.nonce, at: $0.at, signature: $0.signature) },
                isTest: test ?? false
            )
        }
        return out
    }

    private static func picture(_ sent: Item.Picture?) -> TapCactusAd.Picture? {
        guard let sent, let url = secure(sent.url), (1...10_000).contains(sent.width), (1...10_000).contains(sent.height) else { return nil }
        return .init(url: url, width: sent.width, height: sent.height, description: sent.description ?? "")
    }

    private static func video(_ sent: Item.Video?) -> TapCactusAd.Video? {
        guard let sent, let url = secure(sent.url), (1...10_000).contains(sent.width), (1...10_000).contains(sent.height), sent.seconds > 0, sent.seconds <= 60 else { return nil }
        return .init(url: url, seconds: sent.seconds, width: sent.width, height: sent.height)
    }

    private static func secure(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.host != nil, url.user == nil else { return nil }
        return url
    }
}
