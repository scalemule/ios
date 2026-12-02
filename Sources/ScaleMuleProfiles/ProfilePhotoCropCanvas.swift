#if canImport(UIKit)
import SwiftUI
import UIKit

/// The picture under a fixed square window: pinch to zoom, drag to move.
/// What shows in the window is the crop.
struct ProfilePhotoCropCanvasView: UIViewRepresentable {
    let image: UIImage
    let crop: ProfilePhotoCrop
    /// Raise to throw away the person's framing and lay `crop` out again.
    let revision: Int
    let shape: ProfilePhotoEditorStyle.Shape
    let onChange: (CGRect) -> Void

    func makeUIView(context: Context) -> ProfilePhotoCropCanvas { ProfilePhotoCropCanvas() }

    func updateUIView(_ view: ProfilePhotoCropCanvas, context: Context) {
        view.configure(image: image, crop: crop, revision: revision, shape: shape, onChange: onChange)
    }
}

/// Native scroll and zoom physics move one preview picture. Filters and the
/// full-size picture are never rendered during a gesture.
final class ProfilePhotoCropCanvas: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let photo = UIImageView()
    private let window_ = CropWindow()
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
        window_.isUserInteractionEnabled = false
        addSubview(window_)
        isAccessibilityElement = true
        accessibilityLabel = "Photo crop"
        accessibilityHint = "Adjust to zoom. Scroll to move the photo."
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { nil }

    func configure(
        image: UIImage, crop: ProfilePhotoCrop, revision: Int,
        shape: ProfilePhotoEditorStyle.Shape, onChange: @escaping (CGRect) -> Void
    ) {
        self.onChange = onChange
        window_.shape = shape
        if self.revision == revision, let shown = photo.image, shown.size == image.size {
            // The same picture with another filter: the framing stays.
            if shown !== image { photo.image = image }
            return
        }
        photo.image = image
        selected = crop.rect
        self.revision = revision
        laidOutSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40, bounds.height > 40, let image = photo.image,
              image.size.width > 0, image.size.height > 0, laidOutSize != bounds.size else { return }
        configuring = true
        defer { configuring = false }
        laidOutSize = bounds.size
        let available = bounds.insetBy(dx: 20, dy: 12)
        let side = min(available.width, available.height)
        scroll.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        scroll.minimumZoomScale = 0.001
        scroll.maximumZoomScale = 100
        scroll.zoomScale = 1
        photo.frame = CGRect(origin: .zero, size: image.size)
        scroll.contentSize = image.size
        let minimum = max(side / image.size.width, side / image.size.height)
        let desired = min(side / max(1, selected.width * image.size.width),
                          side / max(1, selected.height * image.size.height))
        scroll.minimumZoomScale = minimum
        scroll.maximumZoomScale = minimum * 8
        scroll.zoomScale = min(scroll.maximumZoomScale, max(minimum, desired))
        let scaled = CGSize(width: image.size.width * scroll.zoomScale, height: image.size.height * scroll.zoomScale)
        scroll.contentOffset = CGPoint(
            x: min(max(0, scaled.width * selected.midX - side / 2), max(0, scaled.width - side)),
            y: min(max(0, scaled.height * selected.midY - side / 2), max(0, scaled.height - side))
        )
        window_.frame = bounds
        window_.cropRect = scroll.frame
        publish()
    }

    /// The whole canvas moves the picture, not only the window: a finger
    /// that lands in the shade around it drags and pinches too.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, bounds.contains(point) else { return nil }
        return scroll
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { if !configuring { publish() } }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { if !configuring { publish() } }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { window_.showsThirds = true }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { window_.showsThirds = true }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { window_.showsThirds = false }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { window_.showsThirds = false }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        window_.showsThirds = false
    }

    private func publish() {
        guard let image = photo.image, scroll.zoomScale > 0, scroll.bounds.width > 0 else { return }
        let width = image.size.width * scroll.zoomScale, height = image.size.height * scroll.zoomScale
        let w = min(1, scroll.bounds.width / width), h = min(1, scroll.bounds.height / height)
        selected = CGRect(
            x: min(max(0, scroll.contentOffset.x / width), 1 - w),
            y: min(max(0, scroll.contentOffset.y / height), 1 - h), width: w, height: h
        )
        accessibilityValue = "\(Int(scroll.zoomScale / scroll.minimumZoomScale * 100)) percent"
        publication += 1
        let ticket = publication, rect = selected
        // UIKit layout also runs inside SwiftUI updates. Publish after that
        // pass; a newer gesture or resize replaces a queued callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.publication == ticket else { return }
            self.onChange?(rect)
        }
    }

    override func accessibilityIncrement() { zoom(by: 1.2) }
    override func accessibilityDecrement() { zoom(by: 1 / 1.2) }

    private func zoom(by factor: CGFloat) {
        let scale = min(scroll.maximumZoomScale, max(scroll.minimumZoomScale, scroll.zoomScale * factor))
        let center = CGPoint(
            x: (scroll.contentOffset.x + scroll.bounds.width / 2) / scroll.zoomScale,
            y: (scroll.contentOffset.y + scroll.bounds.height / 2) / scroll.zoomScale
        )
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

/// The shade around the window, its outline, and thirds while the picture moves.
private final class CropWindow: UIView {
    var cropRect = CGRect.zero { didSet { setNeedsDisplay() } }
    var shape: ProfilePhotoEditorStyle.Shape = .circle { didSet { if oldValue != shape { setNeedsDisplay() } } }
    var showsThirds = false { didSet { if oldValue != showsThirds { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        let shade = UIBezierPath(rect: bounds)
        let border: UIBezierPath
        switch shape {
        case .circle: border = UIBezierPath(ovalIn: cropRect)
        case .square: border = UIBezierPath(rect: cropRect)
        case .roundedSquare: border = UIBezierPath(roundedRect: cropRect, cornerRadius: cropRect.width * ProfilePhotoEditorStyle.Shape.cornerFraction)
        }
        shade.append(border)
        shade.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.68).setFill()
        shade.fill()
        UIColor.white.withAlphaComponent(0.9).setStroke()
        border.lineWidth = 1
        border.stroke()
        guard showsThirds, let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        border.addClip()
        let thirds = UIBezierPath()
        for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
            let x = cropRect.minX + cropRect.width * fraction, y = cropRect.minY + cropRect.height * fraction
            thirds.move(to: CGPoint(x: x, y: cropRect.minY)); thirds.addLine(to: CGPoint(x: x, y: cropRect.maxY))
            thirds.move(to: CGPoint(x: cropRect.minX, y: y)); thirds.addLine(to: CGPoint(x: cropRect.maxX, y: y))
        }
        UIColor.white.withAlphaComponent(0.4).setStroke()
        thirds.lineWidth = 0.5
        thirds.stroke()
        context.restoreGState()
    }
}
#endif
