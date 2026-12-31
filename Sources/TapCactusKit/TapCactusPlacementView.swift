#if os(iOS)
import SwiftUI
import UIKit

/// The two-color TapCactus mark. It stays crisp at text and display sizes.
public struct TapCactusMark: View {
    public init() {}
    public var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 48, y: size.height / 52)
            let green = Color(red: 25/255, green: 149/255, blue: 100/255)
            var p = Path()
            p.move(to: CGPoint(x: 17, y: 51))
            p.addLine(to: .init(x: 17, y: 32))
            p.addLine(to: .init(x: 8, y: 32))
            p.addQuadCurve(to: .init(x: 0, y: 24), control: .init(x: 0, y: 32))
            p.addLine(to: .init(x: 0, y: 15))
            p.addArc(center: .init(x: 4.9, y: 15), radius: 4.9, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            p.addLine(to: .init(x: 9.8, y: 20))
            p.addQuadCurve(to: .init(x: 12.8, y: 23), control: .init(x: 9.8, y: 23))
            p.addLine(to: .init(x: 17, y: 23))
            p.addLine(to: .init(x: 17, y: 7))
            p.addArc(center: .init(x: 23.9, y: 7), radius: 6.9, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            p.addLine(to: .init(x: 30.8, y: 29))
            p.addLine(to: .init(x: 35.2, y: 29))
            p.addQuadCurve(to: .init(x: 38.2, y: 26), control: .init(x: 38.2, y: 29))
            p.addLine(to: .init(x: 38.2, y: 21))
            p.addArc(center: .init(x: 43.1, y: 21), radius: 4.9, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            p.addLine(to: .init(x: 48, y: 30))
            p.addQuadCurve(to: .init(x: 40, y: 38), control: .init(x: 48, y: 38))
            p.addLine(to: .init(x: 30.8, y: 38))
            p.addLine(to: .init(x: 30.8, y: 51))
            p.closeSubpath()
            context.fill(p, with: .color(green))
            context.stroke(Path { path in
                path.move(to: .init(x: 22, y: 10))
                path.addLine(to: .init(x: 22, y: 45))
            }, with: .color(Color(red: 130/255, green: 223/255, blue: 180/255)), style: .init(lineWidth: 2.4, lineCap: .round))
        }.aspectRatio(48/52, contentMode: .fit).accessibilityHidden(true)
    }
}

@MainActor public struct TapCactusPlacementView: View {
    private let item: TapCactusPresentation
    private let hide: () -> Void
    private let previewAction: () -> Void
    private let reportFailed: (TapCactus.Complaint) -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var scale
    @Environment(\.colorScheme) private var scheme
    @State private var place = Place()
    @State private var why = false
    @State private var reporting = false
    @State private var removed = false
    @State private var wantsVideo = false
    @State private var playback = AdVideo.Playback.waiting

    public init(_ item: TapCactusPresentation, onHide: @escaping () -> Void,
                onReportFailure: @escaping (TapCactus.Complaint) -> Void,
                onPreviewAction: @escaping () -> Void) {
        self.item = item
        self.hide = onHide
        self.previewAction = onPreviewAction
        self.reportFailed = onReportFailure
    }

    private var compact: Bool { item.format == .compact || item.format == .banner }
    private var secondaryInk: Color { scheme == .dark ? Color(white: 0.78) : Color(white: 0.35) }
    private var moss: Color { scheme == .dark ? Color(red: 0.57, green: 0.82, blue: 0.67) : Color(red: 0.10, green: 0.34, blue: 0.23) }

    public var body: some View {
        if !removed {
            VStack(alignment: .leading, spacing: 0) {
                header
                switch item.format {
                case .compact: copy
                case .banner: banner
                case .illustrated: illustrated
                case .app: appListing
                case .rectangle: rectangle
                case .feed, .offer, .video: feature
                }
                if item.format != .banner || scale.isAccessibilitySize { action }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, compact ? 0 : 14)
            .padding(.bottom, compact ? 4 : 14)
            .foregroundStyle(Color.primary)
            .background {
                if compact { VStack { Divider(); Spacer(); Divider() } }
                else {
                    RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .secondarySystemGroupedBackground))
                    RoundedRectangle(cornerRadius: 18).strokeBorder(Color.secondary.opacity(0.22))
                }
            }
            .background {
                if !item.proof {
                    Watcher(key: item.id, place: place) { event in
                        guard !removed else { return }
                        item.report(event)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tc-\(item.format.rawValue)")
            .sheet(isPresented: $why) { details }
            .confirmationDialog("Report this ad", isPresented: $reporting, titleVisibility: .visible) {
                Button("Inappropriate for this age") { report(.inappropriate) }
                Button("Misleading") { report(.misleading) }
                Button("Broken link") { report(.broken) }
                Button("Shown too often") { report(.tooOften) }
                Button("Cancel", role: .cancel) {}
            } message: {
                if item.proof { Text("This preview hides the ad without sending a report.") }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(verbatim: item.delivery?.1.label ?? "Ad").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary))
            TapCactusMark().frame(width: 15, height: 17)
            Text("TapCactus").font(.caption.bold())
            if item.proof { Text("Preview").font(.caption2).foregroundStyle(secondaryInk) }
            Spacer(minLength: 0)
            Menu {
                Button("Why this ad?", systemImage: "info.circle") { why = true }
                Button("Hide this ad", systemImage: "eye.slash") { remove() }
                Button("Report this ad", systemImage: "flag") { reporting = true }
            } label: {
                Image(systemName: "ellipsis").font(.body.bold()).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("About this ad").accessibilityIdentifier("tc-menu")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func remove() {
        removed = true
        wantsVideo = false
        hide()
    }

    private func report(_ reason: TapCactus.Complaint) {
        remove()
        guard let (client, ad) = item.delivery, !item.proof else { return }
        Task { if !(await client.complain(about: ad, because: reason)) { reportFailed(reason) } }
    }

    @ViewBuilder private var details: some View {
        if let (_, ad) = item.delivery { AdDetails(ad: ad) }
        else {
            NavigationStack {
                Form {
                    Section("Advertiser") { Text(verbatim: item.advertiser) }
                    Section("How this ad was selected") {
                        Text("This is a local design preview. The app chose this example from its bundled artwork. No profile, location or browsing activity was used.")
                        Text("No ad requests, impression reports, clicks or complaints leave this preview.")
                    }
                }.navigationTitle("Why this ad?").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { why = false } } }
            }
        }
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.title).font(.headline)
            if !item.detail.isEmpty { Text(verbatim: item.detail).font(.subheadline).foregroundStyle(secondaryInk) }
            if item.advertiser != item.title { Text(verbatim: item.advertiser).font(.caption).foregroundStyle(secondaryInk) }
            if let live = item.delivery?.1, !live.about.isEmpty {
                Text(verbatim: live.about).font(.caption).foregroundStyle(secondaryInk)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var action: some View {
        Button {
            if item.proof { previewAction() }
            else { item.visit(place: place) { url in openURL(url) } }
        } label: {
            HStack(spacing: 7) {
                Text(verbatim: item.action).font(.subheadline.weight(.semibold))
                Image(systemName: "arrow.up.right").font(.caption.bold()).accessibilityHidden(true)
            }
            .padding(.horizontal, compact ? 0 : 10)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: 44)
            .foregroundStyle(compact ? moss : (scheme == .dark ? Color.black : .white))
            .background(compact ? Color.clear : moss, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("tc-action")
            .padding(.top, compact ? 0 : 12)
    }

    @ViewBuilder private var banner: some View {
        if scale.isAccessibilitySize { copy }
        else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { copy.fixedSize(); Spacer(minLength: 0); action.fixedSize(horizontal: true, vertical: false) }
                VStack(alignment: .leading) { copy; action }
            }
        }
    }

    private func picture(_ image: UIImage, size: CGFloat) -> some View {
        Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.19)).accessibilityHidden(true)
    }

    @ViewBuilder private var illustrated: some View {
        if let art = item.art {
            if scale.isAccessibilitySize { picture(art, size: 86); copy }
            else { HStack(spacing: 14) { picture(art, size: 82); copy } }
        }
    }

    @ViewBuilder private var appListing: some View {
        HStack(spacing: 12) {
            if let image = item.logo { picture(image, size: 58) }
            copy
        }
        if !item.gallery.isEmpty {
            HStack(spacing: 7) {
                ForEach(item.gallery.indices, id: \.self) { index in
                    Image(uiImage: item.gallery[index]).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
                }
            }.padding(.top, 14)
        } else if let image = item.art {
            Image(uiImage: image).resizable().scaledToFit().padding(.top, 12).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var rectangle: some View {
        if let image = item.art {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 300, maxHeight: 250)
                .frame(maxWidth: .infinity).background(moss.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
        }
        copy.padding(.top, 12)
    }

    @ViewBuilder private var feature: some View {
        if let art = item.art {
            if let url = item.movie {
                ZStack {
                    PlayerSurface(url: url, wanted: wantsVideo) { status in
                        playback = status
                        if status == .ended || status == .failed { wantsVideo = false }
                    }
                    if playback != .playing {
                        Image(uiImage: art).resizable().scaledToFit().accessibilityHidden(true)
                    }
                    if playback != .failed {
                        Button { wantsVideo.toggle() } label: {
                            let symbol = wantsVideo ? "pause.fill" : playback == .ended ? "arrow.counterclockwise" : "play.fill"
                            Image(systemName: symbol).font(.title3.bold()).foregroundStyle(.white)
                                .frame(width: 52, height: 52).background(.black.opacity(0.72), in: Circle())
                        }.buttonStyle(.plain).accessibilityLabel(wantsVideo ? "Pause video" : "Play video")
                            .accessibilityIdentifier("tc-play")
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: wantsVideo ? .bottomTrailing : .center)
                            .padding(12)
                    }
                }
                .aspectRatio(item.mediaAspect, contentMode: .fit)
                .frame(maxHeight: 385).frame(maxWidth: .infinity).background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Image(uiImage: art).resizable().scaledToFit().frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityHidden(true)
            }
        }
        copy.padding(.top, 13)
    }
}
#endif
