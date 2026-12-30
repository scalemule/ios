import CryptoKit
import Foundation

/// Product analytics for any ScaleMule app: named events with properties,
/// batched to ScaleMule Analytics (`/v1/analytics/v2/events/batch`), the
/// same place the web SDK and upload telemetry send theirs. Sending happens
/// off the UI path; failed batches stay on the device for a later attempt.
///
/// Each event carries an app-scoped anonymous id (a random id made on first
/// use and kept in this app's defaults; not the advertising identifier and
/// not shared with other apps) and a session id that rotates after 30 minutes
/// without events, so the analytics service can count people and visits.
/// Analytics requests name the app in their User-Agent (`App/1.0 (9) iOS/26.2`):
/// the service counts the SDK's own User-Agent as automated traffic.
public actor AnalyticsEvents {
    /// Feed and app instrumentation must use a single writer for the same queue.
    private final class Registry: @unchecked Sendable {
        final class Entry {
            weak var instance: AnalyticsEvents?
            init(_ instance: AnalyticsEvents) { self.instance = instance }
        }
        let lock = NSLock()
        var writers: [String: Entry] = [:]
    }
    private static let registry = Registry()

    public nonisolated static func shared(client: HTTPClient, permission: AnalyticsPermission? = nil) -> AnalyticsEvents {
        let key = pendingEventsKey(for: client) + (permission == nil ? "" : ".gated")
        registry.lock.lock()
        defer { registry.lock.unlock() }
        if let existing = registry.writers[key]?.instance { return existing }
        registry.writers = registry.writers.filter { $0.value.instance != nil }
        let instance = AnalyticsEvents(client: client, permission: permission)
        registry.writers[key] = Registry.Entry(instance)
        return instance
    }

    private struct Receipt: Decodable, Sendable {
        let tracked: Int
        let retryIndices: [Int]?
        enum CodingKeys: String, CodingKey {
            case tracked
            case retryIndices = "retry_indices"
        }
    }

    private struct Pending: Codable {
        let id: UUID
        let name: String
        let properties: [String: AnyCodable]
        let timestamp: String
        let userId: String?
        let identity: Identity
        var duration: Int?
        var installationScoped: Bool?
    }

    /// Who is sending, the same for every event of this app on this device.
    public struct Identity: Sendable, Equatable, Codable {
        public let anonymousId: String
        public let sessionId: String
    }

    static let anonymousIdKey = "scalemule.analytics.anonymous_id"
    static let sessionIdKey = "scalemule.analytics.session_id"
    static let lastEventKey = "scalemule.analytics.last_event_at"
    static let pendingEventsKey = "scalemule.analytics.pending_events"
    static let sessionTimeout: TimeInterval = 30 * 60
    static let maxQueuedEvents = 1_000

    private let client: HTTPClient
    private let defaults: UserDefaults
    private let queueKey: String
    private let identityPrefix: String
    private static let ownership = NSLock()

    /// Keep pre-upgrade anonymous and session IDs in the primary app only.
    private nonisolated static func prefix(_ store: UserDefaults, scope: String) -> String {
        ownership.lock()
        defer { ownership.unlock() }
        let ownerKey = "scalemule.analytics.primary"
        if store.string(forKey: ownerKey) == nil { store.set(scope, forKey: ownerKey) }
        return store.string(forKey: ownerKey) == scope ? "" : scope + "."
    }
    private nonisolated let permission: AnalyticsPermission?
    private var generation: UUID?
    private var retryAfter: Date?
    private var batchLimit: Int
    private var buffer: [Pending] = []
    private var flushTask: Task<Void, Never>?
    private var sending = false
    /// Local, aggregate diagnostics. No identifiers or automatic uploads.
    public struct DeliveryHealth: Sendable {
        public fileprivate(set) var retries = 0
        public fileprivate(set) var overflow = 0
        public fileprivate(set) var rejected = 0
        public fileprivate(set) var expired = 0
    }
    public private(set) var health = DeliveryHealth()
    private var failedAttempts = 0
    private let maxBuffer: Int
    private let flushDelay: UInt64

    public init(client: HTTPClient, maxBuffer: Int = 25, flushAfterSeconds: Double = 5, defaults: UserDefaults = .standard, permission: AnalyticsPermission? = nil) {
        self.permission = permission
        self.client = client
        self.defaults = defaults
        let primary = Self.pendingEventsKey(for: client)
        if permission?.replacesLegacyQueue == true && !defaults.bool(forKey: primary + ".migrated") {
            // Migration must not replay pre-permission gameplay on an upgrade.
            Self.erase(defaults, key: primary, prefix: Self.prefix(defaults, scope: primary))
            defaults.set(true, forKey: primary + ".migrated")
        }
        self.queueKey = permission == nil ? primary : primary + ".gated"
        self.identityPrefix = Self.prefix(defaults, scope: queueKey)
        self.maxBuffer = min(100, max(1, maxBuffer))
        self.batchLimit = min(100, max(1, maxBuffer))
        self.flushDelay = UInt64(flushAfterSeconds * 1_000_000_000)
        let generation = permission?.generation
        self.generation = generation
        let grantKey = queueKey + ".generation"
        if permission != nil && (generation == nil || defaults.string(forKey: grantKey) != generation?.uuidString) {
            Self.erase(defaults, key: queueKey, prefix: identityPrefix)
            defaults.set(generation?.uuidString, forKey: grantKey)
        }
        self.buffer = (defaults.data(forKey: queueKey)
                       .flatMap { try? JSONDecoder().decode([Pending].self, from: $0) }) ?? []
        if !buffer.isEmpty { Task { await self.flush() } }
    }

    private nonisolated static func erase(_ store: UserDefaults, key: String, prefix: String) {
        for suffix in ["", ".activeSession", ".activeMilliseconds", ".measured", ".generation"] {
            store.removeObject(forKey: key + suffix)
        }
        for label in [anonymousIdKey, sessionIdKey, lastEventKey] { store.removeObject(forKey: prefix + label) }
    }

    /// Call after withdrawal, account reset, and eligibility changes. Automatic
    /// retries and new records also consult the current permission independently.
    @discardableResult public func refreshPermission() -> Bool {
        guard let permission else { return true }
        let next = permission.generation
        if generation != next {
            flushTask?.cancel()
            flushTask = nil
            buffer = []
            health = DeliveryHealth()
            retryAfter = nil
            failedAttempts = 0
            batchLimit = maxBuffer
            Self.erase(defaults, key: queueKey, prefix: identityPrefix)
            defaults.set(next?.uuidString, forKey: queueKey + ".generation")
            generation = next
        }
        return next != nil
    }

    nonisolated var grant: UUID? { permission?.generation }
    nonisolated func accepts(_ snapshot: UUID?) -> Bool {
        permission == nil || (snapshot != nil && permission?.generation == snapshot)
    }

    /// Record an event (fire and forget). Values must be strings, numbers or booleans.
    public nonisolated func emit(_ name: String, _ properties: [String: Any?] = [:], userId: String? = nil) {
        let snapshot = grant
        guard accepts(snapshot) else { return }
        let clean = properties.compactMapValues { $0 }.mapValues(AnyCodable.init)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: Date())
        Task {
            await self.record(name: name, properties: clean, timestamp: timestamp, userId: userId, snapshot: snapshot)
        }
    }

    /// Send what is waiting now (for example when the app goes to the background).
    public func flush() async {
        guard refreshPermission(), !sending, !buffer.isEmpty else { return }
        if permission != nil {
            let before = buffer.count
            let now = Date()
            let formatter = ISO8601DateFormatter()
            let legacy = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            buffer.removeAll { event in
                guard let date = formatter.date(from: event.timestamp) ?? legacy.date(from: event.timestamp)
                else { return true }
                return now.timeIntervalSince(date) > 7 * 86400 || date.timeIntervalSince(now) > 300
            }
            if buffer.count != before {
                health.expired += before - buffer.count
                persist()
                if buffer.isEmpty { return }
            }
        }
        if let retryAfter, retryAfter > Date() {
            scheduleFlush(after: UInt64(max(0.01, min(300, retryAfter.timeIntervalSinceNow)) * 1e9))
            return
        }
        flushTask?.cancel()
        flushTask = nil
        sending = true
        defer { sending = false }
        let device = Self.device
        let userAgent = Self.userAgent()
        while refreshPermission(), !buffer.isEmpty {
            let sentUnder = generation
            let scoped = buffer.first?.installationScoped == true
            let batch = Array(buffer.prefix(batchLimit).prefix { ($0.installationScoped == true) == scoped })
            let events: [[String: Any]] = batch.map { item in
                var payload = Self.payload(name: item.name, properties: item.properties, timestamp: item.timestamp,
                                           identity: item.identity, device: device, userId: permission == nil ? item.userId : nil)
                payload["client_event_id"] = item.id.uuidString.lowercased()
                payload["session_duration_seconds"] = item.duration
                if item.name == "campaign_opened" || item.name == "apple_ads_attributed" {
                    for field in ["utm_source", "utm_medium", "utm_campaign"] {
                        payload[field] = item.properties[field]?.value
                    }
                }
                return payload
            }
            let result = await client.request(RequestOptions(
                method: .post,
                path: "/v1/analytics/v2/events/batch",
                body: ["events": events],
                // Never attach a later login's token to a replayed installation event.
                credential: scoped ? .none : .accessToken,
                retryable: false,
                headers: ["User-Agent": userAgent]
            ), as: Receipt.self)
            guard refreshPermission() else { return }
            if sentUnder != generation { continue }
            var completed = Set<UUID>()
            if let receipt = result.data {
                if let retry = receipt.retryIndices,
                   receipt.tracked >= 0, receipt.tracked + retry.count <= batch.count,
                   Set(retry).count == retry.count, retry.allSatisfy({ batch.indices.contains($0) }) {
                    health.rejected += batch.count - retry.count - receipt.tracked
                    let keep = Set(retry)
                    completed = Set(batch.indices.filter { !keep.contains($0) }.map { batch[$0].id })
                } else if receipt.retryIndices == nil && receipt.tracked == batch.count {
                    completed = Set(batch.map(\.id))
                }
            } else if let status = result.error?.statusCode, [400, 413, 422].contains(status) {
                // Isolate a malformed event without dropping valid neighbours.
                if batch.count > 1 { batchLimit = max(1, batch.count / 2); continue }
                health.rejected += 1
                completed = Set(batch.map(\.id))
            }
            buffer.removeAll { completed.contains($0.id) }
            persist()
            if completed.count < batch.count {
                health.retries += 1
                failedAttempts += 1
                let seconds = min(300.0, 5.0 * pow(2.0, Double(min(failedAttempts - 1, 6))))
                retryAfter = Date().addingTimeInterval(seconds)
                scheduleFlush(after: UInt64(seconds * 1_000_000_000))
                return
            }
            retryAfter = nil
            batchLimit = maxBuffer
            failedAttempts = 0
        }
    }

    /// Events waiting to be sent (for tests).
    public var pendingCount: Int { buffer.count }

    /// The ids sent with events now; starts a new session after 30 minutes without events.
    public func identity(now: Date = Date()) -> Identity {
        guard refreshPermission() else { return Identity(anonymousId: "", sessionId: "") }
        let anonymous: String
        if let saved = defaults.string(forKey: identityPrefix + Self.anonymousIdKey), !saved.isEmpty {
            anonymous = saved
        } else {
            anonymous = UUID().uuidString.lowercased()
            defaults.set(anonymous, forKey: identityPrefix + Self.anonymousIdKey)
        }
        let last = defaults.object(forKey: identityPrefix + Self.lastEventKey) as? Date
        var session = defaults.string(forKey: identityPrefix + Self.sessionIdKey) ?? ""
        if session.isEmpty || last.map({ now.timeIntervalSince($0) > Self.sessionTimeout }) ?? true {
            session = UUID().uuidString.lowercased()
            defaults.set(session, forKey: identityPrefix + Self.sessionIdKey)
        }
        defaults.set(now, forKey: identityPrefix + Self.lastEventKey)
        return Identity(anonymousId: anonymous, sessionId: session)
    }

    /// What the device is, in the analytics service's fields.
    struct Device: Sendable {
        let os: String
        let osVersion: String
        let model: String
        let type: String
    }

    static var device: Device {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        #if os(iOS)
        let os = "iOS"
        let type = model.hasPrefix("iPad") ? "tablet" : "mobile"
        #elseif os(macOS)
        let os = "macOS"
        let type = "desktop"
        #else
        let os = "Apple"
        let type = "mobile"
        #endif
        return Device(os: os, osVersion: "\(version.majorVersion).\(version.minorVersion)", model: model, type: type)
    }

    /// One event in the analytics service's v2 shape.
    static func payload(name: String, properties: [String: AnyCodable], timestamp: String, identity: Identity, device: Device, userId: String? = nil) -> [String: Any] {
        var props = properties.mapValues(\.value)
        props["platform"] = "ios"
        var event: [String: Any] = [
            "event_name": name,
            "properties": props,
            "client_timestamp": timestamp,
            "anonymous_id": identity.anonymousId,
            "session_id": identity.sessionId,
            "os": device.os,
            "os_version": device.osVersion,
            "device_model": device.model,
            "device_type": device.type,
        ]
        if let userId, !userId.isEmpty { event["user_id"] = userId }
        return event
    }

    /// The app's own name and version, so analytics see a person's app and not a script.
    static func userAgent(bundle: Bundle = .main, device: Device = device) -> String {
        let info = bundle.infoDictionary ?? [:]
        let rawName = (info["CFBundleName"] as? String) ?? (info["CFBundleExecutable"] as? String) ?? "App"
        let name = rawName.filter { !$0.isWhitespace && $0 != "/" }
        let version = (info["CFBundleShortVersionString"] as? String) ?? "1.0"
        let build = (info["CFBundleVersion"] as? String) ?? "1"
        return "\(name.isEmpty ? "App" : name)/\(version) (\(build)) \(device.os)/\(device.osVersion) (\(device.model)) SMSwiftKit"
    }

    private func record(name: String, properties: [String: AnyCodable], timestamp: String, userId: String?, snapshot: UUID?) {
        guard accepts(snapshot), refreshPermission() else { return }
        let who = identity()
        let hasClock = defaults.string(forKey: queueKey + ".activeSession") == who.sessionId
        let seconds = hasClock ? defaults.integer(forKey: queueKey + ".activeMilliseconds") / 1000 : nil
        append(Pending(id: UUID(), name: name, properties: properties, timestamp: timestamp,
                       userId: userId, identity: who, duration: seconds, installationScoped: permission != nil))
    }

    func recordUsage(_ name: String, fields: [String: String], userId: String?, at date: Date, elapsed: Int?) {
        guard refreshPermission() else { return }
        if name == "app_viewed" && fields["visit"] == nil {
            let marker = queueKey + ".measured"
            let first = !defaults.bool(forKey: marker) && !buffer.contains { $0.name == "app_first_viewed" }
            var visit = fields
            visit["visit"] = first ? "first_measured" : "returning"
            recordUsage(name, fields: visit, userId: userId, at: date, elapsed: nil)
            if first {
                recordUsage("app_first_viewed", fields: fields, userId: userId, at: date, elapsed: nil)
                // Recover the marker from the persisted event after an interrupted write.
                if buffer.contains(where: { $0.name == "app_first_viewed" }) { defaults.set(true, forKey: marker) }
            }
            return
        }
        let who = identity(now: date)
        let sessionKey = queueKey + ".activeSession"
        let totalKey = queueKey + ".activeMilliseconds"
        let previous = defaults.string(forKey: sessionKey) == who.sessionId ? defaults.integer(forKey: totalKey) : 0
        let total = previous + (elapsed ?? 0)
        defaults.set(who.sessionId, forKey: sessionKey)
        defaults.set(total, forKey: totalKey)
        var props = fields.mapValues(AnyCodable.init)
        props["app_version"] = props["app_version"] ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map(AnyCodable.init)
        props["app_build"] = props["app_build"] ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).map(AnyCodable.init)
        props["measurement_version"] = AnyCodable(1)
        if let elapsed { props["active_ms"] = AnyCodable(elapsed) }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        append(Pending(id: UUID(), name: name, properties: props, timestamp: formatter.string(from: date),
                       userId: userId, identity: who, duration: total / 1000, installationScoped: true))
    }

    private func append(_ item: Pending) {
        if permission != nil && item.userId != nil { health.rejected += 1; return }
        buffer.append(item)
        if buffer.count > Self.maxQueuedEvents {
            // Prefer losing a pulse over a first open or conversion on long offline runs.
            let disposable = buffer.firstIndex { $0.name == "app_engaged" || $0.name == "page_viewed" }
            health.overflow += 1
            buffer.remove(at: disposable ?? buffer.firstIndex { $0.name != "app_first_viewed" } ?? 0)
        }
        persist()
        guard !sending, retryAfter == nil else { return }
        if buffer.count >= maxBuffer {
            Task { await self.flush() }
        } else {
            scheduleFlush(after: flushDelay)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(buffer) {
            defaults.set(data, forKey: queueKey)
        }
    }

    /// A device may use multiple ScaleMule apps or switch gateways. Never
    /// replay one tenant's queued events through another tenant's API key.
    static func pendingEventsKey(for client: HTTPClient) -> String {
        let config = client.configuration
        let scope = Data((config.baseURL.absoluteString + "|" + config.apiKey).utf8)
        let digest = SHA256.hash(data: scope).prefix(12).map { String(format: "%02x", $0) }.joined()
        return pendingEventsKey + "." + digest
    }

    private func scheduleFlush(after delay: UInt64) {
        guard flushTask == nil else { return }
        flushTask = Task {
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            self.flushTask = nil
            await self.flush()
        }
    }
}
