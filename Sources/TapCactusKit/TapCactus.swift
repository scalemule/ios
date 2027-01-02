import Foundation
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// TapCactus ads in an app.
///
/// ```swift
/// let ads = TapCactus(app: "0198…")          // the app's id, from TapCactus, Publishers
///
/// // In a screen
/// TapCactusAdSlot("feed_card", screen: "feed", from: ads)
/// ```
///
/// The kit sends TapCactus the app's id, the names of the ad spaces and of the
/// screen, and whether an ad was shown, seen or tapped. It reads no device or
/// advertising id and never needs the tracking prompt. An ad may be limited to
/// so many times a day for one person: the phone keeps that count for the day,
/// and the space stays empty once it is reached. Without a connection, or without an ad, a space takes no height.
public final class TapCactus: @unchecked Sendable {
    public static let site = URL(string: "https://ads.tapcactus.com")!

    /// The configured origin, also used to scope ad links and local frequency limits.
    public var networkOrigin: URL { base }

    enum Event: String, Sendable {
        case shown, viewed
        case playableStart = "playable_start", playableComplete = "playable_complete"
        case videoStart = "video_start", video25 = "video_25", video50 = "video_50"
        case video75 = "video_75", videoComplete = "video_complete", videoError = "video_error"
    }
    /// Unpaid, publisher-approved flights only. Never infer eligibility from a headline,
    /// a returned click URL or the absence of a price in a response.
    struct ContextualHouse: Sendable {
        struct Route: Codable, Equatable, Sendable {
            let flight: UUID
            let advertiser: String
            let storeID: UInt64
            var destination: URL { URL(string: "https://apps.apple.com/app/id\(storeID)")! }
            func cap(in space: String, daily: Int = 1) -> TapCactusAd.Limit {
                // A Today card must not consume the optional video or break allowance.
                .init(ad: (space == "feed_card" ? "feed:" : "") + String(storeID), aDay: space == "feed_card" ? daily : 1)
            }
        }

        let space: String
        let routes: [Route]
        var flight: UUID { routes[0].flight }

        init(space: String, flight: UUID, advertiser: String, storeID: UInt64) {
            self.space = space
            routes = [Route(flight: flight, advertiser: advertiser, storeID: storeID)]
        }

        init?(space: String, routes: [Route]) {
            guard (1...24).contains(routes.count),
                  Set(routes.map(\.flight)).count == routes.count,
                  routes.allSatisfy({ $0.storeID > 0 && !$0.advertiser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            else { return nil }
            self.space = space
            self.routes = routes
        }

        func route(for ad: TapCactusAd) -> Route? {
            guard ad.space == space else { return nil }
            return routes.first { route in
                route.storeID > 0 && route.advertiser == ad.advertiser &&
                (ad.store == nil || ad.store?.item.description == String(route.storeID)) &&
                (ad.isTest || (ad.limit?.ad == route.flight.uuidString.lowercased() &&
                               (1...(space == "feed_card" ? Int(UInt8.max) : 1)).contains(ad.limit?.aDay ?? 0)))
            }
        }

        func accepts(_ ad: TapCactusAd) -> Bool { route(for: ad) != nil }

    }

    let contextual: ContextualHouse?
    let accounting: Bool
    private let playback: Bool
    let observer: TapCactusObserver?
    private let revenue: TapCactusRevenueObserver?
    @MainActor private var reportedShowings: Set<UUID> = []
    private let topics: Set<TapCactusTopic>

    public convenience init(app: String, testing: String? = nil, topics: Set<TapCactusTopic> = [],
                            observer: TapCactusObserver? = nil, onRevenue: TapCactusRevenueObserver? = nil, allowed: @escaping @MainActor @Sendable () -> Bool) {
        self.init(app: app, testing: testing, base: Self.site, topics: topics, observer: observer, onRevenue: onRevenue, permitted: allowed)
    }

    var publisherScope: String? { app.map { base.absoluteString + "/" + $0.uuidString } }
    var isTesting: Bool { testing != nil }
    typealias Permission = @MainActor @Sendable () -> Bool
    let permitted: Permission
    private let app: UUID?
    private let base: URL
    private let session: URLSession
    private let testing: String?
    private let seen: SeenToday
    /// How long to wait before each try of a report, in seconds.
    private let retries: [Double]

    /// - Parameters:
    ///   - app: The app's id, as TapCactus shows it under Publishers.
    ///   - testing: The code of a test phone, from Publishers, Placements. With it the app gets
    ///     test ads only, which nobody pays for and nobody counts. Leave it out of a release.
    public convenience init(app: String, testing: String? = nil) {
        self.init(app: app, testing: testing, base: Self.site)
    }

    /// Use the configured HTTPS origin of an independent publisher gateway
    /// implementing the app ad contract. Never derive it from an ad or a deep link.
    /// Invalid configuration fails closed and never selects the default network.
    public convenience init?(app: String, networkOrigin: URL, testing: String? = nil) {
        guard let id = UUID(uuidString: app),
              let parts = URLComponents(url: networkOrigin, resolvingAgainstBaseURL: false),
              parts.scheme == "https", let host = parts.host, host.contains("."),
              parts.percentEncodedHost == host, host.utf8.count <= 253,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ part in
                  !part.isEmpty && part.utf8.count <= 63 && part.first != "-" && part.last != "-" &&
                  part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }), parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.percentEncodedPath),
              let origin = URL(string: "https://" + host)
        else { return nil }
        self.init(app: id.uuidString, testing: testing, base: origin)
    }

    convenience init(app: String, testing: String?, base: URL, contextual: ContextualHouse? = nil, accounting: Bool = false, playback: Bool = false, topics: Set<TapCactusTopic> = [], observer: TapCactusObserver? = nil, onRevenue: TapCactusRevenueObserver? = nil, permitted: @escaping Permission = { true }) {
        // Nothing of one ad reaches the next: no cookies, no stored answers.
        let plain = URLSessionConfiguration.ephemeral
        plain.httpCookieAcceptPolicy = .never
        plain.httpShouldSetCookies = false
        plain.timeoutIntervalForRequest = 10
        // The same words from every phone, in place of the app's name, its version and the system's.
        plain.httpAdditionalHeaders = ["User-Agent": base == Self.site ? "TapCactusKit (iPhone)" : "ScaleMuleAds (iPhone)"]
        self.init(app: app, testing: testing, base: base, session: URLSession(configuration: plain), contextual: contextual, accounting: accounting, playback: playback, topics: topics, observer: observer, onRevenue: onRevenue, permitted: permitted)
    }

    init(app: String, testing: String?, base: URL, session: URLSession, retries: [Double] = [0, 3, 15], seen: SeenToday? = nil, contextual: ContextualHouse? = nil, accounting: Bool = false, playback: Bool = false, topics: Set<TapCactusTopic> = [], observer: TapCactusObserver? = nil, onRevenue: TapCactusRevenueObserver? = nil, permitted: @escaping Permission = { true }) {
        self.contextual = contextual
        self.playback = playback
        self.accounting = accounting && contextual == nil
        self.observer = contextual == nil ? observer : nil
        self.revenue = contextual == nil && !accounting ? onRevenue : nil
        self.topics = contextual == nil && !accounting ? topics : []
        self.permitted = permitted
        self.retries = retries
        self.app = UUID(uuidString: app)
        // Keep local-only frequency limits out of future measured requests, even after opt-in.
        let file = SeenToday.file(of: self.app, network: base)
        self.seen = seen ?? SeenToday(file: contextual != nil ? file?.appendingPathExtension("local") : accounting ? file?.appendingPathExtension("counts") : file)
        self.testing = testing
        self.base = base
        self.session = session
        if self.app == nil { print("TapCactus: this is not an app id. Copy it from TapCactus, Publishers.") }
    }

    /// The ads for these spaces of one screen, by the name of the space. A
    /// space with no ad is not in the answer. It never fails: with no answer
    /// there are no ads.
    ///
    /// Ask once for all the spaces of a screen, so that one advertiser is not
    /// shown twice on it.
    public func ads(for spaces: [String], screen: String) async -> [String: TapCactusAd] {
        await request(spaces, screen: screen, renewing: nil)
    }

    // A visible inline card must revalidate against current inventory even
    // at its limit. Only the identical presentation can continue at the cap.
    func request(_ spaces: [String], screen: String, renewing: TapCactusAd?) async -> [String: TapCactusAd] {
        guard let app, !spaces.isEmpty, topics.count <= 4 else {
            await observer?(.invalidConfiguration)
            return [:]
        }
        guard !Task.isCancelled, await permitted() else { await observer?(.disabled); return [:] }
        let system = await Self.system()
        let requested = Array(Set(spaces)).sorted()
        if let contextual {
            guard requested == [contextual.space], testing != nil || contextual.space == "feed_card" ||
                contextual.routes.contains(where: { !seen.enough().contains($0.cap(in: contextual.space).ad) }) else { return [:] }
        }
        var body: [String: Any] = ["app": app.uuidString.lowercased(), "spaces": requested, "screen": screen, "system": system]
        if accounting {
            guard requested.count == 1, ["feed_card", "app_open", "interstitial", "rewarded", "playable"].contains(requested[0]),
                  ["today", "result"].contains(screen) else { return [:] }
            body["app_accounting"] = true
        }
        // Older publishers reject limits above ten. Advertise the supported
        // wire format, never an identifier or a caller-selected limit.
        if requested == ["feed_card"], testing == nil, contextual != nil || accounting {
            body["house_feed_v2"] = true
        }
        if !topics.isEmpty { body["topics"] = topics.map(\.rawValue).sorted() }
        if let testing { body["test"] = testing }
        let enough = contextual == nil && !accounting ? seen.enough() : []
        if !enough.isEmpty { body["seen_enough"] = enough }
        guard !Task.isCancelled, await permitted() else { return [:] }
        let response = await send("api/v1/app/ads", body)
        guard !Task.isCancelled, await permitted() else { return [:] }
        guard let data = response.data else { await observer?(.httpFailure(status: response.status)); return [:] }
        guard let answer = try? JSONDecoder().decode(AdsAnswer.self, from: data) else {
            await observer?(.malformedResponse)
            return [:]
        }
        // A misconfigured test property must never fall through to billable inventory.
        guard (testing != nil) == (answer.test == true) else { await observer?(.testMismatch); return [:] }
        let context = TapCactusAd.RequestContext(screen: screen, spaces: requested, system: system,
                                                  excludedAds: enough.count)
        let result = answer.ads(from: base, context: context).filter {
            guard spaces.contains($0.key), contextual?.accepts($0.value) ?? true else { return false }
            if $0.value.isTest { return true }
            guard (answer.ads[$0.key]?.app_accounting == true) == accounting else { return false }
            if accounting {
                let ad = $0.value
                guard let cap = ad.limit, ad.store == nil, !seen.reached(cap) || renewing?.continues(ad) == true else { return false }
                let path = "api/v1/app/go/" + ad.id.uuidString.lowercased()
                return ad.link.absoluteString == base.appendingPathComponent(path).absoluteString + "?app=" + app.uuidString.lowercased()
            }
            return true
        }
        await observer?(result.isEmpty ? .noFill : .available(test: testing != nil, count: result.count))
        return result
    }

    /// Whether this person has seen the ad as often as they may today. Asked
    /// again just before an ad is drawn: another screen may have shown it since it was got.
    func isEnough(of ad: TapCactusAd) -> Bool {
        guard let limit = ad.limit, !ad.isTest else { return false }
        if let contextual {
            guard let route = contextual.route(for: ad) else { return true }
            return seen.reached(route.cap(in: contextual.space, daily: limit.aDay))
        }
        return seen.reached(limit)
    }

    /// Says that an ad was shown, or seen. `showing` is made for one showing of one ad and says nothing about the person.
    func report(_ event: Event, of ad: TapCactusAd, showing: UUID) async {
        guard let app, testing == nil, !ad.isTest, await permitted() else { return }
        if let contextual {
            if event == .shown, let route = contextual.route(for: ad) {
                seen.shown(route.cap(in: contextual.space, daily: ad.limit?.aDay ?? 1))
            }
            return
        }
        let playable = event == .playableStart || event == .playableComplete
        guard !playable || ad.space == "playable" else { return }
        let video = !playable && event != .shown && event != .viewed
        // Basic accounting excludes detailed playback diagnostics.
        if accounting && !playback && video && event != .videoStart && event != .videoComplete { return }
        guard !video || ad.video != nil else { return }
        var finalStatus: Int?
        if event == .shown, let limit = ad.limit { seen.shown(limit) }
        // Said again when it did not arrive: a view and a tap count only for an ad that was shown.
        for wait in retries {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled, await permitted() else { return }
            var fields: [String: Any] = [
                "app": app.uuidString.lowercased(), "ad": ad.id.uuidString.lowercased(), "space": ad.space,
                "event": event.rawValue, "showing": showing.uuidString.lowercased(),
            ]
            if event == .viewed, revenue != nil { fields["estimate"] = true }
            let (status, data) = await send("api/v1/app/seen", fields)
            finalStatus = status
            guard await permitted() else { return }
            if let status, (200..<300).contains(status) {
                await observer?(.accepted(event: event.rawValue))
                if event == .viewed, status == 200, revenue != nil, let data,
                   let value = TapCactusViewRevenue(data: data, delivery: ad.id, showing: showing, space: ad.space) {
                    await notify(value)
                }
                return
            }
            if let status, status != 429, status < 500 { break }
        }
        if !Task.isCancelled, await permitted() {
            await observer?(.rejected(event: event.rawValue, status: finalStatus))
        }
    }

    @MainActor private func notify(_ value: TapCactusViewRevenue) {
        // Bounded to an app session. Fail closed instead of evicting a showing
        // and treating delayed redelivery as new revenue.
        guard !Task.isCancelled, permitted(), reportedShowings.count < 8192,
              reportedShowings.insert(value.showingID).inserted else { return }
        revenue?(value)
    }

    /// Tells TapCactus that a person found something wrong with an ad.
    public func complain(about ad: TapCactusAd, because reason: Complaint) async -> Bool {
        guard let app else { return false }
        if ad.isTest || testing != nil { return true }
        guard await permitted() else { return false }
        return await send("api/v1/app/complaint", ["app": app.uuidString.lowercased(), "ad": ad.id.uuidString.lowercased(), "reason": reason.rawValue]).data != nil
    }

    public enum Complaint: String, Sendable, CaseIterable {
        case inappropriate, misleading, broken, irrelevant
        case tooOften = "too_frequent"
    }

    /// Where a tap leads. It names the showing, so that only a tap on an ad that was really shown counts.
    func address(of ad: TapCactusAd, showing: UUID) -> URL {
        if let contextual {
            // Never use a network redirect on a local-only placement.
            return contextual.route(for: ad)?.destination ?? URL(string: "about:blank")!
        }
        guard var parts = URLComponents(url: ad.link, resolvingAgainstBaseURL: false) else { return ad.link }
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "v" } + [URLQueryItem(name: "v", value: showing.uuidString.lowercased())]
        return parts.url ?? ad.link
    }

    /// Counts a tap whose link is not opened, because the App Store's sheet was. It asks for the link as the phone's
    /// browser would when an app opens it, up to the advertiser's page, which is not asked for.
    func tapped(_ address: URL) async {
        guard contextual == nil, testing == nil else { return }
        for wait in retries {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled, await permitted() else { return }
            var request = URLRequest(url: address)
            for (name, value) in ["Mode": "navigate", "Dest": "document", "Site": "none", "User": "?1"] { request.setValue(value, forHTTPHeaderField: "Sec-Fetch-" + name) }
            guard let (_, response) = try? await session.data(for: request, delegate: OneStep(site: base)), let status = (response as? HTTPURLResponse)?.statusCode else { continue }
            if status != 429, status < 500 { return }
        }
    }

    /// Follows the link from TapCactus to the counter, and stops where that leads. A link that is not counted leads to the App Store at once.
    private final class OneStep: NSObject, URLSessionTaskDelegate {
        let site: URL
        init(site: URL) { self.site = site }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            response.url?.host == site.host && request.url?.host?.hasSuffix("apple.com") == false ? request : nil
        }
    }

    /// The bytes of a picture, over the same session as the rest: nothing is written to the phone.
    func picture(_ url: URL) async -> Data? {
        guard !Task.isCancelled, await permitted(),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 10_000_000,
              !Task.isCancelled, await permitted() else { return nil }
        return data
    }

    /// The status, when there was an answer, and its body when it was a good one.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private func send(_ path: String, _ body: [String: Any]) async -> (status: Int?, data: Data?) {
        guard let sent = try? JSONSerialization.data(withJSONObject: body) else { return (400, nil) }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = sent
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (data, response) = try? await session.data(for: request, delegate: NoRedirect()), let http = response as? HTTPURLResponse else { return (nil, nil) }
        return (http.statusCode, (200..<300).contains(http.statusCode) ? data : nil)
    }

    /// The kind of phone, as an ad can be meant for one: nothing finer is sent.
    @MainActor static func system() -> String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #else
        "other"
        #endif
    }
}
