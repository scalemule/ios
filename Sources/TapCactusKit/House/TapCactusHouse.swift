#if os(iOS)
import SwiftUI
import UIKit

public struct TapCactusHouseAd: Decodable, Identifiable, Equatable, Sendable {
    public let id, creative, advertiser, title, message, image, explanation: String
    public let storeID: UInt64
    public var destination: URL? {
        guard storeID > 0 else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(storeID)")
    }

    func approved(hosts: Set<String>) -> Bool {
        guard destination != nil, let url = URLComponents(string: image), url.scheme == "https",
              let host = url.host, hosts.contains(host), url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil, image.count <= 512 else { return false }
        return [id, creative].allSatisfy { !$0.isEmpty && $0.count <= 64 &&
            $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
        } && [advertiser, title, message, explanation].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            $0.rangeOfCharacter(from: .controlCharacters) == nil
        } && advertiser.count <= 60 && title.count <= 45 && message.count <= 125 && explanation.count <= 500
    }
}

@MainActor public final class TapCactusHousePresentation {
    public let ad: TapCactusHouseAd
    fileprivate let image: UIImage
    fileprivate let url: URL
    fileprivate let id = UUID()
    fileprivate let place = Place()
    private let event: (String) -> Void
    private var sent = Set<String>()
    init(ad: TapCactusHouseAd, image: UIImage, url: URL, event: @escaping (String) -> Void) {
        self.ad = ad
        self.image = image
        self.url = url
        self.event = event
    }
    func record(_ name: String) {
        if name == "viewed" || name == "tap" { record("shown") }
        if sent.insert(name).inserted { event(name) }
    }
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
                item.record("tap")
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
        .background(Watcher(key: item.id, place: item.place) { item.record($0.rawValue) })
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
