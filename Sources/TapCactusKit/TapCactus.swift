import Foundation
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// TapCactus ads in an app.
///
/// ```swift
/// let ads = TapCactus(app: "0198…")          // the app's id, from TapCactus, Publishers
///
/// // In a screen
/// TapCactusAdSlot("feed_card", screen: "feed", from: ads)
/// ```
///
/// The kit sends TapCactus the app's id, the names of the ad spaces and of the
/// screen, and whether an ad was shown, seen or tapped. It reads no device or
/// advertising id, stores nothing on the phone and never needs the tracking
/// prompt. Without a connection, or without an ad, a space takes no room.
public final class TapCactus: @unchecked Sendable {
    public static let site = URL(string: "https://ads.tapcactus.com")!

    enum Event: String { case shown, viewed }

    private let app: UUID?
    private let base: URL
    private let session: URLSession
    private let testing: String?

    /// - Parameters:
    ///   - app: The app's id, as TapCactus shows it under Publishers.
    ///   - testing: The code of a test phone, from Publishers, Placements. With it the app gets
    ///     test ads only, which nobody pays for and nobody counts. Leave it out of a release.
    public convenience init(app: String, testing: String? = nil) {
        // Nothing of one ad reaches the next: no cookies, no stored answers.
        let plain = URLSessionConfiguration.ephemeral
        plain.httpCookieAcceptPolicy = .never
        plain.httpShouldSetCookies = false
        plain.timeoutIntervalForRequest = 10
        self.init(app: app, testing: testing, base: Self.site, session: URLSession(configuration: plain))
    }

    init(app: String, testing: String?, base: URL, session: URLSession) {
        self.app = UUID(uuidString: app)
        self.testing = testing
        self.base = base
        self.session = session
        if self.app == nil { print("TapCactus: this is not an app id. Copy it from TapCactus, Publishers.") }
    }

    /// The ads for these spaces of one screen, by the name of the space. A
    /// space with no ad is not in the answer. It never fails: with no answer
    /// there are no ads.
    ///
    /// Ask once for all the spaces of a screen, so that one advertiser is not
    /// shown twice on it.
    public func ads(for spaces: [String], screen: String) async -> [String: TapCactusAd] {
        guard let app, !spaces.isEmpty else { return [:] }
        var body: [String: Any] = ["app": app.uuidString.lowercased(), "spaces": Array(Set(spaces)).sorted(), "screen": screen, "system": await Self.system()]
        if let testing { body["test"] = testing }
        guard let data = await send("api/v1/app/ads", body), let answer = try? JSONDecoder().decode(AdsAnswer.self, from: data) else { return [:] }
        return answer.ads(from: base).filter { spaces.contains($0.key) }
    }

    /// Says that an ad was shown, or seen. `showing` is made for one showing of one ad and says nothing about the person.
    func report(_ event: Event, of ad: TapCactusAd, showing: UUID) async {
        guard let app, !ad.isTest else { return }
        _ = await send("api/v1/app/seen", [
            "app": app.uuidString.lowercased(), "ad": ad.id.uuidString.lowercased(), "space": ad.space,
            "event": event.rawValue, "showing": showing.uuidString.lowercased(),
        ])
    }

    /// Tells TapCactus that a person found something wrong with an ad.
    public func complain(about ad: TapCactusAd, because reason: Complaint) async -> Bool {
        guard let app else { return false }
        if ad.isTest { return true }
        return await send("api/v1/app/complaint", ["app": app.uuidString.lowercased(), "ad": ad.id.uuidString.lowercased(), "reason": reason.rawValue]) != nil
    }

    public enum Complaint: String, Sendable, CaseIterable {
        case inappropriate, misleading, broken, irrelevant
        case tooOften = "too_frequent"
    }

    /// Where a tap leads. It names the showing, so that only a tap on an ad that was really shown counts.
    func address(of ad: TapCactusAd, showing: UUID) -> URL {
        guard var parts = URLComponents(url: ad.link, resolvingAgainstBaseURL: false) else { return ad.link }
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "v" } + [URLQueryItem(name: "v", value: showing.uuidString.lowercased())]
        return parts.url ?? ad.link
    }

    private func send(_ path: String, _ body: [String: Any]) async -> Data? {
        guard let sent = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = sent
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    /// The kind of phone, as an ad can be meant for one: nothing finer is sent.
    @MainActor static func system() -> String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #else
        "other"
        #endif
    }
}
