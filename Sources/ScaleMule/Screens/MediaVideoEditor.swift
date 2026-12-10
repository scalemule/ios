#if os(iOS)
import SwiftUI
import AVFoundation
import CoreImage
import ScaleMuleVideos
import ScaleMuleMediaEditing

@available(iOS 17, *)
public struct MediaVideoEditor<Accessory: View, Policy: View>: View {
    @Environment(\.socialScreenStyle) private var style
    private let accessory: () -> Accessory
    private let policy: () -> Policy
    private let ownsClipFiles: Bool
    private let allowsTitle: Bool
    private let savesToDraft: Bool
    private let captionLimit: Int
    private let maxSeconds: Double
    private let availableLooks: [PhotoLook]
    private let onCancel: () -> Void
    private let onShare: (VideoEdit, String, String) -> Void
    @State private var edit: VideoEdit
    // Editor changes replace composition items. The feed's retained-frame output
    // is for steady playback, where the loop keeps the same source.
    @State private var looping = LoopingPlayer(keepsLastFrame: false)
    @State private var previewRevision = 0
    @State private var onScreen = false
    @State private var totalSeconds: Double = 0
    @State private var frames: [UIImage] = []
    @State private var clipThumbnails: [URL: UIImage] = [:]
    @State private var lookThumbnails: [PhotoLook: UIImage] = [:]
    @State private var mode: Mode = .trim
    @State private var title = ""
    @State private var caption = ""
    @FocusState private var captionFocused: Bool
    @State private var removedClips: [URL] = []

    private enum Mode: String, CaseIterable {
        case trim = "Trim"
        case looks = "Looks"
    }

    public init(edit: VideoEdit, allowsTitle: Bool = false, captionLimit: Int = 150, savesToDraft: Bool = false, maxSeconds: Double = 60,
                ownsClipFiles: Bool = false, looks: [PhotoLook] = PhotoLook.allCases, onCancel: @escaping () -> Void,
                @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
                @ViewBuilder policy: @escaping () -> Policy = { EmptyView() },
                onShare: @escaping (VideoEdit, String, String) -> Void) {
        _edit = State(initialValue: edit)
        self.ownsClipFiles = ownsClipFiles
        self.allowsTitle = allowsTitle
        self.savesToDraft = savesToDraft
        self.captionLimit = max(0, captionLimit)
        self.maxSeconds = max(0.5, maxSeconds)
        self.availableLooks = [.original] + looks.filter { $0 != .original }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        self.onCancel = onCancel
        self.accessory = accessory
        self.policy = policy
        self.onShare = onShare
    }
    private var trimEnd: Double { min(edit.trimEnd ?? totalSeconds, totalSeconds) }
    private var selectedSeconds: Double { max(0, min(trimEnd - edit.trimStart, maxSeconds)) }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: looping.player, gravity: .resizeAspect)
                .ignoresSafeArea()
                .onTapGesture { captionFocused = false }

            VStack(spacing: 12) {
                topBar
                Spacer()
                if allowsTitle { TextField("Title (optional)", text: $title).onChange(of: title) { _, value in title = String(value.prefix(120)) }
                }
                if captionLimit > 0 {
                    TextField("Add a caption…", text: $caption, axis: .vertical)
                        .lineLimit(1...3)
                        .focused($captionFocused)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .screenMaterial(in: .rect(cornerRadius: 18))
                        .onChange(of: caption) { _, text in
                            if text.count > captionLimit { caption = String(text.prefix(captionLimit)) }
                        }
                        .padding(.horizontal, 16)
                }
                if !captionFocused {
                    policy().padding(.horizontal, 16)
                    panel
                }
                bottomBar
            }
        }
        .task { onScreen = true; await load() }
        .onChange(of: edit.look) { _, _ in Task { await refreshPreview() } }
        .onChange(of: edit.muted) { _, _ in Task { await refreshPreview() } }
        .onDisappear { onScreen = false; previewRevision += 1; looping.stop() }
        .animation(.snappy(duration: 0.2), value: captionFocused)
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(spacing: 10) {
            circleButton(symbol: "xmark", label: "Discard video") { onCancel() }
            Spacer()
            accessory()
            circleButton(symbol: edit.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                         label: edit.muted ? "Sound off" : "Sound on") {
                edit.muted.toggle()
            }
            .accessibilityIdentifier("videoSound")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Text(clock(selectedSeconds))
                .font(.headline.monospacedDigit())
                .foregroundColor(.white)
                .frame(height: 54)
                .padding(.horizontal, 18)
                .screenMaterial(in: .capsule)
            Button {
                captionFocused = false
                looping.stop()
                var finished = edit
                finished.trimEnd = trimEnd
                if ownsClipFiles {
                    for clip in removedClips { try? FileManager.default.removeItem(at: clip) }
                }
                onShare(finished, title.trimmingCharacters(in: .whitespacesAndNewlines), caption.trimmingCharacters(in: .whitespacesAndNewlines))
            } label: {
                Label(savesToDraft ? "Save changes" : "Share", systemImage: savesToDraft ? "checkmark" : "paperplane.fill")
                    .font(.headline)
                    .foregroundColor(style.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(style.accent, in: Capsule())
            }
            .disabled(selectedSeconds < 0.5)
            .accessibilityIdentifier("shareVideo")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var panel: some View {
        VStack(spacing: 10) {
            Picker("Edit", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)

            switch mode {
            case .trim:
                if edit.clips.count > 1 { clipsRow }
                TrimStrip(
                    frames: frames,
                    total: totalSeconds,
                    start: Binding(get: { edit.trimStart }, set: { edit.trimStart = $0 }),
                    end: Binding(get: { trimEnd }, set: { edit.trimEnd = $0 }),
                    maxLength: maxSeconds,
                    onCommit: { Task { await refreshPreview() } }
                )
                .frame(height: 56)
            case .looks:
                looksRow
            }
        }
        .padding(.horizontal, 16)
    }

    private var clipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(edit.clips.enumerated()), id: \.element) { index, clip in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let thumb = clipThumbnails[clip] {
                                Image(uiImage: thumb).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Color.white.opacity(0.15)
                            }
                        }
                        .frame(width: 48, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        Button {
                            remove(clip)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Remove clip \(index + 1)")
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private var looksRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(availableLooks) { look in
                    Button {
                        edit.look = look
                    } label: {
                        VStack(spacing: 4) {
                            Group {
                                if let thumb = lookThumbnails[look] {
                                    Image(uiImage: thumb).resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Color.white.opacity(0.15)
                                }
                            }
                            .frame(width: 56, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(edit.look == look ? style.accent : .clear, lineWidth: 3))
                            Text(look.name)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(edit.look == look ? style.link : .white)
                        }
                    }
                    .accessibilityLabel("Look \(look.name)")
                }
            }
        }
    }

    private func circleButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .screenMaterial(in: .circle)
        }
        .accessibilityLabel(label)
    }

    // MARK: - Work

    private func load() async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        totalSeconds = (try? await VideoComposer.duration(of: edit.clips)) ?? 0
        if edit.trimEnd == nil { edit.trimEnd = min(totalSeconds, edit.trimStart + maxSeconds) }
        await refreshPreview()
        frames = await VideoComposer.frames(of: edit.clips, count: 10)
        for clip in edit.clips {
            clipThumbnails[clip] = await VideoComposer.frames(of: [clip], count: 1).first
        }
        if let first = frames.first {
            let looks = availableLooks
            let thumbnails = await Task.detached { Self.lookThumbnails(of: first, looks: looks) }.value
            if !Task.isCancelled { lookThumbnails = thumbnails }
        }
    }

    private func refreshPreview() async {
        previewRevision += 1
        let revision = previewRevision
        guard let preview = try? await VideoComposer.preview(for: edit, maxSeconds: maxSeconds),
              revision == previewRevision, onScreen, !Task.isCancelled else { return }
        looping.load(preview.item, timeRange: preview.timeRange)
        looping.player.play()
    }

    private func remove(_ clip: URL) {
        guard edit.clips.count > 1 else { return }
        edit.clips.removeAll { $0 == clip }
        removedClips.append(clip)
        Task {
            totalSeconds = (try? await VideoComposer.duration(of: edit.clips)) ?? 0
            edit.trimStart = min(edit.trimStart, max(0, totalSeconds - 0.5))
            edit.trimEnd = min(totalSeconds, edit.trimStart + maxSeconds)
            frames = await VideoComposer.frames(of: edit.clips, count: 10)
            await refreshPreview()
        }
    }

    nonisolated private static func lookThumbnails(of frame: UIImage, looks: [PhotoLook]) -> [PhotoLook: UIImage] {
        guard let cg = frame.cgImage else { return [:] }
        let source = CIImage(cgImage: cg)
        var result: [PhotoLook: UIImage] = [:]
        for look in looks {
            if let rendered = PhotoLookEngine.render(look.apply(to: source).cropped(to: source.extent)) {
                result[look] = UIImage(cgImage: rendered)
            }
        }
        return result
    }

    private func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// Frames of the video with a start and an end handle (TikTok's trim bar).
@available(iOS 17, *)
private struct TrimStrip: View {
    @Environment(\.socialScreenStyle) private var style
    let frames: [UIImage]
    let total: Double
    @Binding var start: Double
    @Binding var end: Double
    let maxLength: Double
    let onCommit: () -> Void

    private let handle: CGFloat = 16
    private let minimum: Double = 0.5

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - handle * 2
            let x = { (seconds: Double) -> CGFloat in total > 0 ? CGFloat(seconds / total) * width : 0 }
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                        Image(uiImage: frame).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: width / CGFloat(max(frames.count, 1)), height: proxy.size.height)
                            .clipped()
                    }
                }
                .frame(width: width, height: proxy.size.height, alignment: .leading)
                .background(Color.white.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .offset(x: handle)

                // Outside the selection: dimmed.
                Color.black.opacity(0.55).frame(width: x(start), height: proxy.size.height).offset(x: handle)
                Color.black.opacity(0.55).frame(width: max(0, width - x(end)), height: proxy.size.height).offset(x: handle + x(end))

                RoundedRectangle(cornerRadius: 6)
                    .stroke(style.accent, lineWidth: 3)
                    .frame(width: max(0, x(end) - x(start)) + handle * 2, height: proxy.size.height)
                    .offset(x: x(start))
                    .allowsHitTesting(false)

                grip.offset(x: x(start))
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let seconds = Double((value.location.x - handle / 2) / width) * total
                            start = min(max(0, seconds), end - minimum)
                            if end - start > maxLength { end = start + maxLength }
                        }
                        .onEnded { _ in onCommit() })
                    .accessibilityLabel("Start")
                grip.offset(x: x(end) + handle)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let seconds = Double((value.location.x - handle * 1.5) / width) * total
                            end = max(min(total, seconds), start + minimum)
                            if end - start > maxLength { start = end - maxLength }
                        }
                        .onEnded { _ in onCommit() })
                    .accessibilityLabel("End")
            }
        }
    }

    private var grip: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(style.accent)
            .frame(width: handle)
            .overlay(Capsule().fill(style.onAccent).frame(width: 3, height: 18))
            .contentShape(Rectangle().inset(by: -10))
    }
}
#endif
