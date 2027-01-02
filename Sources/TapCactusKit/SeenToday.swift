import Foundation
import CryptoKit

/// How often this phone showed each ad today, for the ads that may be shown
/// to one person only so many times a day. It is one small file among the
/// app's caches: it starts empty each day and holds the ads' ids and counts,
/// nothing about the person.
final class SeenToday: @unchecked Sendable {
    struct Count: Codable, Equatable {
        var times: Int
        var most: Int
    }

    private struct Kept: Codable {
        var day: String
        var ads: [String: Count]
    }

    private let file: URL?
    private let today: () -> String
    /// One for all: an app may make several `TapCactus` over one file.
    private static let lock = NSLock()
    private var kept: Kept

    init(file: URL?, today: @escaping () -> String = SeenToday.day) {
        self.file = file
        self.today = today
        kept = Kept(day: today(), ads: [:])
    }

    /// The file of one app id, among what the system may clear when the phone is full.
    static func file(of app: UUID?, network: URL = TapCactus.site) -> URL? {
        guard let app, let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        if network != TapCactus.site {
            let key = SHA256.hash(data: Data(network.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
            return folder.appendingPathComponent("ads-seen-\(key)-\(app.uuidString.lowercased()).json")
        }
        return folder.appendingPathComponent("tapcactus-seen-\(app.uuidString.lowercased()).json")
    }

    /// The day where the person is.
    static func day() -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    func shown(_ limit: TapCactusAd.Limit) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        turn()
        kept.ads[limit.ad, default: Count(times: 0, most: limit.aDay)].times += 1
        kept.ads[limit.ad]?.most = limit.aDay
        if let file, let data = try? JSONEncoder().encode(kept) { try? data.write(to: file, options: .atomic) }
    }

    // Compare today's actual displays against the new plan. A lowered limit
    // stops the next presentation and an increase never resets the counter.
    func reached(_ limit: TapCactusAd.Limit) -> Bool {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        turn()
        return (kept.ads[limit.ad]?.times ?? 0) >= limit.aDay
    }

    /// The ads this person has seen as often as they may today.
    func enough() -> [String] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        turn()
        return Array(kept.ads.filter { $0.value.times >= $0.value.most }.keys.sorted().prefix(50))
    }

    private func turn() {
        if let file, let data = try? Data(contentsOf: file), let old = try? JSONDecoder().decode(Kept.self, from: data) { kept = old }
        let now = today()
        if kept.day != now { kept = Kept(day: now, ads: [:]) }
    }
}
