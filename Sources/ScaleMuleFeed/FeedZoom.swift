#if canImport(UIKit)
import SwiftUI
import UIKit

// Pinch to enlarge the post on screen (`FeedPager.maximumZoom`).
//
// The enlarged post is the same picture or the same playing video, drawn
// larger by the compositor: nothing is loaded, decoded or laid out again,
// and no cache key changes. Nothing here runs while the feed scrolls.

private struct FeedPostIsZoomedKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// True in a `FeedPager` post while someone is pinching it larger.
    /// The whole post is enlarged, so hide what lies over the picture or
    /// video (names, buttons, captions) while this is true.
    var feedPostIsZoomed: Bool {
        get { self[FeedPostIsZoomedKey.self] }
        set { self[FeedPostIsZoomedKey.self] = newValue }
    }
}

/// Where an enlarged post is drawn.
enum FeedZoomGeometry {
    /// Enlarges a post `scale` times about `anchor` (the point first
    /// pinched, measured from the post's centre) and moves it by
    /// `translation` (how far the fingers have travelled since): the point
    /// under the fingers stays under them.
    static func transform(scale: CGFloat, anchor: CGPoint, translation: CGPoint) -> CGAffineTransform {
        CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: anchor.x * (1 - scale) + translation.x,
            ty: anchor.y * (1 - scale) + translation.y
        )
    }

    /// Keeps a pinch between 1 and `maximum`. `base` multiplies the
    /// recognizer's own scale; it is moved when the limit is reached, so
    /// reversing the pinch answers at once instead of first undoing the
    /// part that had no effect.
    static func clamped(raw: CGFloat, base: inout CGFloat, maximum: CGFloat) -> CGFloat {
        let wanted = raw * base
        let scale = min(max(wanted, 1), max(maximum, 1))
        if scale != wanted, raw > 0 { base = scale / raw }
        return scale
    }
}

/// The pinch, as `FeedPagerController` applies it (whatever its post type).
@MainActor
protocol FeedPagerZooming: AnyObject {
    func beginZoom(at point: CGPoint, touches: Int)
    func updateZoom(scale: CGFloat, at point: CGPoint, touches: Int)
    func endZoom(animated: Bool)
}

/// A reused cell never keeps the last post's enlargement.
final class FeedPagerCell: UICollectionViewCell {
    static let zoomAnimationKey = "feedZoom"

    override func prepareForReuse() {
        super.prepareForReuse()
        layer.removeAnimation(forKey: Self.zoomAnimationKey)
        layer.sublayerTransform = CATransform3DIdentity
        clipsToBounds = false
    }
}
#endif
