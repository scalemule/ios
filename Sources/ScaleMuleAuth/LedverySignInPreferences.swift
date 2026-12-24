import Foundation

/// Presentation hints only. An app must separately enable and implement each method.
public enum LedveryMethod: String, Hashable, Sendable {
    case email, phone, facebook, google, apple
}

/// Keep presentation local to this app. Only the method and expiry are persisted.
/// Passing the public Ledvery client ID separates multiple brands in the same app.
public struct LedverySignInPreferences {
    private let storage: UserDefaults
    private let prefix: String
    private static let lifetime: TimeInterval = 30 * 86_400

    public init(clientID: String, storage: UserDefaults = .standard) {
        self.storage = storage
        prefix = "sm.ledvery.v1." + clientID + "."
    }

    /// For an app with a single Ledvery client. Multi-client apps should use
    /// the public client ID initializer instead.
    public static var application: Self {
        Self(clientID: Bundle.main.bundleIdentifier ?? Bundle.main.bundleURL.lastPathComponent)
    }

    /// Call for a new universal link before opening the card. Ignore ambiguous links.
    public func arrival(_ url: URL, now: Date = Date()) {
        guard url.scheme?.lowercased() == "https",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        var signals = Set<LedveryMethod>()
        for item in items {
            guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !value.isEmpty else { continue }
            switch item.name {
            case "fbclid": signals.insert(.facebook)
            case "gclid", "gbraid", "wbraid", "gad_source": signals.insert(.google)
            case "utm_source":
                switch value {
                case "fb", "facebook", "meta", "instagram", "ig", "facebook_ads": signals.insert(.facebook)
                case "google", "googleads", "google_ads", "adwords", "pmax", "youtube": signals.insert(.google)
                case "apple", "apple_ads", "apple_search_ads", "apple_news": signals.insert(.apple)
                default: break
                }
            default: break
            }
        }
        if signals.count == 1, let first = signals.first { save(first, key: "first", now: now) }
    }

    /// Call only after a successful interactive sign-in, including any required link.
    public func signedIn(using method: LedveryMethod, now: Date = Date()) {
        save(method, key: "last", now: now)
    }

    public func forget() {
        storage.removeObject(forKey: prefix + "first")
        storage.removeObject(forKey: prefix + "last")
    }

    public func lastUsed(now: Date = Date()) -> LedveryMethod? {
        value("last", now: now)
    }

    /// One contact button. Its action opens the most recently verified enabled tab.
    public func choices(enabled: Set<LedveryMethod>, now: Date = Date()) -> [LedveryMethod] {
        var rows: [LedveryMethod] = []
        if let last = lastUsed(now: now), (last == .email || last == .phone), enabled.contains(last) {
            rows.append(last)
        } else if enabled.contains(.phone) {
            rows.append(.phone)
        } else if enabled.contains(.email) {
            rows.append(.email)
        }
        let social: [LedveryMethod] = [.facebook, .google, .apple]
        rows += social.filter(enabled.contains)
        if let first = value("first", now: now), social.contains(first), let index = rows.firstIndex(of: first) {
            rows.remove(at: index)
            rows.insert(first, at: 0)
        }
        return rows
    }

    private func save(_ method: LedveryMethod, key: String, now: Date) {
        storage.set(["method": method.rawValue, "until": now.timeIntervalSince1970 + Self.lifetime],
                    forKey: prefix + key)
    }

    private func value(_ key: String, now: Date) -> LedveryMethod? {
        guard let entry = storage.dictionary(forKey: prefix + key),
              let raw = entry["method"] as? String, let until = entry["until"] as? Double,
              until > now.timeIntervalSince1970, until <= now.timeIntervalSince1970 + Self.lifetime else { return nil }
        return LedveryMethod(rawValue: raw)
    }
}
