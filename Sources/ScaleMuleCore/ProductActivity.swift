import Foundation

/// First-party, installation-scoped product activity. A current product grant
/// and an active foreground visit are both required. Never pass content IDs.
@MainActor
public final class ProductActivity {
    private let permission: AnalyticsPermission
    private let events: AnalyticsEvents
    private let usage: AppUsage
    private var active = false
    public var allowed: Bool { permission.allowed }

    public init(client: HTTPClient, product: String, revision: String,
                acquisition: AcquisitionRoute? = nil,
                eligible: @escaping @Sendable () -> Bool) {
        let policy = AnalyticsPermission(client: client, revision: revision, eligible: eligible)
        permission = policy
        let writer = AnalyticsEvents.shared(client: client, permission: policy)
        events = writer
        var fields = ["game": product, "surface": "app", "goal_revision": "1"]
        if let acquisition { fields.merge(acquisition.fields) { original, _ in original } }
        usage = AppUsage(events: writer, metadata: fields)
    }

    public func choose(until: Date?) {
        usage.pause()
        permission.choose(until: until)
        foreground(active)
    }

    public func foreground(_ isActive: Bool) {
        active = isActive
        Task { [events] in await events.refreshPermission() }
        if isActive && allowed { usage.activate() }
        else {
            usage.pause()
            Task { [usage] in await usage.flush() }
        }
    }

    /// A fixed event name with no arbitrary property bag.
    public func record(_ name: StaticString) {
        if active && allowed { usage.track(String(describing: name)) }
    }
}
