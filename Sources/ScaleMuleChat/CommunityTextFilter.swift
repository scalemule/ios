import Foundation

/// The same check runs on the composer, incoming history, and realtime updates.
/// Membership and server report/takedown controls are independent of this UI filter.
enum CommunityTextFilter {
    private static let words: Set<String> = ["fuck", "fucking", "motherfucker", "shit", "bitch", "cunt", "faggot", "nigger", "пизда", "хуй"]
    private static let substitutions: [Character: Character] = ["@":"a", "4":"a", "3":"e", "1":"i", "!":"i", "|":"i", "0":"o", "$":"s", "5":"s", "7":"t"]
    static func permits(_ text: String) -> Bool {
        let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
        if normalized.contains("他妈的") { return false }
        let tokens = String(normalized.map { substitutions[$0] ?? $0 }).split { !$0.isLetter && !$0.isNumber }
        for index in tokens.indices {
            if words.contains(String(tokens[index])) { return false }
            var joined = ""
            for fragment in tokens[index...].prefix(12) {
                if fragment.count > 2 { break }
                joined += fragment
                if words.contains(joined) { return false }
            }
        }
        return true
    }
}
