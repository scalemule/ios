#if os(iOS)
import SwiftUI
import ScaleMuleMediaEditing

@available(iOS 17, *)
public struct MediaPhotoEditor<Accessory: View, Policy: View>: View {
    @Environment(\.socialScreenStyle) private var style
    private let image: UIImage
    @Binding private var isUploading: Bool
    private let isProfilePhoto: Bool
    private let profileTitle: String
    private let profileNote: String
    private let allowsTitle: Bool
    private let savesToDraft: Bool
    private let captionLimit: Int
    private let availableLooks: [PhotoLook]
    private let onRetake: () -> Void
    private let accessory: () -> Accessory
    private let policy: () -> Policy
    private let submit: (String, String, UIImage) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var caption = ""
    @FocusState private var captionFocused: Bool

    @State private var renderer: PhotoRenderer
    @State private var edits = PhotoEdits()
    @State private var rendered: UIImage?
    @State private var croppedPreview: UIImage?
    @State private var crop = PhotoCrop()
    /// The words on a profile picture's screen (a person's, a pet's, a report's).
    @State private var showCrop = false
    /// Raised when the framing is set from outside the preview (the crop
    /// screen), so the picture under the finger moves to it.
    @State private var cropRevision = 0
    @State private var preparationError: String?
    @State private var thumbnails: [PhotoLook: UIImage] = [:]
    @State private var mode: Mode = .looks
    @State private var adjustment: PhotoAdjustment = .brightness
    @State private var lookBanner: PhotoLook?
    @State private var preparing = false

    private enum Mode { case looks, adjust }

    public init(image: UIImage, isUploading: Binding<Bool> = .constant(false), profileTitle: String? = nil,
                profileNote: String = "Your profile photo is visible to everyone.", allowsTitle: Bool = false,
                captionLimit: Int = 150, savesToDraft: Bool = false, looks: [PhotoLook] = PhotoLook.allCases, onRetake: @escaping () -> Void,
                @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
                @ViewBuilder policy: @escaping () -> Policy = { EmptyView() },
                submit: @escaping (String, String, UIImage) async -> String?) {
        #if DEBUG
        if profileTitle != nil { Self.traceFirst("editorInit") }
        #endif
        self.image = image
        self._isUploading = isUploading
        self.profileTitle = profileTitle ?? ""
        self.profileNote = profileNote
        self.isProfilePhoto = profileTitle != nil
        self.allowsTitle = allowsTitle
        self.savesToDraft = savesToDraft
        self.captionLimit = max(0, captionLimit)
        self.availableLooks = [.original] + looks.filter { $0 != .original }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        self.onRetake = onRetake
        self.accessory = accessory
        self.policy = policy
        self.submit = submit
        self._renderer = State(initialValue: PhotoRenderer(source: image))
        self._crop = State(initialValue: profileTitle == nil ? PhotoCrop() : .centeredSquare(in: image.size))
    }

    public var body: some View {
        #if DEBUG
        if isProfilePhoto { Self.traceFirst("editorBody") }
        #endif
        return ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                photo
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 10)

                VStack(spacing: 12) {
                    if !captionFocused {
                        switch mode {
                        case .looks:
                            if isProfilePhoto {
                                HStack { Text("Filters").font(.subheadline.weight(.semibold)); Spacer(); Text(edits.look.name).font(.caption) }
                                    .accessibilityHidden(true)
                            }
                            lookStrip
                        case .adjust: adjustPanel
                        }
                    }
                    if isProfilePhoto {
                        Text("Drag to move. Pinch to zoom.")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                            .accessibilityIdentifier("profilePhotoHint")
                        Text(profileNote)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 8)
                    } else {
                        if allowsTitle {
                            TextField("Title (optional)", text: $title)
                                .onChange(of: title) { _, value in title = String(value.prefix(120)) }
                        }
                        if captionLimit > 0 { captionField }
                        policy()
                    }
                    bottomControls
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            .disabled(isUploading || preparing)

            if isUploading {
                uploadingOverlay
            }
        }
        .fullScreenCover(isPresented: $showCrop) {
            if let rendered {
                PhotoCropView(image: rendered, crop: crop, circular: isProfilePhoto) {
                    crop = $0
                    cropRevision += 1
                }
            }
        }
        .alert(isProfilePhoto ? "Couldn’t save photo" : "Couldn’t prepare photo", isPresented: Binding(
            get: { preparationError != nil }, set: { if !$0 { preparationError = nil } }
        )) {
            Button("OK") { preparationError = nil }
        } message: { Text(preparationError ?? "") }
        // A profile picture is framed in place (the picture itself moves), so
        // moving it does not redraw the preview.
        .task(id: EditedPhotoKey(edits: edits, crop: isProfilePhoto ? PhotoCrop() : crop)) {
            let current = edits
            let framing = crop
            guard let image = await renderer.renderPreview(current) else { return }
            let preview = isProfilePhoto ? nil : await PhotoCropRenderer.shared.render(image, crop: framing)
            guard !Task.isCancelled else { return }
            rendered = image
            croppedPreview = preview
        }
        .task(id: ThumbnailKey(edits: edits, crop: crop)) {
            if isProfilePhoto {
                // While the picture is being moved, wait for the finger to rest.
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
            }
            var current = edits
            let framing = crop
            current.look = .original
            let images = await renderer.renderThumbnails(current, looks: availableLooks)
            var cropped: [PhotoLook: UIImage] = [:]
            for (look, image) in images {
                guard !Task.isCancelled else { return }
                cropped[look] = await PhotoCropRenderer.shared.render(image, crop: framing)
            }
            guard !Task.isCancelled else { return }
            thumbnails = cropped
        }
        .sensoryFeedback(.selection, trigger: edits.look)
        .animation(.snappy(duration: 0.25), value: mode)
        .animation(.snappy(duration: 0.25), value: captionFocused)
        .interactiveDismissDisabled(isUploading || preparing)
    }

    #if DEBUG
    private static func traceFirst(_ stage: String) {
        let key = "sm.profilePhotoTiming.\(stage)"
        guard UserDefaults.standard.object(forKey: key) == nil else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        UserDefaults.standard.synchronize()
    }
    #endif

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            circleButton(symbol: "xmark", label: isProfilePhoto ? "Cancel editing" : "Discard photo") {
                onRetake()
                dismiss()
            }
            .disabled(isUploading)

            Spacer(minLength: 0)

            if isProfilePhoto {
                Text(profileTitle).font(.headline).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                accessory().disabled(isUploading)
            }

            Spacer(minLength: 0)

            circleButton(symbol: "crop", label: "Crop photo", highlighted: !crop.isIdentity) {
                captionFocused = false
                showCrop = true
            }
            .disabled(rendered == nil)
            .accessibilityIdentifier("photoCrop")
            .accessibilityValue(crop.isIdentity ? "Original framing" : crop.aspect.title)

            circleButton(symbol: "wand.and.stars", label: edits.enhance ? "Enhance on" : "Enhance", highlighted: edits.enhance) {
                edits.enhance.toggle()
            }
            .accessibilityIdentifier("photoEnhance")

            circleButton(symbol: "slider.horizontal.3", label: "Adjust", highlighted: mode == .adjust || edits.hasAdjustments) {
                captionFocused = false
                mode = mode == .adjust ? .looks : .adjust
            }
            .accessibilityIdentifier("photoAdjust")
        }
    }

    private func circleButton(symbol: String, label: String, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(highlighted ? style.onAccent : .white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(highlighted ? style.accent : Color.clear))
                .screenMaterial(in: .circle)
        }
        .accessibilityLabel(label)
    }

    // MARK: - Photo

    private var photo: some View {
        ZStack {
            Group {
                if isProfilePhoto {
                    if let rendered {
                        // The camera image may be 12 MP. Never decode it in a
                        // UIKit crop view while presenting the editor; use the
                        // screen-sized preview prepared off the main thread.
                        CropCanvas(image: rendered, crop: crop, revision: cropRevision, circular: true) { crop.rect = $0 }
                            .frame(maxWidth: 460)
                    } else {
                        ProgressView("Preparing photo…")
                            .tint(.white)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Image(uiImage: croppedPreview ?? rendered ?? image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
                .contentShape(Rectangle())
                // A sideways swipe changes the look of a post's photo; on a
                // profile picture a drag moves the picture.
                .gesture(isProfilePhoto ? nil :
                    DragGesture(minimumDistance: 24)
                        .onEnded { value in
                            let dx = value.translation.width
                            guard abs(dx) > 50, abs(dx) > abs(value.translation.height) else { return }
                            stepLook(dx < 0 ? 1 : -1)
                        }
                )
                .onTapGesture { captionFocused = false }
                .accessibilityIdentifier(isProfilePhoto ? "profilePhotoPreview" : "editedPhoto")

            if let lookBanner {
                Text(lookBanner.name)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.45), radius: 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
            }
        }
    }

    private func stepLook(_ step: Int) {
        let all = availableLooks
        guard let index = all.firstIndex(of: edits.look) else { return }
        let next = all[(index + step + all.count) % all.count]
        choose(next)
    }

    private func choose(_ look: PhotoLook) {
        edits.look = look
        withAnimation(.easeOut(duration: 0.15)) { lookBanner = look }
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            if lookBanner == look { withAnimation(.easeIn(duration: 0.3)) { lookBanner = nil } }
        }
    }

    // MARK: - Filters

    private var lookStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(availableLooks) { look in
                        let selected = edits.look == look
                        Button {
                            choose(look)
                        } label: {
                            VStack(spacing: 5) {
                                Group {
                                    if let thumbnail = thumbnails[look] {
                                        Image(uiImage: thumbnail).resizable().scaledToFill()
                                    } else {
                                        Color.white.opacity(0.1)
                                    }
                                }
                                .frame(width: 62, height: 62)
                                .clipShape(isProfilePhoto ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12)))
                                .overlay(
                                    (isProfilePhoto ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12)))
                                        .stroke(selected ? style.accent : Color.white.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                                )
                                Text(look.name)
                                    .font(.caption2.weight(selected ? .bold : .medium))
                                    .foregroundColor(selected ? style.accent : .white.opacity(0.8))
                            }
                        }
                        .id(look)
                        .accessibilityLabel("\(look.name) filter")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("look-\(look.rawValue)")
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
            .onChange(of: edits.look) { _, look in
                withAnimation { proxy.scrollTo(look, anchor: .center) }
            }
        }
        .frame(height: 86)
    }

    // MARK: - Adjust

    private var adjustPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(PhotoAdjustment.allCases) { item in
                    let selected = adjustment == item
                    Button {
                        adjustment = item
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 17, weight: .semibold))
                            Text(item.name)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Circle()
                                .fill(edits[item] != 0 ? style.accent : Color.clear)
                                .frame(width: 4, height: 4)
                        }
                        .foregroundColor(selected ? style.accent : .white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(selected ? 0.12 : 0)))
                    }
                    .accessibilityIdentifier("adjust-\(item.rawValue)")
                }
            }

            HStack(spacing: 12) {
                Slider(value: Binding(get: { edits[adjustment] }, set: { edits[adjustment] = ($0 * 100).rounded() / 100 }), in: -1...1)
                    .tint(style.accent)
                    .accessibilityLabel(adjustment.name)
                    .accessibilityIdentifier("adjustSlider")
                Text(String(format: "%+d", Int((edits[adjustment] * 100).rounded())))
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, alignment: .trailing)
            }

            HStack {
                Button("Reset") {
                    for item in PhotoAdjustment.allCases { edits[item] = 0 }
                }
                .disabled(!edits.hasAdjustments)
                .foregroundColor(edits.hasAdjustments ? .white : .white.opacity(0.35))
                Spacer()
                Button("Done") { mode = .looks }
                    .fontWeight(.semibold)
                    .foregroundColor(style.accent)
            }
            .font(.subheadline)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.07)))
    }

    // MARK: - Caption and share

    private var captionField: some View {
        TextField("Caption", text: $caption, prompt: Text("Add a caption (optional)").foregroundColor(.white.opacity(0.6)), axis: .vertical)
            .lineLimit(1...3)
            .focused($captionFocused)
            .submitLabel(.done)
            .foregroundColor(.white)
            .padding(12)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .onChange(of: caption) { _, value in
                // Return finishes the caption instead of adding a line.
                if value.contains("\n") {
                    caption = value.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                    captionFocused = false
                    return
                }
                if value.count > captionLimit { caption = String(value.prefix(captionLimit)) }
            }
            .accessibilityIdentifier("captionField")
    }

    private var bottomControls: some View {
        HStack(spacing: 14) {
            Button(action: {
                onRetake()
                dismiss()
            }) {
                Label(isProfilePhoto || savesToDraft ? "Cancel" : "Retake", systemImage: isProfilePhoto || savesToDraft ? "xmark" : "arrow.counterclockwise")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(height: 54)
                    .padding(.horizontal, 18)
                    .screenMaterial(in: .capsule)
            }
            .disabled(isUploading || preparing)
            .accessibilityIdentifier(isProfilePhoto ? "cancelProfilePhoto" : "retakePhoto")

            Button(action: share) {
                HStack(spacing: 8) {
                    if preparing {
                        ProgressView().tint(style.onAccent)
                    } else {
                        Image(systemName: isProfilePhoto || savesToDraft ? "checkmark" : "paperplane.fill")
                    }
                    Text(isProfilePhoto ? "Save photo" : (savesToDraft ? "Save changes" : "Share"))
                }
                .font(.headline)
                .foregroundColor(style.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(style.accent, in: Capsule())
            }
            .disabled(isUploading || preparing)
            .accessibilityIdentifier(isProfilePhoto ? "saveProfilePhoto" : "sharePhoto")
        }
    }

    private func share() {
        captionFocused = false
        preparing = true
        let current = edits
        let framing = crop
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            // Full resolution: the SDK decides what to send for the connection.
            let cropSide = max(1, framing.rect.width * image.size.width)
            let limit = isProfilePhoto ? max(image.size.width, image.size.height) * min(1, 1024 / cropSide) : CGFloat.greatestFiniteMagnitude
            let full = await renderer.renderFinal(current, maxSide: limit)
            guard let finished = await PhotoCropRenderer.shared.render(full, crop: framing) else {
                preparing = false
                preparationError = "The crop couldn’t be saved. Please adjust it or reset the crop and try again."
                return
            }
            defer { preparing = false }
            if let message = await submit(title.trimmingCharacters(in: .whitespacesAndNewlines), text, finished) { preparationError = message }
        }
    }

    // MARK: - Uploading Overlay

    private var uploadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.7)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: style.accent))
                    .scaleEffect(1.6)

                Text(isProfilePhoto ? "Saving your photo…" : "Sharing your moment...")
                    .font(.headline)
                    .foregroundColor(.white)

                Text(isProfilePhoto ? "Your current photo stays in place until this finishes." : "It shows in the feed after a quick safety check")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.7))
            }
        }
    }
}

private struct EditedPhotoKey: Equatable {
    let edits: PhotoEdits
    let crop: PhotoCrop
}

/// Thumbnails change with Enhance and the sliders, not with the chosen filter.
private struct ThumbnailKey: Equatable {
    let crop: PhotoCrop
    let enhance: Bool
    let brightness: Double
    let contrast: Double
    let warmth: Double
    let saturation: Double

    init(edits: PhotoEdits, crop: PhotoCrop) {
        self.crop = crop
        enhance = edits.enhance
        brightness = edits.brightness
        contrast = edits.contrast
        warmth = edits.warmth
        saturation = edits.saturation
    }
}
#endif
