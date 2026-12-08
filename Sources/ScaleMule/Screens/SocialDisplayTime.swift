#if os(iOS)
import SwiftUI


enum SocialDisplayTime {
    /// "Just now", "5m", "3h", "2d", then the date.
    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let interval = now.timeIntervalSince(date)
        if interval < 60 { return "Just now" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86400 { return "\(Int(interval / 3600))h" }
        if interval < 604800 { return "\(Int(interval / 86400))d" }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        return formatter.string(from: date)
    }

    /// 1,234 → "1.2K", 3,400,000 → "3.4M".
    static func count(_ value: Int) -> String {
        switch value {
        case ..<1000: return "\(value)"
        case ..<10_000: return String(format: "%.1fK", Double(value) / 1000).replacingOccurrences(of: ".0K", with: "K")
        case ..<1_000_000: return "\(value / 1000)K"
        default: return String(format: "%.1fM", Double(value) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
        }
    }
}
#endif
