#if os(iOS)
import SwiftUI
import UIKit
import ImageIO

/// The host app decides the allowed layout. A response cannot promote itself to an overlay.
public enum TapCactusFormat: String, CaseIterable, Sendable {
    case compact, illustrated, feed, rectangle, banner, app, offer, video
}

/// An immutable, fully prepared placement. A local proof has no network client,
/// click URL, reporting identifiers, tracking parameters or StoreKit data.
@MainActor public final class TapCactusPresentation: Identifiable {
    public let id = UUID()
    public let format: TapCactusFormat
    let advertiser: String
    let title: String
    let detail: String
    let action: String
    let art: UIImage?
    let logo: UIImage?
    let gallery: [UIImage]
    let movie: URL?
    let mediaAspect: CGFloat
    let delivery: (TapCactus, TapCactusAd)?
    var proof: Bool { delivery?.1.isTest ?? true }
    var localDisplay: TapCactusSession.Display?
    private var reported = Set<String>()
    private var opened = false

    private init(format: TapCactusFormat, advertiser: String, title: String, detail: String,
                 action: String, art: UIImage?, logo: UIImage?, gallery: [UIImage], movie: URL?,
                 aspect: CGFloat, delivery: (TapCactus, TapCactusAd)?) {
        self.format = format
        self.advertiser = advertiser
        self.title = title
        self.detail = detail
        self.action = action
        self.art = art
        self.logo = logo
        self.gallery = gallery
        self.movie = movie
        self.mediaAspect = aspect
        self.delivery = delivery
    }

    /// Offline inspection of the very same UI. Only a local movie can play.
    public static func preview(format: TapCactusFormat, advertiser: String, title: String,
                               detail: String, action: String, artwork: UIImage? = nil,
                               icon: UIImage? = nil, screenshots: [UIImage] = [],
                               movie: URL? = nil) -> TapCactusPresentation? {
        guard !advertiser.isEmpty, !title.isEmpty, !action.isEmpty,
              movie == nil || movie?.isFileURL == true,
              complete(format, art: artwork, icon: icon, video: movie) else { return nil }
        return .init(format: format, advertiser: advertiser, title: title, detail: detail,
                     action: action, art: artwork, logo: icon, gallery: Array(screenshots.prefix(3)),
                     movie: movie, aspect: (artwork?.size.width ?? 1) / max(1, artwork?.size.height ?? 1),
                     delivery: nil)
    }

    private static func complete(_ format: TapCactusFormat, art: UIImage?, icon: UIImage?, video: URL?) -> Bool {
        switch format {
        case .compact, .banner: return true
        case .app: return icon != nil
        case .video: return art != nil && video != nil
        case .feed, .illustrated, .rectangle, .offer: return art != nil
        }
    }

    static func prepare(_ requested: TapCactusFormat?, ads: TapCactus,
                        space: String, screen: String, renewing: TapCactusPresentation? = nil) async -> TapCactusPresentation? {
        let current = renewing?.delivery?.1
        guard let ad = await ads.request([space], screen: screen, renewing: current)[space], !Task.isCancelled,
              !ad.button.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ads.permitted(), (requested == nil || (ad.video != nil) == (requested == .video)) else { return nil }
        if requested == nil, let renewing, let (client, previous) = renewing.delivery,
           client.accounting == ads.accounting, (client.contextual != nil) == (ads.contextual != nil),
           client.permitted(), previous.continues(ad) { return renewing }
        guard !ads.isEnough(of: ad) else { return nil }
        let format = requested ?? (ad.video != nil ? .video : (ad.picture == nil ? .compact : .illustrated))
        // A text-only layout may not silently drop an advertiser's required illustration.
        if (format == .compact || format == .banner) && ad.picture != nil { return nil }
        async let picture = decode(ad.picture, client: ads, size: 1280)
        async let logo = decode(ad.logo, client: ads, size: 192)
        let (art, icon) = await (picture, logo)
        guard !Task.isCancelled, ads.permitted(), ad.picture == nil || art != nil, ad.logo == nil || icon != nil,
              complete(format, art: art, icon: icon, video: ad.video?.url) else { return nil }
        let ratio = ad.video.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1
        guard (0.4...3).contains(ratio) else { return nil }
        return .init(format: format, advertiser: ad.advertiser, title: ad.headline, detail: ad.text,
                     action: ad.button, art: art, logo: icon, gallery: [], movie: ad.video?.url,
                     aspect: ratio, delivery: (ads, ad))
    }

    private nonisolated static func decode(_ picture: TapCactusAd.Picture?, client: TapCactus, size: Int) async -> UIImage? {
        guard let picture, !Task.isCancelled, let data = await client.picture(picture.url),
              !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func report(_ event: TapCactus.Event) {
        guard let (client, ad) = delivery, !proof else { return }
        let name = event.rawValue
        guard reported.insert(name).inserted else { return }
        localDisplay?.record(name)
        guard client.permitted() else { return }
        Task { await client.report(event, of: ad, showing: id) }
    }

    func visit(place: Place, open: @escaping (URL) -> Void) {
        guard !opened, let (client, ad) = delivery, !proof else { return }
        report(.shown)
        localDisplay?.record("tap")
        guard client.permitted() else { return }
        opened = true
        let url = client.address(of: ad, showing: id)
        // A contextual invitation must not enter the attributed StoreKit path.
        let store = client.contextual == nil ? ad.store : nil
        switch store.map({ StoreSheet.show($0, above: place, failed: { if client.permitted() { open(url) } }) }) ?? .unavailable {
        case .opened: Task { await client.tapped(url) }
        case .alreadyOpen: opened = false
        case .unavailable: open(url)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.opened = false
        }
    }
}

/// Own this at the app/session level. Prepare during an existing pause, then consume
/// exactly once before rendering. No fallbacks or refresh while a reader is scrolling.
@MainActor public final class TapCactusPlacement {
    private let client: TapCactus?
    private let window = PlacementWindow<TapCactusPresentation>()
    private let limit: PlacementLimit
    private let space: String
    private let screen: String
    private var attempted = false

    public init(client: TapCactus, space: String, screen: String) {
        self.client = client
        self.space = space
        self.screen = screen
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("TapCactusPlacementLimits", isDirectory: true)
        limit = PlacementLimit(directory: root, scope: (client.publisherScope ?? "") + "/" + space, testing: client.isTesting)
    }

    /// An isolated, offline proof shares the preparation and consumption rules.
    public init(previewSpace: String) {
        client = nil
        space = previewSpace
        screen = "preview"
        limit = PlacementLimit(directory: nil, scope: previewSpace, testing: true)
    }

    public func prepare(_ format: TapCactusFormat, budget: Duration = .milliseconds(600)) {
        guard let client, client.publisherScope != nil, let day = eligible() else { return }
        window.begin(day: day, budget: budget) { [space, screen] in
            await TapCactusPresentation.prepare(format, ads: client, space: space, screen: screen)
        }
    }

    public func preparePreview(budget: Duration = .milliseconds(600),
                               _ make: @escaping @MainActor () async -> TapCactusPresentation?) {
        guard client == nil, let day = eligible() else { return }
        window.begin(day: day, budget: budget) {
            guard let result = await make(), result.delivery == nil else { return nil }
            return result
        }
    }

    private func eligible() -> String? {
        let day = SeenToday.day()
        guard !attempted, limit.available(day) else { return nil }
        attempted = true
        return day
    }

    public func take() -> TapCactusPresentation? {
        let day = SeenToday.day()
        guard let ready = window.take(day: day) else { return nil }
        if let (client, ad) = ready.delivery, !client.permitted() || client.isEnough(of: ad) { return nil }
        guard limit.reserve(day) else { return nil }
        return ready
    }

    public func cancel() { window.cancel() }
}
#endif
