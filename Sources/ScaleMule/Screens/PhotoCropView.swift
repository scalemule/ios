#if os(iOS)
import SwiftUI
import ScaleMuleProfiles


@available(iOS 17, *)
struct PhotoCropView: View {
    @Environment(\.socialScreenStyle) private var style
    let image: UIImage
    let onApply: (PhotoCrop) -> Void
    let circular: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PhotoCrop
    @State private var revision = 0

    init(image: UIImage, crop: PhotoCrop, circular: Bool = false, onApply: @escaping (PhotoCrop) -> Void) {
        self.image = image
        self.onApply = onApply
        self.circular = circular
        _draft = State(initialValue: crop)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                CropCanvas(image: image, crop: draft, revision: revision, circular: circular) { draft.rect = $0 }
                    .accessibilityIdentifier("cropCanvas")
                VStack(spacing: 18) {
                    Text("Pinch to zoom. Drag to reframe.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !circular {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(PhotoCropAspect.allCases) { aspect in
                                    Button {
                                        draft.aspect = aspect
                                        revision += 1
                                    } label: {
                                        Text(aspect.title)
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 16)
                                            .frame(minHeight: 44)
                                            .foregroundStyle(draft.aspect == aspect ? style.onAccent : .white)
                                            .background(draft.aspect == aspect ? style.accent : .white.opacity(0.1), in: Capsule())
                                    }
                                    .accessibilityIdentifier("cropAspect-\(aspect.rawValue)")
                                    .accessibilityAddTraits(draft.aspect == aspect ? .isSelected : [])
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                    Button {
                        onApply(draft)
                        dismiss()
                    } label: {
                        Text("Done").font(.headline).frame(maxWidth: .infinity).frame(height: 54)
                            .foregroundStyle(style.onAccent)
                            .background(style.accent, in: Capsule())
                    }
                    .padding(.horizontal, 20)
                    .accessibilityIdentifier("applyCrop")
                }
                .padding(.bottom, 12)
            }
            .background(Color.black)
            .navigationTitle(circular ? "Crop profile photo" : "Crop photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("cancelCrop")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reset") { draft = circular ? PhotoCrop.centeredSquare(in: image.size) : PhotoCrop(); revision += 1 }
                        .accessibilityIdentifier("resetCrop")
                }
            }
            .tint(style.accent)
        }
    }
}

/// The pan and zoom surface: also shown in place on a profile picture's preview.
struct CropCanvas: UIViewRepresentable {
    @Environment(\.profileAvatarShape) private var avatarShape
    let image: UIImage
    let crop: PhotoCrop
    let revision: Int
    let circular: Bool
    let onChange: (CGRect) -> Void

    func makeUIView(context: Context) -> PhotoCropCanvas {
        #if DEBUG
        let key = "sm.profilePhotoTiming.cropMake"
        if UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
            UserDefaults.standard.synchronize()
        }
        #endif
        return PhotoCropCanvas()
    }
    func updateUIView(_ view: PhotoCropCanvas, context: Context) {
        view.configure(image: image, crop: crop, revision: revision, circular: circular, avatarShape: avatarShape, onChange: onChange)
    }
}

/// Native scroll/zoom physics manipulate one preview texture, never rendering
/// filters or the full-resolution photo during a gesture.
final class PhotoCropCanvas: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let photo = UIImageView()
    private let grid = CropGrid()
    private var aspect: PhotoCropAspect = .original
    private var selected = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var revision: Int?
    private var laidOutSize = CGSize.zero
    private var configuring = false
    private var publication = 0
    private var onChange: ((CGRect) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.bounces = false
        scroll.bouncesZoom = false
        scroll.clipsToBounds = false
        scroll.decelerationRate = .fast
        scroll.addSubview(photo)
        addSubview(scroll)
        grid.isUserInteractionEnabled = false
        addSubview(grid)
        isAccessibilityElement = true
        accessibilityLabel = "Photo crop"
        accessibilityHint = "Adjust to zoom. Scroll to move the photo."
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { nil }

    func configure(image: UIImage, crop: PhotoCrop, revision: Int, circular: Bool = false, avatarShape: ProfilePhotoEditorStyle.Shape = .circle, onChange: @escaping (CGRect) -> Void) {
        self.onChange = onChange
        grid.circular = circular
        grid.avatarShape = avatarShape
        guard photo.image !== image || self.revision != revision else { return }
        photo.image = image
        aspect = crop.aspect
        selected = crop.rect
        self.revision = revision
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40, bounds.height > 24, let image = photo.image,
              image.size.width > 0, image.size.height > 0, laidOutSize != bounds.size else { return }
        configuring = true
        defer { configuring = false }
        laidOutSize = bounds.size
        let available = bounds.insetBy(dx: 20, dy: 12)
        let ratio = aspect.ratio(for: image.size)
        let width = min(available.width, available.height * ratio)
        let size = CGSize(width: width, height: width / ratio)
        scroll.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
        scroll.minimumZoomScale = 0.001
        scroll.maximumZoomScale = 100
        scroll.zoomScale = 1
        photo.frame = CGRect(origin: .zero, size: image.size)
        scroll.contentSize = image.size
        let minimum = max(size.width / image.size.width, size.height / image.size.height)
        let desired = min(size.width / max(1, selected.width * image.size.width),
                          size.height / max(1, selected.height * image.size.height))
        scroll.minimumZoomScale = minimum
        scroll.maximumZoomScale = minimum * 8
        scroll.zoomScale = min(scroll.maximumZoomScale, max(minimum, desired))
        let scaled = CGSize(width: image.size.width * scroll.zoomScale, height: image.size.height * scroll.zoomScale)
        scroll.contentOffset = CGPoint(
            x: min(max(0, scaled.width * selected.midX - size.width / 2), max(0, scaled.width - size.width)),
            y: min(max(0, scaled.height * selected.midY - size.height / 2), max(0, scaled.height - size.height))
        )
        grid.frame = bounds
        grid.cropRect = scroll.frame
        publish()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { if !configuring { publish() } }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { if !configuring { publish() } }

    private func publish() {
        guard let image = photo.image, scroll.zoomScale > 0, scroll.bounds.width > 0 else { return }
        let width = image.size.width * scroll.zoomScale, height = image.size.height * scroll.zoomScale
        let w = min(1, scroll.bounds.width / width), h = min(1, scroll.bounds.height / height)
        selected = CGRect(x: min(max(0, scroll.contentOffset.x / width), 1 - w),
                          y: min(max(0, scroll.contentOffset.y / height), 1 - h), width: w, height: h)
        accessibilityValue = "\(Int(scroll.zoomScale / scroll.minimumZoomScale * 100)) percent"
        publication += 1
        let ticket = publication, rect = selected
        // UIKit layout also runs inside SwiftUI updates. Publish after that pass;
        // a newer gesture or resize supersedes a queued callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.publication == ticket else { return }
            self.onChange?(rect)
        }
    }

    override func accessibilityIncrement() { zoom(by: 1.2) }
    override func accessibilityDecrement() { zoom(by: 1 / 1.2) }
    private func zoom(by factor: CGFloat) {
        let scale = min(scroll.maximumZoomScale, max(scroll.minimumZoomScale, scroll.zoomScale * factor))
        let center = CGPoint(x: (scroll.contentOffset.x + scroll.bounds.width / 2) / scroll.zoomScale,
                             y: (scroll.contentOffset.y + scroll.bounds.height / 2) / scroll.zoomScale)
        let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
        scroll.zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                               width: size.width, height: size.height), animated: true)
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        var offset = scroll.contentOffset
        switch direction {
        case .left: offset.x += scroll.bounds.width * 0.2
        case .right: offset.x -= scroll.bounds.width * 0.2
        case .up: offset.y += scroll.bounds.height * 0.2
        case .down: offset.y -= scroll.bounds.height * 0.2
        default: return false
        }
        offset.x = min(max(0, offset.x), max(0, scroll.contentSize.width - scroll.bounds.width))
        offset.y = min(max(0, offset.y), max(0, scroll.contentSize.height - scroll.bounds.height))
        scroll.setContentOffset(offset, animated: true)
        return true
    }
}

private final class CropGrid: UIView {
    var cropRect = CGRect.zero { didSet { setNeedsDisplay() } }
    var avatarShape: ProfilePhotoEditorStyle.Shape = .circle { didSet { if oldValue != avatarShape { setNeedsDisplay() } } }
    var circular = false { didSet { if oldValue != circular { setNeedsDisplay() } } }
    override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; backgroundColor = .clear }
    required init?(coder: NSCoder) { nil }
    private var avatarOutline: UIBezierPath {
        switch avatarShape {
        case .circle: return UIBezierPath(ovalIn: cropRect)
        case .roundedSquare: return UIBezierPath(roundedRect: cropRect, cornerRadius: cropRect.width * ProfilePhotoEditorStyle.Shape.cornerFraction)
        case .square: return UIBezierPath(rect: cropRect)
        }
    }

    override func draw(_ rect: CGRect) {
        let shade = UIBezierPath(rect: bounds)
        let border = circular ? avatarOutline : UIBezierPath(rect: cropRect)
        shade.append(border)
        shade.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.65).setFill()
        shade.fill()
        UIColor.white.withAlphaComponent(0.9).setStroke()
        border.lineWidth = 1; border.stroke()
        let context = UIGraphicsGetCurrentContext()
        context?.saveGState()
        border.addClip()
        let thirds = UIBezierPath()
        for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
            let x = cropRect.minX + cropRect.width * fraction, y = cropRect.minY + cropRect.height * fraction
            thirds.move(to: CGPoint(x: x, y: cropRect.minY)); thirds.addLine(to: CGPoint(x: x, y: cropRect.maxY))
            thirds.move(to: CGPoint(x: cropRect.minX, y: y)); thirds.addLine(to: CGPoint(x: cropRect.maxX, y: y))
        }
        UIColor.white.withAlphaComponent(0.4).setStroke(); thirds.lineWidth = 0.5; thirds.stroke()
        context?.restoreGState()
    }
}
#endif
