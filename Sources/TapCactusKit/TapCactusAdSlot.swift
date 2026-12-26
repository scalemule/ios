#if canImport(UIKit) && !os(watchOS)
import SwiftUI
import UIKit

/// One ad space. It asks for its own ad and takes no room until there is one.
///
/// For several spaces on one screen, call `TapCactus.ads(for:screen:)` once
/// and draw each with `TapCactusAdCard`.
public struct TapCactusAdSlot: View {
    private let space: String
    private let screen: String
    private let ads: TapCactus
    @State private var ad: TapCactusAd?

    public init(_ space: String, screen: String, from ads: TapCactus) {
        self.space = space
        self.screen = screen
        self.ads = ads
    }

    public var body: some View {
        // Never nothing at all: a view that draws nothing is never told that it appeared.
        ZStack {
            Color.clear.frame(height: 0)
            if let ad { TapCactusAdCard(ad, from: ads) { self.ad = nil } }
        }
        .task(id: space + "\u{0}" + screen) { ad = await ads.ads(for: [space], screen: screen)[space] }
    }
}

/// An ad drawn as a card: its label, the advertiser, a picture, words and a button.
public struct TapCactusAdCard: View {
    private let ad: TapCactusAd
    private let ads: TapCactus
    private let hide: () -> Void
    /// This showing of the ad. A card drawn anew for another ad has another.
    @State private var showing = UUID()
    @State private var complained = false
    @Environment(\.openURL) private var openURL

    /// - Parameter hide: Called when the person chooses "Hide this ad". Take the card away.
    public init(_ ad: TapCactusAd, from ads: TapCactus, hide: @escaping () -> Void) {
        self.ad = ad
        self.ads = ads
        self.hide = hide
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(ad.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.6)))
                Text(ad.advertiser).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                menu
            }
            Button { openURL(ads.address(of: ad, showing: showing)) } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(spoken)
                .accessibilityHint("Opens outside this app")
                .accessibilityAddTraits(.isLink)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(uiColor: .separator)))
        .background(Watcher(key: ad.id) { event in
            let showing = showing
            Task { await ads.report(event, of: ad, showing: showing) }
        })
        .id(ad.id)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let picture = ad.picture {
                AsyncImage(url: picture.url) { $0.resizable().scaledToFill() } placeholder: { Color(uiColor: .tertiarySystemFill) }
                    .aspectRatio(CGFloat(picture.width) / CGFloat(picture.height), contentMode: .fit)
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
                Button("Hide this ad", action: hide)
            }
            if complained {
                Text("Thank you. We will look at it.")
            } else {
                Menu("Report this ad") {
                    ForEach([(TapCactus.Complaint.inappropriate, "It is offensive"), (.misleading, "It is misleading"), (.broken, "It does not work"), (.tooOften, "I see it too often")], id: \.0) { reason, words in
                        Button(words) { Task { complained = await ads.complain(about: ad, because: reason) } }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.footnote).frame(width: 44, height: 28).contentShape(Rectangle())
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("About this ad")
    }

    private var spoken: String {
        [ad.label, ad.advertiser, ad.headline, ad.text, ad.button].filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

/// Looks, a few times a second, how much of the card is on the screen.
private struct Watcher: UIViewRepresentable {
    let key: UUID
    let report: (TapCactus.Event) -> Void

    func makeUIView(context: Context) -> WatchingView { WatchingView(report: report) }
    func updateUIView(_ view: WatchingView, context: Context) { view.report = report }
    static func dismantleUIView(_ view: WatchingView, coordinator: ()) { view.stop() }
}

final class WatchingView: UIView {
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

    /// The part of the card that can be seen: inside the window and inside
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

private extension UIViewController {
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
