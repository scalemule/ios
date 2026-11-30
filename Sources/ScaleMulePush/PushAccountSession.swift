import Foundation

/// A session for an account already signed in on this install. The app keeps
/// these in its Keychain; the push module retains only an in-memory snapshot.
public struct PushAccountSession: Sendable, Equatable {
    public let userId: String
    public let sessionToken: String
    public let label: String?
    public init(userId: String, sessionToken: String, label: String? = nil) {
        self.userId = userId
        self.sessionToken = sessionToken
        self.label = label
    }
}
