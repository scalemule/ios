import Foundation

/// One marker per board and account. Sharing a phone never suppresses another
/// player's score. The server remains authoritative after reinstall or retry.
public struct LeaderboardSubmissionLedger {
    private let defaults: UserDefaults
    private let namespace: String
    public init(namespace: String, defaults: UserDefaults = .standard) {
        self.namespace = namespace
        self.defaults = defaults
    }
    private func key(userId: String) -> String { "\(namespace).\(userId.lowercased())" }
    public func contains(period: String, userId: String?) -> Bool {
        guard let userId, !userId.isEmpty else { return false }
        return defaults.string(forKey: key(userId: userId)) == period
    }
    public func mark(period: String, userId: String) {
        guard !userId.isEmpty else { return }
        defaults.set(period, forKey: key(userId: userId))
    }
    public func clear(userId: String) { defaults.removeObject(forKey: key(userId: userId)) }
}
