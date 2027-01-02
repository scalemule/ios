#if os(iOS)
import Foundation
import UIKit
import ImageIO
import CryptoKit

/// A publisher declares one inline space. The only allowed responses are a reviewed
/// first-party App Store card, a registered network space, or no fill. No HTML or code.
public struct TapCactusSlot: Sendable {
    /// One optional inline surface. A video or puzzle is an invitation,
    /// never permission to present full-screen content automatically.
    public enum InlineMode: String, Decodable, Sendable {
        case automatic, rewarded, playable, off
    }

    private let delivery = DeliveryState()

    /// Read after refreshPolicy(). Before the first check there is no slot.
    @MainActor public var inlineMode: InlineMode { delivery.mode }

    // The placement list and the measurement rule have different lifetimes.
    // Removing an opportunity must also retire already prepared local ads.
    @MainActor final class DeliveryState {
        nonisolated init() {}
        private var active: Decision?
        private var observed = false
        private(set) var generation = UUID()
        private var started: UInt64 = 0
        private var committed: UInt64 = 0
        private var reusableUntil = ContinuousClock.now
        var mode: InlineMode { active?.modeForInline ?? .off }

        func begin() -> UInt64 {
            started += 1
            return started
        }

        func commit(_ decision: Decision?, for id: UInt64) -> Bool? {
            // A cancelled refresh never commits. It must not suppress an
            // earlier in-flight response that could contain a revocation.
            guard id > committed, id <= started else { return nil }
            committed = id
            let changed = active != decision || !observed
            if changed { retire() }
            observed = true
            active = decision
            reusableUntil = ContinuousClock.now.advanced(by: .seconds(1))
            return changed
        }

        func retire() { generation = UUID() }

        func recent(at now: ContinuousClock.Instant = .now) -> Decision? {
            now < reusableUntil ? active : nil
        }

        func ticket(for decision: Decision) -> TapCactus.Permission {
            let issued = generation
            return { [self] in generation == issued && (!observed || active == decision) }
        }
    }

    let key: String
    let flag: String
    let space: String
    let artworkHosts: Set<String>
    let topics: Set<TapCactusTopic>
    let observer: TapCactusObserver?
    private let onRevenue: TapCactusRevenueObserver?
    private let session: TapCactusSession?
    private let policy: TapCactusPolicy?

    public init(publishableKey: String, flag: String, placement: String, artworkHosts: Set<String>,
                topics: Set<TapCactusTopic> = [], observer: TapCactusObserver? = nil, onRevenue: TapCactusRevenueObserver? = nil,
                session: TapCactusSession? = nil, policy: TapCactusPolicy? = nil) {
        self.policy = policy
        self.session = session
        self.topics = topics
        self.observer = observer
        self.onRevenue = onRevenue
        key = publishableKey
        self.flag = flag
        space = placement
        self.artworkHosts = artworkHosts
    }

    struct Response: Decodable {
        let success: Bool
        let data: Evaluation
        struct Evaluation: Decodable {
            let flag_key, reason, environment: String
            let value: Decision
        }
    }

    struct Decision: Decodable, Equatable {
        let version: Int
        let mode: String
        let bundle, placement, property, space: String?
        let house: TapCactusHouseAd?
        let measure: Bool?
        let refreshSeconds: Int?
        var opportunities: [String]? = nil
        var accounting: [String]? = nil
        var reporting: ReportingRule? = nil
        var firstDownloadAfter: Int? = nil
        var contextual: [String: UUID]? = nil
        var housePool: [String: [TapCactus.ContextualHouse.Route]]? = nil
        var rewardKey: String? = nil
        var inlineMode: InlineMode? = nil

        var modeForInline: InlineMode {
            let requested = inlineMode ?? .automatic
            switch requested {
            case .rewarded, .playable:
                return mode == "network" && opportunities?.contains(requested.rawValue) == true ? requested : .off
            case .automatic, .off: return requested
            }
        }

        func localInventory(for slot: String) -> TapCactus.ContextualHouse? {
            if let housePool {
                guard let routes = housePool[slot] else { return nil }
                return .init(space: slot, routes: routes)
            }
            guard let house, let flight = contextual?[slot] else { return nil }
            return .init(space: slot, flight: flight, advertiser: house.title, storeID: house.storeID)
        }
    }

    func decision(_ data: Data, bundle: String) -> Decision? {
        guard let r = try? JSONDecoder().decode(Response.self, from: data), r.success,
              r.data.flag_key == flag, r.data.environment == "production",
              ["default", "rule_match", "variant"].contains(r.data.reason) else { return nil }
        let d = r.data.value
        guard d.bundle == bundle, d.placement == space else { return nil }
        switch d.mode {
        case "house":
            guard d.version == 1, d.property == nil, d.space == nil, let ad = d.house,
                  ad.approved(hosts: artworkHosts) else { return nil }
        case "network":
            // Version 2 is deliberately unreadable by older builds without the permission gate.
            guard d.version == 2, d.measure == true, d.space == "feed_card", let id = d.property,
                  d.house?.approved(hosts: artworkHosts) ?? true,
                  UUID(uuidString: id) != nil else { return nil }
        default: return nil
        }
        return d
    }

    /// Publisher rollout boundary only. It cannot grant consent, override a stored
    /// preference or turn a general ad request into a measured request.
    public func accountingStart() async -> Date? {
        guard let d = await current(), d.mode == "network", let spaces = d.accounting, !spaces.isEmpty,
              let start = d.firstDownloadAfter, start > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start))
    }

    /// Refresh independently of ad requests, including while a break is prepared.
    /// The caller discards prepared items whenever this returns true.
    @MainActor public func refreshPolicy() async -> Bool {
        let token = delivery.begin()
        let d = await current()
        guard !Task.isCancelled, let changed = delivery.commit(d, for: token) else { return false }
        let revised = policy?.update(d?.mode == "network" ? d?.reporting : nil) ?? false
        if revised && !changed { delivery.retire() }
        return changed || revised
    }

    // Share the just-validated response with the immediate batch of
    // requests. Independent loads still check the server on demand.
    @MainActor private func forPresentation() async -> Decision? {
        let issued = delivery.generation
        if let recent = delivery.recent() { return recent }
        let result = await current()
        guard delivery.generation == issued else { return nil }
        return result
    }

    private func current() async -> Decision? {
        guard !key.isEmpty, !space.isEmpty, !flag.isEmpty, let bundle = Bundle.main.bundleIdentifier,
              let url = URL(string: "https://api.scalemule.com/v1/flags/evaluate") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["flag_key": flag, "environment": "production"])
        guard let bytes = await SlotTransport.read(request, max: 16384, types: ["application/json"]) else { return nil }
        return decision(bytes, bundle: bundle)
    }

    // House counters go to the publisher's ScaleMule Analytics project. Never attach
    // product analytics identity, player state, a session, account credentials or a click token.
    private func count(_ event: String, ad: TapCactusHouseAd) async {
        guard ["shown", "viewed", "tap", "hidden"].contains(event),
              let url = URL(string: "https://api.scalemule.com/v1/analytics/metrics") else { return }
        #if DEBUG || targetEnvironment(simulator)
        let prefix = "tapcactus_preview_"
        #else
        let prefix = "tapcactus_house_"
        #endif
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let fields = ["placement": space, "campaign": ad.id, "creative": ad.creative]
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "metric_name": prefix + event, "value": 1, "dimensions": fields
        ]) else { return }
        request.httpBody = body
        // Unbilled, best effort. Retrying an ambiguous acknowledgement could double count.
        if await SlotTransport.read(request, max: 4096, types: ["application/json"]) == nil {
            #if DEBUG
            print("TapCactus could not deliver a preview count.")
            #endif
        }
    }

    private func thumbnail(_ url: URL) async -> UIImage? {
        guard let data = await SlotTransport.read(URLRequest(url: url), max: 1_048_576,
                                                   types: ["image/png", "image/jpeg", "image/webp"]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width == height, (76...4096).contains(width),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Refresh without counting a second delivery when the server renews the same decision.
    @MainActor public func load(reusing previous: TapCactusFill? = nil,
                                allowHouseCounts: @escaping @MainActor () -> Bool = { false }) async -> TapCactusFill? {
        await load(reusing: previous, allowNetwork: { false }, allowHouseCounts: allowHouseCounts)
    }

    @MainActor public func load(reusing previous: TapCactusFill? = nil,
                                allowNetwork: @escaping @MainActor @Sendable () -> Bool,
                                allowAccounting: @escaping @MainActor @Sendable () -> Bool = { false },
                                allowHouseCounts: @escaping @MainActor () -> Bool = { false }) async -> TapCactusFill? {
        guard let d = await forPresentation(), !Task.isCancelled else { observer?(.disabled); return nil }
        let current = delivery.ticket(for: d)
        guard current(), d.modeForInline == .automatic else { observer?(.disabled); return nil }
        let listed = d.accounting?.contains("feed_card") == true
        let authorized = policy?.placementPermission(d.mode == "network" ? d.reporting : nil, choice: { allowAccounting() }) ?? allowAccounting
        let mode = SlotReporting.resolve(listed: listed, accounting: authorized(), detailed: policy == nil && allowNetwork())
        let basic = mode == .accounting
        let permitted: TapCactus.Permission = { current() && (basic ? authorized() : allowNetwork()) }
        if d.mode == "network", mode != .local, permitted() {
            return await network(d, accounting: basic, playback: policy != nil && d.reporting?.playback == true && allowNetwork(),
                                 reusing: previous, permitted: permitted)
        }
        if policy != nil, d.mode == "network", d.housePool != nil {
            // Selection still belongs to Ads. Never turn a planner no-fill, hidden
            // ad or expired flight into an indefinitely cached Flags card.
            guard let inventory = d.localInventory(for: "feed_card") else { return nil }
            return await network(d, accounting: false, playback: false,
                                 contextual: inventory, reusing: previous, permitted: {
                current() && SlotReporting.resolve(listed: listed, accounting: authorized(), detailed: false) == .local
            })
        }
        if d.mode == "network" { observer?(.suppressed) }
        // Unmeasured visitors can receive a reviewed first-party card. No paid request.
        if let previous, case .house = previous.content, previous.flag == flag,
           previous.decision == d, previous.generation == delivery.generation, !previous.hidden { return previous }
        if let ad = d.house, let url = ad.destination, let art = URL(string: ad.image) {
            let suppression = "tapcactus.house.hidden.\(space).\(ad.id)"
            guard !UserDefaults.standard.bool(forKey: suppression),
                  let image = await thumbnail(art), !Task.isCancelled, current(),
                  !UserDefaults.standard.bool(forKey: suppression) else { return nil }
            let display = session.map(TapCactusSession.Display.init)
            let item = TapCactusHousePresentation(ad: ad, image: image, url: url) { name in
                guard current() else { return }
                display?.record(name)
                guard policy == nil, d.measure == true, allowHouseCounts() else { return }
                Task { if current() && allowHouseCounts() { await count(name, ad: ad) } }
            }
            return TapCactusFill(.house(item), decision: d, flag: flag, suppression: suppression,
                                 generation: delivery.generation)
        }
        return nil
    }

    /// The publisher flag is a master stop for all network access. Keep its
    /// network decision active and turn the inline placement off at the
    /// planner to serve only the independently selected opportunities.
    /// Prepare only when the host is at an eligible break. Ordinary feed inventory
    /// can never be used for these placements. The host owns the presentation.
    /// With measurement off, require explicit house approval per space and use a
    /// direct App Store destination. A voluntary reward still needs playback proof.
    @MainActor public func prepare(_ kind: TapCactusInvitation.Kind, screen: String,
                                   measurement: Bool = true,
                                   accounting: Bool = false,
                                   allowed: @escaping @MainActor @Sendable () -> Bool) async -> TapCactusInvitation? {
        guard allowed(), let d = await forPresentation(), d.mode == "network",
              let property = d.property, let id = UUID(uuidString: property),
              d.opportunities?.contains(kind.rawValue) == true, !Task.isCancelled, allowed() else { return nil }
        var test: String?
        #if DEBUG || targetEnvironment(simulator)
        guard let token = ProcessInfo.processInfo.environment["TAPCACTUS_TEST_DEVICE"], !token.isEmpty else { return nil }
        test = token
        #endif
        let current = delivery.ticket(for: d)
        guard current() else { return nil }
        let contextual: TapCactus.ContextualHouse?
        let policyAllows = policy?.placementPermission(d.reporting, choice: { accounting })
        let authorized: TapCactus.Permission = { allowed() && (policyAllows?() ?? accounting) }
        let mode = SlotReporting.resolve(listed: d.accounting?.contains(kind.rawValue) == true,
                                         accounting: authorized(), detailed: policy == nil && measurement)
        let basic = mode == .accounting
        if mode != .local {
            contextual = nil
        } else {
            guard let inventory = d.localInventory(for: kind.rawValue) else { return nil }
            contextual = inventory
        }
        let client = TapCactus(app: property, testing: test, base: TapCactus.site, contextual: contextual, accounting: basic, playback: policy != nil && d.reporting?.playback == true && measurement, topics: topics,
                               observer: observer, onRevenue: onRevenue, permitted: {
                                   current() && (basic ? authorized() : allowed())
                               })
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("TapCactusPlacementLimits", isDirectory: true)
        let limit = PlacementLimit(directory: root, scope: (client.publisherScope ?? "") + "/" + kind.rawValue,
                                   testing: test != nil)
        guard limit.available(SeenToday.day()),
              let item = await TapCactusPresentation.prepare(kind == .rewarded ? .video : .app,
                  ads: client, space: kind.rawValue, screen: screen),
              let (_, ad) = item.delivery, item.proof == (test != nil), ad.space == kind.rawValue,
              current(), allowed(), !Task.isCancelled else { return nil }
        if kind == .rewarded {
            guard d.rewardKey?.hasPrefix("sm_pb_production_") == true, let duration = ad.video?.seconds,
                  (3...30.5).contains(duration) else { return nil }
        }
        if kind == .playable && item.art == nil { return nil }
        if !item.proof { item.localDisplay = session.map(TapCactusSession.Display.init) }
        let invitation = TapCactusInvitation(kind: kind, item: item, property: id, limit: limit,
                                             rewardKey: d.rewardKey)
        return invitation.available ? invitation : nil
    }

    @MainActor private func network(_ d: Decision, accounting: Bool, playback: Bool,
                                    contextual: TapCactus.ContextualHouse? = nil, reusing previous: TapCactusFill?,
                                    permitted: @escaping TapCactus.Permission) async -> TapCactusFill? {
        var test: String?
        #if DEBUG || targetEnvironment(simulator)
        // No developer build, UI test or simulator may consume commercial inventory.
        guard let token = ProcessInfo.processInfo.environment["TAPCACTUS_TEST_DEVICE"], !token.isEmpty else { observer?(.testMismatch); return nil }
        test = token
        #endif
        var current: TapCactusPresentation?
        if let previous, previous.flag == flag, previous.decision == d, previous.generation == delivery.generation, !previous.hidden,
           case .network(let old) = previous.content { current = old }
        guard let property = d.property, let code = d.space,
              let item = await TapCactusPresentation.prepare(nil, ads: TapCactus(app: property, testing: test, base: TapCactus.site, contextual: contextual, accounting: accounting, playback: playback, topics: topics, observer: observer, onRevenue: onRevenue, permitted: permitted),
                                                              space: code, screen: space, renewing: current),
              let (_, ad) = item.delivery, item.proof == (test != nil), permitted(), !Task.isCancelled else { return nil }
        if let house = d.house, contextual?.route(for: ad)?.storeID == house.storeID,
           UserDefaults.standard.bool(forKey: "tapcactus.house.hidden.\(space).\(house.id)") { return nil }
        // A delivery id changes on every request. Suppress the underlying ad instead.
        let stable = ad.limit?.ad ?? (ad.advertiser + "\n" + ad.headline)
        let hash = SHA256.hash(data: Data(stable.utf8)).map { String(format: "%02x", $0) }.joined()
        let suppression = "tapcactus.network.hidden.\(property).\(hash)"
        guard !UserDefaults.standard.bool(forKey: suppression) else { return nil }
        if item === current, let previous { return previous.hidden ? nil : previous }
        if !item.proof { item.localDisplay = session.map(TapCactusSession.Display.init) }
        return TapCactusFill(.network(item), decision: d, flag: flag, suppression: suppression,
                                 generation: delivery.generation)
    }
}

@MainActor public final class TapCactusFill: Identifiable {
    public enum Content {
        case house(TapCactusHousePresentation)
        case network(TapCactusPresentation)
    }
    public let id = UUID()
    public let content: Content
    public var refreshDelay: Duration { .seconds(min(60, max(30, decision.refreshSeconds ?? 60))) }
    fileprivate let decision: TapCactusSlot.Decision
    fileprivate let generation: UUID
    fileprivate let flag, suppression: String
    fileprivate var hidden: Bool { UserDefaults.standard.bool(forKey: suppression) }
    fileprivate init(_ content: Content, decision: TapCactusSlot.Decision, flag: String, suppression: String,
                     generation: UUID) {
        self.generation = generation
        self.content = content
        self.decision = decision
        self.flag = flag
        self.suppression = suppression
    }
    public func hide() {
        if case .house(let item) = content { item.record("hidden") }
        UserDefaults.standard.set(true, forKey: suppression)
    }
}

final class SlotTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func read(_ request: URLRequest, max: Int, types: Set<String>) async -> Data? {
        let options = URLSessionConfiguration.ephemeral
        options.httpShouldSetCookies = false
        options.httpCookieStorage = nil
        options.urlCache = nil
        options.urlCredentialStorage = nil
        options.timeoutIntervalForResource = 4
        options.timeoutIntervalForRequest = 3
        options.httpAdditionalHeaders = ["User-Agent": "TapCactusKit (iPhone)"]
        let session = URLSession(configuration: options, delegate: SlotTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == request.url,
                  types.contains(response.mimeType ?? ""), response.expectedContentLength <= max else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < max, !Task.isCancelled else { return nil }
                data.append(byte)
            }
            return data
        } catch { return nil }
    }
}
#endif
