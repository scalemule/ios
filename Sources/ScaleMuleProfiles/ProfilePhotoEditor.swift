#if canImport(UIKit)
import SwiftUI
import UIKit
import ScaleMuleMediaEditing

private struct ProfileAvatarShapeKey: EnvironmentKey {
    static let defaultValue: ProfilePhotoEditorStyle.Shape = .circle
}

public extension EnvironmentValues {
    var profileAvatarShape: ProfilePhotoEditorStyle.Shape {
        get { self[ProfileAvatarShapeKey.self] }
        set { self[ProfileAvatarShapeKey.self] = newValue }
    }
}

/// How the photo editor looks and what it says, so one editor serves a
/// person's profile photo and a business's logo in any app.
public struct ProfilePhotoEditorStyle: Sendable {
    /// The outline of the finished picture as the app shows it. The picture
    /// saved is always a square; the outline only shows what will be visible.
    public enum Shape: Sendable, Equatable {
        case circle
        case roundedSquare
        /// The entire square is visible, for pictures used in tiled puzzles.
        case square

        /// Corner radius of `roundedSquare` as a fraction of its side.
        public static let cornerFraction: CGFloat = 0.22
    }

    public var title: String
    public var saveTitle: String
    public var shape: Shape
    /// The app's accent: the Save button and the chosen filter.
    public var accent: Color
    /// Text and icons on `accent`.
    public var onAccent: Color
    /// One line under the filters, such as who will see the picture.
    public var note: String?
    public var savingText: String

    public init(
        title: String = "Profile photo",
        saveTitle: String = "Save",
        shape: Shape = .circle,
        accent: Color = .white,
        onAccent: Color = .black,
        note: String? = nil,
        savingText: String = "Saving your photo"
    ) {
        self.title = title
        self.saveTitle = saveTitle
        self.shape = shape
        self.accent = accent
        self.onAccent = onAccent
        self.note = note
        self.savingText = savingText
    }
}

/// One screen to finish a profile photo or a logo: move and zoom the picture
/// inside the outline, choose a filter, save.
///
/// `onSave` receives the finished square picture and returns nil when it was
/// saved, or the sentence to show when it was not; the editor stays open with
/// the person's work so they can try again. Present it full screen.
public struct ProfilePhotoEditor: View {
    private let image: UIImage
    private let style: ProfilePhotoEditorStyle
    private let onCancel: () -> Void
    private let onSave: (UIImage) async -> String?
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption2) private var lookLabelHeight: CGFloat = 14

    @State private var renderer: PhotoRenderer
    @State private var look: PhotoLook = .original
    @State private var shown: UIImage?
    @State private var thumbnails: [PhotoLook: UIImage] = [:]
    @State private var crop: ProfilePhotoCrop
    @State private var start: ProfilePhotoCrop?
    @State private var revision = 0
    @State private var saving = false
    @State private var problem: String?

    /// The picture handed to `onSave` is a square of at most this many pixels a side.
    public static let outputSide: CGFloat = 2048

    public init(
        image: UIImage,
        style: ProfilePhotoEditorStyle = ProfilePhotoEditorStyle(),
        onCancel: @escaping () -> Void,
        onSave: @escaping (UIImage) async -> String?
    ) {
        self.image = image
        self.style = style
        self.onCancel = onCancel
        self.onSave = onSave
        _renderer = State(initialValue: PhotoRenderer(source: image))
        _crop = State(initialValue: ProfilePhotoCrop.centeredSquare(in: image.size))
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    topBar
                    if textSize.isAccessibilitySize {
                        ScrollView {
                            VStack(spacing: 0) {
                                canvas.frame(height: geometry.size.width)
                                controls
                            }
                        }
                    } else {
                        canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
                        controls
                    }
                }
            }
            if saving { savingCover }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .task { await prepare() }
    }

    // MARK: - Parts

    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                cancelButton.fixedSize()
                Spacer(minLength: 0)
                title.fixedSize()
                Spacer(minLength: 0)
                saveButton.fixedSize()
            }
            VStack(spacing: 6) {
                title
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        cancelButton.fixedSize()
                        Spacer(minLength: 8)
                        saveButton.fixedSize()
                    }
                    VStack(spacing: 6) {
                        saveButton
                        cancelButton
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(saving)
    }

    private var title: some View {
        Text(style.title)
            .font(.headline)
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("photoEditorTitle")
    }

    private var cancelButton: some View {
        Button("Cancel", action: onCancel)
            .font(.body)
            .foregroundColor(.white)
            .frame(minHeight: 44)
            .accessibilityIdentifier("photoEditorCancel")
    }

    private var saveButton: some View {
        Button(action: save) {
            Text(style.saveTitle)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundColor(style.onAccent)
                .padding(.horizontal, 18)
                .frame(minHeight: 36)
                .background(style.accent, in: Capsule())
                .frame(minHeight: 44)
        }
        .disabled(shown == nil)
        .opacity(shown == nil ? 0.5 : 1)
        .accessibilityIdentifier("photoEditorSave")
    }

    @ViewBuilder
    private var canvas: some View {
        if let shown {
            ProfilePhotoCropCanvasView(image: shown, crop: crop, revision: revision, shape: style.shape) { rect in
                crop.rect = rect
                if start == nil { start = crop }
            }
            .accessibilityIdentifier("photoEditorCanvas")
        } else {
            ProgressView().tint(.white)
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Text("Pinch to zoom. Drag to move.")
                    .font(.footnote)
                    .foregroundColor(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let start, moved(from: start) {
                    Button("Reset") {
                        crop = start
                        revision += 1
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(style.accent)
                    .accessibilityIdentifier("photoEditorReset")
                }
            }
            .frame(minHeight: 22)
            if let problem {
                Text(problem)
                    .font(.footnote.weight(.medium))
                    .foregroundColor(Color(red: 1, green: 0.55, blue: 0.5))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .accessibilityIdentifier("photoEditorProblem")
            }
            lookStrip
            if let note = style.note {
                Text(note)
                    .font(.footnote)
                    .foregroundColor(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 14)
        .disabled(saving)
    }

    private var lookStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(PhotoLook.allCases) { item in
                        let chosen = look == item
                        Button {
                            choose(item)
                            withAnimation { proxy.scrollTo(item, anchor: .center) }
                        } label: {
                            VStack(spacing: 6) {
                                Group {
                                    if let thumbnail = thumbnails[item] {
                                        Image(uiImage: thumbnail).resizable().scaledToFill()
                                    } else {
                                        Color.white.opacity(0.1)
                                    }
                                }
                                .frame(width: 60, height: 60)
                                .clipShape(outline(side: 60))
                                .overlay(outline(side: 60).stroke(chosen ? style.accent : Color.white.opacity(0.18), lineWidth: chosen ? 2.5 : 1))
                                Text(item.name)
                                    .font(.caption2.weight(chosen ? .bold : .medium))
                                    .fixedSize()
                                    .foregroundColor(chosen ? style.accent : .white.opacity(0.8))
                            }
                        }
                        .buttonStyle(.plain)
                        .id(item)
                        .accessibilityLabel("\(item.name) filter")
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("photoLook-\(item.rawValue)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 3)
            }
        }
        .frame(height: 60 + 6 + lookLabelHeight + 10)
    }

    private var savingCover: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(.white)
                Text(style.savingText)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
            .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }

    private func outline(side: CGFloat) -> AnyShape {
        switch style.shape {
        case .circle: return AnyShape(Circle())
        case .square: return AnyShape(Rectangle())
        case .roundedSquare:
            return AnyShape(RoundedRectangle(cornerRadius: side * ProfilePhotoEditorStyle.Shape.cornerFraction, style: .continuous))
        }
    }

    // MARK: - Work

    /// The person changed the framing. A new layout (rotation, a resize)
    /// republishes the same framing a hair off; that is not a change.
    private func moved(from start: ProfilePhotoCrop) -> Bool {
        let a = start.rect, b = crop.rect
        return [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].contains { abs($0) > 0.001 }
    }

    private func prepare() async {
        guard shown == nil else { return }
        let preview = await renderer.renderPreview(PhotoEdits())
        shown = preview ?? image
        if let size = shown?.size { crop = ProfilePhotoCrop.centeredSquare(in: size) }
        thumbnails = await renderer.renderThumbnails(PhotoEdits())
    }

    private func edits(_ look: PhotoLook) -> PhotoEdits {
        var edits = PhotoEdits()
        edits.look = look
        return edits
    }

    private func choose(_ item: PhotoLook) {
        guard look != item else { return }
        look = item
        UISelectionFeedbackGenerator().selectionChanged()
        Task {
            let picture = await renderer.renderPreview(edits(item))
            // A later choice wins over a slower earlier one.
            if look == item, let picture { shown = picture }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        problem = nil
        let chosen = edits(look), part = crop
        Task {
            let full = await renderer.renderFinal(chosen, maxSide: Self.outputSide)
            guard let finished = await ProfilePhotoWorkshop.shared.cut(full, to: part, maxSide: Self.outputSide) else {
                problem = "This picture could not be prepared. Choose another one."
                saving = false
                return
            }
            let refusal = await onSave(finished)
            problem = refusal
            saving = false
            if refusal != nil { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        }
    }
}
#endif
