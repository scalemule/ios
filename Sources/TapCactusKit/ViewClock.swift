import CoreGraphics
import Foundation

/// When an ad counts as seen: at least half of it on the screen, for one
/// second without a break. The same rule as on websites.
struct ViewClock {
    static let share = 0.5
    static let seconds = 1.0
    /// The longest pause between two looks that is still "without a break".
    static let gap = 0.5

    private var since: TimeInterval?
    private var last: TimeInterval?
    private(set) var seen = false

    /// One look at the ad. True once: the moment it counts as seen.
    mutating func look(share: Double, at now: TimeInterval) -> Bool {
        guard !seen else { return false }
        // Time went by unwatched, as when the phone was asleep: it starts again.
        if let last, now - last > Self.gap || now < last { since = nil }
        last = now
        guard share >= Self.share else {
            since = nil
            return false
        }
        let start = since ?? now
        since = start
        guard now - start >= Self.seconds else { return false }
        seen = true
        return true
    }
}

/// How much of `frame` can be seen through every one of `clips`, 0 to 1. All
/// are in the same coordinates.
func visibleShare(of frame: CGRect, through clips: [CGRect]) -> Double {
    guard frame.width > 0, frame.height > 0 else { return 0 }
    var left = frame
    for clip in clips {
        left = left.intersection(clip)
        if left.isNull || left.isEmpty { return 0 }
    }
    return Double((left.width * left.height) / (frame.width * frame.height))
}
