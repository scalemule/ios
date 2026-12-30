import Foundation

/// An observed campaign open. Never persist a full URL, invite, login token or click identifier.
public struct AppCampaign: Equatable, Sendable {
    public let source: String
    public let medium: String
    public let campaign: String?

    public init?(source: String, medium: String, campaign: String? = nil) {
        func valid(_ field: String) -> Bool {
            (1...80).contains(field.utf8.count) && field.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95, 46].contains($0)
            }
        }
        guard valid(source), valid(medium), campaign.map(valid) ?? true else { return nil }
        self.source = source.lowercased()
        self.medium = medium.lowercased()
        self.campaign = campaign
    }

    /// The host app supplies its permitted universal link hosts or its own URL scheme.
    /// Authentication callbacks, custom ports, fragments and ambiguous duplicate tags are refused.
    public init?(url: URL, webHosts: Set<String>, appScheme: String, appHost: String = "open") {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), let scheme = parts.scheme?.lowercased(),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              (scheme == "https" && webHosts.contains(host) && ["/", "", "/open"].contains(parts.path))
                || (scheme == appScheme && host == appHost && ["", "/"].contains(parts.path))
        else { return nil }
        var tags = [String: String]()
        for item in parts.queryItems ?? [] {
            guard ["utm_source", "utm_medium", "utm_campaign"].contains(item.name),
                  tags[item.name] == nil, let value = item.value else { return nil }
            tags[item.name] = value
        }
        guard let source = tags["utm_source"], let medium = tags["utm_medium"] else { return nil }
        self.init(source: source, medium: medium, campaign: tags["utm_campaign"])
    }
}

/// Measures time while an app is active. Foreground time is a visibility signal,
/// not proof of human attention. Use one instance per app, not per tab or window.
@MainActor
public final class AppUsage {
    private let events: AnalyticsEvents
    private let metadata: [String: String]
    private let uptime: () -> TimeInterval
    private var last: TimeInterval?
    private var screen: String?
    private var baseScreen: String?
    private var overlays: [(id: UUID, name: String)] = []
    private var timer: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    public var userId: String?

    public init(events: AnalyticsEvents, metadata: [String: String] = [:],
                uptime: (() -> TimeInterval)? = nil) {
        self.events = events
        self.metadata = metadata
        let origin = ContinuousClock.now
        self.uptime = uptime ?? {
            let elapsed = origin.duration(to: .now).components
            return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        }
    }

    deinit { timer?.cancel() }

    /// Use from the app lifecycle. Existing apps with their own persistent
    /// first-open markers can use resume() and emit their own visit events.
    public func activate() {
        if resume() { track("app_viewed") }
    }

    /// Returns false on repeated .active callbacks without an intervening pause.
    @discardableResult
    public func resume() -> Bool {
        guard last == nil else { return false }
        last = uptime()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self else { return }
                self.checkpoint()
            }
        }
        return true
    }

    public func pause() {
        checkpoint()
        timer?.cancel()
        timer = nil
        last = nil
    }

    public func viewed(_ name: String) {
        baseScreen = name
        updateScreen()
    }

    public func presented(_ name: String, id: UUID) {
        guard !overlays.contains(where: { $0.id == id }) else { return }
        overlays.append((id, name))
        updateScreen()
    }

    public func dismissed(id: UUID) {
        overlays.removeAll { $0.id == id }
        updateScreen()
    }

    private func updateScreen() {
        let next = overlays.last?.name ?? baseScreen
        guard next != screen else { return }
        checkpoint()
        screen = next
        if let next { track("page_viewed", ["screen_name": next, "page_path": "/ios/" + next]) }
    }

    public func opened(_ campaign: AppCampaign) {
        var tags = ["utm_source": campaign.source, "utm_medium": campaign.medium]
        tags["utm_campaign"] = campaign.campaign
        track("campaign_opened", tags)
    }

    public func track(_ name: String, _ properties: [String: String] = [:]) {
        enqueue(name, properties, elapsed: nil)
    }

    public func flush() async {
        await tail?.value
        await events.flush()
    }

    func checkpoint() {
        guard let previous = last else { return }
        let now = uptime()
        last = now
        // A missed lifecycle callback or suspended process must not report hours of activity.
        guard now > previous, now - previous <= 30 else { return }
        let milliseconds = Int((now * 1000).rounded(.down)) - Int((previous * 1000).rounded(.down))
        guard milliseconds > 0 else { return }
        enqueue("app_engaged", ["screen_name": screen ?? "unassigned"], elapsed: milliseconds)
    }

    private func enqueue(_ name: String, _ properties: [String: String], elapsed: Int?) {
        let snapshot = events.grant
        guard events.accepts(snapshot) else { return }
        let fields = properties.merging(metadata) { _, release in release }
        let now = Date()
        // Retain event order and capture identity and occurrence time before any network await.
        tail = Task { [tail, events, userId] in
            await tail?.value
            guard events.accepts(snapshot) else { return }
            await events.recordUsage(name, fields: fields, userId: userId, at: now, elapsed: elapsed)
        }
    }
}
