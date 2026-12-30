import Foundation

/// A local product analytics choice. The host must supply its current eligibility
/// policy. Changing its revision requires a fresh choice. Never used for ads.
public final class AnalyticsPermission: @unchecked Sendable {
    private let store: UserDefaults
    private let key: String
    let replacesLegacyQueue: Bool
    private let revision: String
    private let eligible: @Sendable () -> Bool
    private struct Grant: Codable {
        let revision: String
        let generation: UUID
        let until: Date
    }

    public init(client: HTTPClient, revision: String, defaults: UserDefaults = .standard, replacesLegacyQueue: Bool = false,
                eligible: @escaping @Sendable () -> Bool) {
        self.store = defaults
        self.replacesLegacyQueue = replacesLegacyQueue
        self.key = AnalyticsEvents.pendingEventsKey(for: client) + ".permission"
        self.revision = revision
        self.eligible = eligible
    }

    public var allowed: Bool { generation != nil }

    var generation: UUID? {
        guard !revision.isEmpty, eligible(), let data = store.data(forKey: key),
              let grant = try? JSONDecoder().decode(Grant.self, from: data),
              grant.revision == revision, grant.until > Date() else { return nil }
        return grant.generation
    }

    /// A new grant cannot resume an older grant's queue, even after a crash.
    public func choose(until: Date?) {
        guard eligible(), !revision.isEmpty, let until, until > Date(),
              let data = try? JSONEncoder().encode(Grant(revision: revision, generation: UUID(), until: until))
        else { store.removeObject(forKey: key); return }
        store.set(data, forKey: key)
    }
}
