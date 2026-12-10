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
    private struct Pending: Codable {
        let id: UUID
        let name: String
        let properties: [String: AnyCodable]
        let timestamp: String
        let userId: String?
        let identity: Identity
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
    private var buffer: [Pending] = []
    private var flushTask: Task<Void, Never>?
    private var sending = false
    private var failedAttempts = 0
    private let maxBuffer: Int
    private let flushDelay: UInt64

    public init(client: HTTPClient, maxBuffer: Int = 25, flushAfterSeconds: Double = 5, defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
        self.queueKey = Self.pendingEventsKey(for: client)
        self.maxBuffer = maxBuffer
        self.flushDelay = UInt64(flushAfterSeconds * 1_000_000_000)
        self.buffer = (defaults.data(forKey: queueKey)
                       .flatMap { try? JSONDecoder().decode([Pending].self, from: $0) }) ?? []
        if !buffer.isEmpty { Task { await self.flush() } }
    }

    /// Record an event (fire and forget). Values must be strings, numbers or booleans.
    public nonisolated func emit(_ name: String, _ properties: [String: Any?] = [:], userId: String? = nil) {
        let clean = properties.compactMapValues { $0 }.mapValues(AnyCodable.init)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        Task { await self.record(name: name, properties: clean, timestamp: timestamp, userId: userId) }
    }

    /// Send what is waiting now (for example when the app goes to the background).
    public func flush() async {
        guard !sending, !buffer.isEmpty else { return }
        sending = true
        defer { sending = false }
        let device = Self.device
        let userAgent = Self.userAgent()
        while !buffer.isEmpty {
            let batch = Array(buffer.prefix(max(1, maxBuffer)))
            let events: [[String: Any]] = batch.map { item in
                Self.payload(name: item.name, properties: item.properties, timestamp: item.timestamp,
                             identity: item.identity, device: device, userId: item.userId)
            }
            let result = await client.requestVoid(RequestOptions(
                method: .post,
                path: "/v1/analytics/v2/events/batch",
                body: ["events": events],
                retryable: false,
                headers: ["User-Agent": userAgent]
            ))
            guard result.isSuccess else {
                failedAttempts += 1
                let seconds = min(300.0, 5.0 * pow(2.0, Double(min(failedAttempts - 1, 6))))
                scheduleFlush(after: UInt64(seconds * 1_000_000_000))
                return
            }
            let sentIds = Set(batch.map(\.id))
            buffer.removeAll { sentIds.contains($0.id) }
            persist()
            failedAttempts = 0
        }
    }

    /// Events waiting to be sent (for tests).
    public var pendingCount: Int { buffer.count }

    /// The ids sent with events now; starts a new session after 30 minutes without events.
    public func identity(now: Date = Date()) -> Identity {
        let anonymous: String
        if let saved = defaults.string(forKey: Self.anonymousIdKey), !saved.isEmpty {
            anonymous = saved
        } else {
            anonymous = UUID().uuidString.lowercased()
            defaults.set(anonymous, forKey: Self.anonymousIdKey)
        }
        let last = defaults.object(forKey: Self.lastEventKey) as? Date
        var session = defaults.string(forKey: Self.sessionIdKey) ?? ""
        if session.isEmpty || last.map({ now.timeIntervalSince($0) > Self.sessionTimeout }) ?? true {
            session = UUID().uuidString.lowercased()
            defaults.set(session, forKey: Self.sessionIdKey)
        }
        defaults.set(now, forKey: Self.lastEventKey)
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

    private func record(name: String, properties: [String: AnyCodable], timestamp: String, userId: String?) {
        let item = Pending(id: UUID(), name: name, properties: properties, timestamp: timestamp,
                           userId: userId, identity: identity())
        buffer.append(item)
        if buffer.count > Self.maxQueuedEvents { buffer.removeFirst(buffer.count - Self.maxQueuedEvents) }
        persist()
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
