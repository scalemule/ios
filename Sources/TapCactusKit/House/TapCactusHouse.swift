#if os(iOS)
import SwiftUI
import Network
import UIKit

/// A publisher's own App Store promotion. There is no auction, billing, tracking
/// redirect, remote template, test inventory or fallback to a different campaign.
public struct TapCactusHouseAd: Decodable, Identifiable, Sendable {
    public let id, advertiser, title, message, image, explanation: String
    public let storeID: UInt64
    public let enabled: Bool
    public let hostBundleID: String

    public var destination: URL? {
        guard storeID > 0 else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(storeID)")
    }

    public func approved(for host: String, store: UInt64) -> Bool {
        enabled && host == hostBundleID && storeID == store && destination != nil &&
        [id, advertiser, title, message, image, explanation].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } && id.count <= 64 && title.count <= 45 && message.count <= 125
    }
}

@MainActor public struct TapCactusHousePresentation {
    public let ad: TapCactusHouseAd
    fileprivate let image: UIImage
    fileprivate let url: URL
}

/// Scoped to the app process. A prepared result can be consumed only once,
/// before the next screen is drawn. A slow, missing or offline result has no UI.
@MainActor public final class TapCactusHousePlacement {
    private let space: String
    private let limit: PlacementLimit
    private let window = PlacementWindow<TapCactusHousePresentation>()
    private var monitor: NWPathMonitor?
    private var expiry: Task<Void, Never>?
    private var opportunity: UUID?
    private var attempted = false

    public init(space: String) {
        self.space = space
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("TapCactusPlacementLimits", isDirectory: true)
        limit = PlacementLimit(directory: directory, scope: "house/" + space, testing: false)
    }

    public func prepare(_ ad: TapCactusHouseAd, allowedStoreID: UInt64, day: Int, bundle: Bundle = .main) {
        guard !attempted, !space.isEmpty, let host = bundle.bundleIdentifier,
              ad.approved(for: host, store: allowedStoreID),
              !hidden(ad), limit.available(String(day)), let url = ad.destination else { return }
        attempted = true
        let started = ContinuousClock.now
        let token = UUID()
        opportunity = token
        let path = NWPathMonitor()
        monitor = path
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            if self?.opportunity == token { self?.cancel() }
        }
        path.pathUpdateHandler = { [weak self] current in
            let online = current.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.opportunity == token else { return }
                self.stopMonitoring()
                guard online, let image = UIImage(named: ad.image, in: bundle, compatibleWith: nil) else { return }
                self.window.begin(day: String(day), budget: .milliseconds(600) - (ContinuousClock.now - started)) {
                    TapCactusHousePresentation(ad: ad, image: image, url: url)
                }
            }
        }
        path.start(queue: .main)
    }

    public func take(day: Int) -> TapCactusHousePresentation? {
        defer { cancel() }
        guard let ready = window.take(day: String(day)), !hidden(ready.ad),
              limit.reserve(String(day)) else { return nil }
        return ready
    }

    public func hide(_ ad: TapCactusHouseAd) {
        cancel()
        UserDefaults.standard.set(true, forKey: suppressionKey(ad))
    }
    public func hidden(_ ad: TapCactusHouseAd) -> Bool {
        UserDefaults.standard.bool(forKey: suppressionKey(ad))
    }
    private func suppressionKey(_ ad: TapCactusHouseAd) -> String {
        "tapcactus.house.hidden.\(space).\(ad.id)"
    }
    public func cancel() {
        stopMonitoring()
        window.cancel()
    }
    private func stopMonitoring() {
        opportunity = nil
        expiry?.cancel()
        expiry = nil
        monitor?.cancel()
        monitor = nil
    }
    deinit { monitor?.cancel(); expiry?.cancel() }
}

@MainActor public struct TapCactusHouseCard: View {
    let item: TapCactusHousePresentation
    let hide: () -> Void
    let report: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @State private var why = false
    @State private var unavailable = false

    public init(_ item: TapCactusHousePresentation, hide: @escaping () -> Void, report: @escaping () -> Void) {
        self.item = item
        self.hide = hide
        self.report = report
    }

    private var accent: Color {
        scheme == .dark ? Color(red: 0.57, green: 0.82, blue: 0.67) : Color(red: 0.10, green: 0.34, blue: 0.23)
    }
    private var creative: some View {
        Group {
            Image(uiImage: item.image).resizable().scaledToFit().frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 13)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.ad.title).font(.headline)
                Text(verbatim: item.ad.message).font(.subheadline)
                Text(verbatim: item.ad.advertiser).font(.caption).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Ad").font(.caption.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary))
                TapCactusMark().frame(width: 15, height: 17)
                Text("TapCactus").font(.caption.bold())
                Spacer(minLength: 0)
                Menu {
                    Button { why = true } label: { Label("Why this ad?", systemImage: "info.circle") }
                    Button(action: hide) { Label("Hide this ad", systemImage: "eye.slash") }
                    Button(action: report) { Label("Report this ad", systemImage: "flag") }
                } label: {
                    Image(systemName: "ellipsis").font(.body.bold()).frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("About this ad").accessibilityIdentifier("tc-menu")
            }
            if typeSize.isAccessibilitySize { VStack(alignment: .leading, spacing: 10) { creative } }
            else { HStack(spacing: 14) { creative } }
            Button {
                openURL(item.url) { opened in unavailable = !opened }
            } label: {
                HStack {
                    Text("View in App Store").font(.subheadline.weight(.semibold))
                    Image(systemName: "arrow.up.right").font(.caption.bold()).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(scheme == .dark ? Color.black : .white)
                .background(accent, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain).accessibilityIdentifier("tc-action")
            .accessibilityHint(Text("Opens \(item.ad.title) in the App Store")).padding(.top, 12)
            if unavailable { Text("The App Store couldn’t open. Try again later.").font(.footnote).padding(.top, 6) }
        }
        .padding(.horizontal, 14).padding(.bottom, 14).foregroundStyle(Color.primary)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .secondarySystemGroupedBackground)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.secondary.opacity(0.22)).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $why) {
            NavigationStack {
                Form {
                    Section("Advertiser") { Text(verbatim: item.ad.advertiser) }
                    Section("How this ad was chosen") { Text(verbatim: item.ad.explanation) }
                    Section("Your choices") {
                        Text("Only the App Store button opens the listing. You can hide this ad permanently on this device or report it from the ad menu.")
                    }
                }
                .navigationTitle("Why this ad?").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { why = false } } }
            }
        }
    }
}
#endif
