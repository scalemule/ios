import Foundation

/// Public defaults depend only on the opaque player id, never on account details.
/// The catalogue has 1,000 word pairs and 100 locally drawn avatar variants.
public enum LeaderboardIdentity {
    public static let adjectives = "Amber Arctic Astral Azure Bold Bright Calm Cedar Clever Cloud Cosmic Crystal Curious Daring Dawn Deep Dune Ember Fern Frost Gentle Golden Indigo Jade Keen Kind Lunar Maple Merry Misty Moss Noble Nova Ocean Quiet River Silver Solar Swift Wild".split(separator: " ").map(String.init)
    public static let nouns = "Badger Bamboo Comet Crane Dragon Falcon Finch Fox Gecko Heron Koala Lotus Lynx Maple Moon Otter Owl Panda Pebble Pine Raven Robin Sparrow Tiger Willow".split(separator: " ").map(String.init)
    public static let symbols = ["leaf.fill", "moon.fill", "sun.max.fill", "sparkles", "flame.fill", "bolt.fill", "cloud.fill", "snowflake", "drop.fill", "mountain.2.fill", "tree.fill", "bird.fill", "fish.fill", "tortoise.fill", "hare.fill", "pawprint.fill", "ladybug.fill", "ant.fill", "paperplane.fill", "sailboat.fill"]

    // FNV-1a is stable across launches and platforms; Swift's Hasher is randomized.
    public static func seed(_ id: String) -> UInt64 {
        id.lowercased().utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    }

    public static func name(for id: String) -> String {
        let value = seed(id)
        return "\(adjectives[Int(value % 40)]) \(nouns[Int((value / 40) % 25)]) \(String(format: "%04d", Int((value / 1000) % 10000)))"
    }

    public static func avatar(for id: String) -> Int { Int((seed(id) / 10_000_000) % 100) }

    /// Contact details are never a board identity, including old saved profiles.
    public static func containsContact(_ text: String) -> Bool {
        let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
        return normalized.contains("@") || normalized.filter(\.isNumber).count >= 7
            || ["://", "www.", ".com", ".net", ".org", ".edu", "mailto:", "tel:"].contains(where: normalized.contains)
    }

    /// Stable comparison of opaque ids; a signed-out viewer has no own row.
    public static func isOwn(_ playerId: String, viewerId: String?) -> Bool {
        guard let viewerId, !viewerId.isEmpty else { return false }
        return playerId.lowercased() == viewerId.lowercased()
    }

    public static func shown(_ name: String?, id: String) -> String {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !containsContact(name) else { return self.name(for: id) }
        return name
    }
}
