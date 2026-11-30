#if canImport(UIKit)
import SwiftUI
import UIKit

/// Pinch to enlarge a picture or a video wherever it is: a card in a list,
/// a page of a gallery, a sheet. (`FeedPager` has its own, `maximumZoom`.)
///
///     PinchToEnlarge(maximum: 4) {
///         Photo(place.cover)
///     }
///     .aspectRatio(4 / 3, contentMode: .fit)
///
/// While two fingers pinch it, the view is lifted above everything else on
/// screen (bars, sheets, the rows around it), follows the fingers, and springs
/// back to its place when they lift. It is the same view the whole time: a
/// picture is not loaded again and a video keeps playing. Lists and pagers
/// around it stand still during the pinch.
///
/// The view takes the size it is offered, as `Color` does, so give it a frame
/// or an aspect ratio; the content is centred in it and cut at its edges. Inside a `NavigationLink` or `Button` add
/// `.allowsHitTesting(false)`: a tap then goes to the link and a pinch still
/// enlarges. The content can read `@Environment(\.feedPostIsZoomed)` to hide
/// what lies over the picture while it is enlarged.
public struct PinchToEnlarge<Content: View>: View {
    private let maximum: CGFloat
    private let onEnlarge: () -> Void
    private let content: Content

    /// - Parameters:
    ///   - maximum: how many times larger a pinch can make the view. 1 or less: no pinching.
    ///   - onEnlarge: called once when a pinch that enlarged the view ends (usage analytics).
    public init(maximum: CGFloat = 4, onEnlarge: @escaping () -> Void = {}, @ViewBuilder content: () -> Content) {
        self.maximum = maximum
        self.onEnlarge = onEnlarge
        self.content = content()
    }

    public var body: some View {
        EnlargeHost(maximum: maximum, onEnlarge: onEnlarge, content: content)
    }
}

public extension View {
    /// Pinch to enlarge this view where it is; see `PinchToEnlarge`.
    func pinchToEnlarge(maximum: CGFloat = 4, onEnlarge: @escaping () -> Void = {}) -> some View {
        PinchToEnlarge(maximum: maximum, onEnlarge: onEnlarge) { self }
    }
}

/// The content as the inner hosting view draws it: with everything the
/// surrounding screen put in the environment.
struct EnlargeHosted<Content: View>: View {
    let content: Content
    let environment: EnvironmentValues
    let enlarged: Bool

    var body: some View {
        // The content gets exactly the view's place: a picture that fills it
        // is cut at its edges, as it would be in an overlay.
        // The screen's whole environment first, then what this view adds to it.
        Color.clear
            .overlay { content.environment(\.feedPostIsZoomed, enlarged) }
            .clipped()
            .environment(\.self, environment)
            .ignoresSafeArea()
    }
}

private struct EnlargeHost<Content: View>: UIViewControllerRepresentable {
    let maximum: CGFloat
    let onEnlarge: () -> Void
    let content: Content

    func makeUIViewController(context: Context) -> EnlargeController<Content> {
        EnlargeController(content: content, environment: context.environment)
    }

    func updateUIViewController(_ controller: EnlargeController<Content>, context: Context) {
        controller.maximum = maximum
        controller.onEnlarge = onEnlarge
        controller.show(content, environment: context.environment)
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: EnlargeController<Content>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleUIViewController(_ controller: EnlargeController<Content>, coordinator: ()) {
        controller.detach()
    }
}

/// The pinch, as `EnlargeController` applies it (whatever its content).
@MainActor
protocol PinchEnlarging: AnyObject {
    /// Points are in the window's coordinates.
    func beginEnlarging(at point: CGPoint, touches: Int)
    func updateEnlarging(scale: CGFloat, at point: CGPoint, touches: Int)
    func endEnlarging(animated: Bool)
    /// The view that is lifted, and whether it is out of its place now.
    var liftedView: UIView { get }
    var isLifted: Bool { get }
}

/// Tells its controller when it enters or leaves a window.
private final class EnlargeRootView: UIView {
    var windowChanged: () -> Void = {}

    override func didMoveToWindow() {
        super.didMoveToWindow()
        windowChanged()
    }
}

@MainActor
final class EnlargeController<Content: View>: UIViewController, UIGestureRecognizerDelegate, PinchEnlarging {
    var maximum: CGFloat = 4
    var onEnlarge: () -> Void = {}

    private let host: UIHostingController<EnlargeHosted<Content>>
    /// Holds the hosting view. This is what leaves for the window and comes back.
    private let carrier = UIView()
    private let dim = UIView()
    private let pinch = UIPinchGestureRecognizer()
    private var zoom: Zoom?
    /// A pinch that ended and is springing back.
    private var settling = false
    private var lifts = 0

    private struct Zoom {
        /// The point first pinched, from the view's centre.
        let anchor: CGPoint
        /// Where the fingers were when they had not moved yet.
        var origin: CGPoint
        var touches: Int
        var translation = CGPoint.zero
        var scale: CGFloat = 1
        var scaleBase: CGFloat = 1
        var largest: CGFloat = 1
        /// The lists and pagers that were scrolling before the pinch.
        var stilled: [UIPanGestureRecognizer] = []
    }

    init(content: Content, environment: EnvironmentValues) {
        host = UIHostingController(rootView: EnlargeHosted(content: content, environment: environment, enlarged: false))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var liftedView: UIView { carrier }
    var isLifted: Bool { carrier.superview !== view }

    override func loadView() {
        let root = EnlargeRootView()
        root.windowChanged = { [weak self] in self?.windowChanged() }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        carrier.frame = view.bounds
        carrier.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(carrier)

        addChild(host)
        // A list scrolls this under bars: the content must not move for them.
        if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
        host.view.backgroundColor = .clear
        host.view.frame = carrier.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        carrier.addSubview(host.view)
        host.didMove(toParent: self)

        dim.backgroundColor = .black
        dim.isUserInteractionEnabled = false
        pinch.addTarget(self, action: #selector(pinched(_:)))
        pinch.delegate = self
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        endEnlarging(animated: false)
    }

    func show(_ content: Content, environment: EnvironmentValues) {
        host.rootView = EnlargeHosted(content: content, environment: environment, enlarged: zoom != nil || settling)
    }

    /// The view is gone for good.
    func detach() {
        endEnlarging(animated: false)
        pinch.view?.removeGestureRecognizer(pinch)
    }

    /// The recognizer lives on the window, so the content may ignore touches
    /// (inside a link) and still be pinched.
    private func windowChanged() {
        guard view.window !== pinch.view else { return }
        endEnlarging(animated: false)
        pinch.view?.removeGestureRecognizer(pinch)
        view.window?.addGestureRecognizer(pinch)
    }

    // MARK: Which pinches are this view's

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard maximum > 1, !isLifted, view.window != nil, let touched = touch.view else { return false }
        // Not a touch on something that covers this view (a bar, a sheet).
        guard touched.isDescendant(of: view) || view.isDescendant(of: touched) else { return false }
        return view.bounds.contains(touch.location(in: view))
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        maximum > 1 && zoom == nil && !settling && view.window != nil
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Two fingers also scroll; the pinch stills the lists when it starts.
        true
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // A pinch of the content's own (the system video player's) gives way.
        guard other is UIPinchGestureRecognizer, let theirs = other.view else { return false }
        return theirs.isDescendant(of: view)
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        let point = recognizer.location(in: nil)
        switch recognizer.state {
        case .began:
            beginEnlarging(at: point, touches: recognizer.numberOfTouches)
        case .changed:
            updateEnlarging(scale: recognizer.scale, at: point, touches: recognizer.numberOfTouches)
        case .ended, .cancelled, .failed:
            endEnlarging(animated: true)
        default:
            break
        }
    }

    // MARK: The enlargement

    func beginEnlarging(at point: CGPoint, touches: Int = 2) {
        guard zoom == nil, !settling, maximum > 1, let window = view.window else { return }
        let frame = view.convert(view.bounds, to: window)
        var zoom = Zoom(
            anchor: CGPoint(x: point.x - frame.midX, y: point.y - frame.midY),
            origin: point,
            touches: touches
        )
        // Every list and pager around the view stands still until it is back.
        var above = view.superview
        while let current = above {
            if let scroll = current as? UIScrollView, scroll.panGestureRecognizer.isEnabled {
                scroll.panGestureRecognizer.isEnabled = false
                zoom.stilled.append(scroll.panGestureRecognizer)
            }
            above = current.superview
        }
        self.zoom = zoom
        lifts += 1

        dim.frame = window.bounds
        dim.alpha = 0
        window.addSubview(dim)
        carrier.autoresizingMask = []
        carrier.isUserInteractionEnabled = false
        carrier.transform = .identity
        carrier.frame = frame
        window.addSubview(carrier)
        refreshContent()
    }

    /// `scale` is the pinch recognizer's own, 1 when the pinch began.
    func updateEnlarging(scale raw: CGFloat, at point: CGPoint, touches: Int = 2) {
        guard var zoom else { return }
        if touches != zoom.touches {
            // A finger lifted or came back: the middle of the fingers jumps, the view must not.
            zoom.origin = CGPoint(x: point.x - zoom.translation.x, y: point.y - zoom.translation.y)
            zoom.touches = touches
        }
        zoom.translation = CGPoint(x: point.x - zoom.origin.x, y: point.y - zoom.origin.y)
        zoom.scale = FeedZoomGeometry.clamped(raw: raw, base: &zoom.scaleBase, maximum: maximum)
        zoom.largest = max(zoom.largest, zoom.scale)
        self.zoom = zoom
        carrier.transform = FeedZoomGeometry.transform(scale: zoom.scale, anchor: zoom.anchor, translation: zoom.translation)
        dim.alpha = min(0.6, (zoom.scale - 1) * 0.6)
    }

    func endEnlarging(animated: Bool) {
        guard let zoom else {
            // Asked to stop at once while springing back.
            if settling, !animated { settle(lift: lifts, stilled: []) }
            return
        }
        self.zoom = nil
        settling = true
        let lift = lifts
        if animated, view.window != nil {
            UIView.animate(
                withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.carrier.transform = .identity
                self.dim.alpha = 0
            } completion: { [weak self] _ in
                self?.settle(lift: lift, stilled: zoom.stilled)
            }
        } else {
            settle(lift: lift, stilled: zoom.stilled)
        }
        if zoom.largest > 1.05 { onEnlarge() }
    }

    /// Back in its place, as if nothing happened.
    private func settle(lift: Int, stilled: [UIPanGestureRecognizer]) {
        for pan in stilled { pan.isEnabled = true }
        guard settling, lift == lifts else { return }
        settling = false
        carrier.layer.removeAllAnimations()
        dim.layer.removeAllAnimations()
        carrier.transform = .identity
        dim.removeFromSuperview()
        carrier.frame = view.bounds
        carrier.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        carrier.isUserInteractionEnabled = true
        view.addSubview(carrier)
        refreshContent()
    }

    private func refreshContent() {
        let shown = host.rootView
        host.rootView = EnlargeHosted(content: shown.content, environment: shown.environment, enlarged: zoom != nil || settling)
    }
}
#endif
