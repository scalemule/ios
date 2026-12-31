#if canImport(UIKit) && !os(watchOS)
import SwiftUI
import UIKit

/// One ad space. It asks for its own ad, once, and has no height until there is one.
///
/// A row of a `List` has a height of its own even with nothing in it. There, ask with
/// `TapCactus.ads(for:screen:)` and make the row only when there is an ad.
///
/// For several spaces on one screen, call `TapCactus.ads(for:screen:)` once
/// and draw each with `TapCactusAdCard`.
public struct TapCactusAdSlot: View {
    private let space: String
    private let screen: String
    private let ads: TapCactus
    @State private var ad: TapCactusAd?
    /// The space the ad was got for. It stays when the ad is hidden, so that no other takes its place.
    @State private var got: String?

    private var key: String { space + "\u{0}" + screen }

    public init(_ space: String, screen: String, from ads: TapCactus) {
        self.space = space
        self.screen = screen
        self.ads = ads
    }

    public var body: some View {
        // Never nothing at all: a view that draws nothing is never told that it appeared.
        ZStack {
            Color.clear.frame(height: 0)
            if let ad {
                // At its limit the space is free again and asks when it next comes into sight; hidden by the person, it stays empty.
                TapCactusAdCard(ad, from: ads, hide: { self.ad = nil }, enough: { (self.ad, got) = (nil, nil) })
            }
        }
        // It starts again each time the space comes back into sight.
        .task(id: key) {
            // An ad with a limit is asked for again: the day, or the count, may have moved on.
            guard got != key || ad?.limit != nil else { return }
            // The ad of another space goes at once. One with a limit stays until the answer is here.
            if got != key { ad = nil }
            let found = await ads.ads(for: [space], screen: screen)[space]
            guard !Task.isCancelled else { return }
            (ad, got) = (found, found == nil ? nil : key)
        }
    }
}

/// An ad drawn as a card: its label, the advertiser, a picture, words and a button.
///
/// Keep it in full sight: nothing of the app may lie over it. An ad under a
/// bar or a button of the app is counted as if it could be seen.
public struct TapCactusAdCard: View {
    private let ad: TapCactusAd
    private let ads: TapCactus
    private let hide: () -> Void
    private let enough: () -> Void

    /// - Parameters:
    ///   - hide: Called when the person chooses "Hide this ad". Take the card away.
    ///   - enough: Called instead of drawing an ad that this person has seen as often as they may today. Take
    ///     the card away; the person did not ask for it, so another ad may be asked for later. Left out, `hide` is called.
    public init(_ ad: TapCactusAd, from ads: TapCactus, hide: @escaping () -> Void, enough: (() -> Void)? = nil) {
        self.ad = ad
        self.ads = ads
        self.hide = hide
        self.enough = enough ?? hide
    }

    /// Another ad is another card: its own showing, and nobody has reported it yet.
    public var body: some View { Card(ad: ad, ads: ads, hide: hide, enough: enough).id(ad.id) }
}

private struct Card: View {
    let ad: TapCactusAd
    let ads: TapCactus
    let hide: () -> Void
    let enough: () -> Void
    @State private var showing = UUID()
    @State private var complaint: Said?
    @State private var showingDetails = false
    @State private var began = false
    @State private var place = Place()
    @Environment(\.openURL) private var openURL

    private enum Said { case sent, failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(ad.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.6)))
                if let logo = ad.logo {
                    Picture(url: logo.url, ads: ads)
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .accessibilityHidden(true)
                }
                Text(ad.advertiser).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                menu
            }
            if let video = ad.video, let picture = ad.picture {
                // Playback controls never count as a visit.
                AdVideo(video: video, picture: picture, ads: ads) { event in
                    Task { await ads.report(event, of: ad, showing: showing) }
                }
            }
            Button(action: open) { content }
                .buttonStyle(.plain)
                .accessibilityLabel(spoken)
                .accessibilityHint(ad.store == nil ? "Opens outside this app" : "Opens the App Store")
                .accessibilityAddTraits(.isLink)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(uiColor: .separator)))
        .sheet(isPresented: $showingDetails) { AdDetails(ad: ad) }
        .background(Watcher(key: ad.id, place: place) { event in
            if event == .shown, ads.isEnough(of: ad) { return enough() }
            let showing = showing
            Task { await ads.report(event, of: ad, showing: showing) }
        })
        .onAppear {
            guard !began else { return }
            began = true
            if ads.isEnough(of: ad) { enough() }
        }
    }

    private func open() {
        guard !ad.isTest, !ads.isTesting else { return }
        let address = ads.address(of: ad, showing: showing)
        switch ad.store.map({ StoreSheet.show($0, above: place, failed: { openURL(address) }) }) ?? .unavailable {
        // The link is not opened, so the tap is said to where it leads.
        case .opened: Task { await ads.tapped(address) }
        case .alreadyOpen: break
        case .unavailable: openURL(address)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if ad.video == nil, let picture = ad.picture {
                // At most as tall as it is wide: a taller photo is cut, so the words stay in sight.
                Picture(url: picture.url, ads: ads)
                    .aspectRatio(max(1, CGFloat(picture.width) / CGFloat(picture.height)), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
            }
            Text(ad.headline).font(.headline)
            if !ad.text.isEmpty { Text(ad.text).font(.subheadline).foregroundStyle(.secondary) }
            if !ad.button.isEmpty {
                Text(ad.button).font(.subheadline.weight(.semibold)).foregroundStyle(.tint).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var menu: some View {
        Menu {
            Section(ad.about.isEmpty ? "Ad by \(ad.advertiser), through TapCactus" : ad.about) {
                Button("Why this ad?") { showingDetails = true }
                Button("Hide this ad", action: hide)
            }
            if complaint == .sent {
                Text("Thank you. We will look at it.")
            } else {
                if complaint == .failed { Text("Your report was not sent. Please try again.") }
                Menu("Report this ad") {
                    ForEach([(TapCactus.Complaint.inappropriate, "Inappropriate content or age rating"), (.misleading, "It is misleading"), (.broken, "It does not work"), (.tooOften, "I see it too often")], id: \.0) { reason, words in
                        Button(words) { Task { complaint = await ads.complain(about: ad, because: reason) ? .sent : .failed } }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.footnote).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .foregroundStyle(.secondary)
        // As large as a finger, without a taller first line.
        .padding(.vertical, -9)
        .accessibilityLabel("About this ad")
    }

    private var spoken: String {
        [ad.label, ad.advertiser, ad.headline, ad.text, ad.button].filter { !$0.isEmpty }.map { $0.last.map { ".!?…".contains($0) } == true ? $0 : $0 + "." }.joined(separator: " ")
    }
}

// The explanation belongs to this impression. It never opens a destination,
// requests another ad or records a click.
struct AdDetails: View {
    let ad: TapCactusAd
    @Environment(\.dismiss) private var dismiss

    private var device: String {
        switch ad.context.system {
        case "ipad": return "iPad"
        case "iphone": return "iPhone"
        default: return "Other"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Advertiser") {
                    Text(verbatim: ad.advertiser).font(.headline)
                    if !ad.about.isEmpty { Text(verbatim: ad.about) }
                    if ad.isTest { Text("This is a test ad.") }
                }
                Section("How this ad was selected") {
                    Text("TapCactus matches ads to the app, available ad spaces and device type. This request included the following information.")
                    LabeledContent("App", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                                   ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "This app")
                    LabeledContent("Screen", value: ad.context.screen)
                    LabeledContent("Ad space", value: ad.space)
                    if ad.context.spaces.count > 1 {
                        LabeledContent("Other spaces requested", value: ad.context.spaces.filter { $0 != ad.space }.joined(separator: ", "))
                    }
                    LabeledContent("Device type", value: device)
                }
                if !ad.isTest && (ad.limit != nil || ad.context.excludedAds > 0) {
                    Section("Daily limits") {
                        if let limit = ad.limit {
                            LabeledContent("Daily limit for this ad", value: String(limit.aDay))
                        }
                        if ad.context.excludedAds > 0 {
                            Text("This device sent the IDs of ads that reached their daily limit so TapCactus could skip them.")
                            LabeledContent("Ads excluded", value: String(ad.context.excludedAds))
                        }
                    }
                }
            }
            .navigationTitle("Why this ad?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// A picture of an ad. The system's own view for this keeps its pictures on the phone; this one does not.
struct Picture: View {
    let url: URL
    let ads: TapCactus
    @State private var image: UIImage?

    var body: some View {
        Color(uiColor: .tertiarySystemFill)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .task(id: url) {
                guard image == nil, let data = await ads.picture(url) else { return }
                image = await UIImage(data: data)?.byPreparingForDisplay()
            }
    }
}

/// Looks, a few times a second, how much of the card is on the screen.
struct Watcher: UIViewRepresentable {
    let key: UUID
    let place: Place
    let report: (TapCactus.Event) -> Void

    func makeUIView(context: Context) -> WatchingView {
        let view = WatchingView(report: report)
        place.view = view
        return view
    }
    func updateUIView(_ view: WatchingView, context: Context) { view.report = report }
    static func dismantleUIView(_ view: WatchingView, coordinator: ()) { view.stop() }
}

/// A view that knows how much of it a person can see.
class SightView: UIView {
    /// The part of it that can be seen: inside the window and inside
    /// every view that cuts off what is in it. Nothing while the app is not in front.
    func onScreen() -> Double {
        guard let window, window.windowScene?.activationState == .foregroundActive, window.bounds.width > 0 else { return 0 }
        var clips = [window.bounds]
        var view: UIView? = self
        while let current = view, current !== window {
            if current.isHidden || current.alpha < 0.01 { return 0 }
            if current !== self, current.clipsToBounds { clips.append(current.convert(current.bounds, to: window)) }
            view = current.superview
        }
        // A sheet or a full screen above this one covers it.
        if let top = window.rootViewController?.topmost, let own = owner, own.isBelow(top) { return 0 }
        return visibleShare(of: convert(bounds, to: window), through: clips)
    }

    private var owner: UIViewController? {
        var next: UIResponder? = self
        while let current = next {
            if let controller = current as? UIViewController { return controller }
            next = current.next
        }
        return nil
    }
}

final class WatchingView: SightView {
    var report: (TapCactus.Event) -> Void
    private var clock = ViewClock()
    private var shown = false
    private var timer: Timer?

    init(report: @escaping (TapCactus.Event) -> Void) {
        self.report = report
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        window == nil ? stop() : start()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func start() {
        guard timer == nil, !clock.seen else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        // While a finger scrolls, too.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        let share = onScreen()
        if share > 0, !shown {
            shown = true
            report(.shown)
        }
        if clock.look(share: share, at: ProcessInfo.processInfo.systemUptime) {
            report(.viewed)
            stop()
        }
    }
}

extension UIViewController {
    var topmost: UIViewController { presentedViewController.map { $0.isBeingDismissed ? self : $0.topmost } ?? self }

    /// Whether `top` was presented over this controller, or over one that holds it.
    func isBelow(_ top: UIViewController) -> Bool {
        var next: UIViewController? = self
        while let current = next {
            if current === top { return false }
            next = current.parent
        }
        return true
    }
}
#endif
