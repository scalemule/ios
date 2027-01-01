/// An optional display counter for the publisher's on-device diagnostics. Each slot
/// owns its session. Totals are never stored, transmitted, replayed or used as receipts.
/// A registration, preload, preview or repeated callback cannot count as a display.
@MainActor public final class TapCactusSession {
    public struct Counts: Equatable, Sendable {
        public fileprivate(set) var shown = 0
        public fileprivate(set) var viewable = 0
        public fileprivate(set) var tapped = 0
        public fileprivate(set) var videoStarts = 0
        public fileprivate(set) var videoCompletions = 0
        public fileprivate(set) var playableStarts = 0
        public fileprivate(set) var playableCompletions = 0
    }

    public private(set) var counts = Counts()
    public init() {}

    // A display has no identifiers, storage, or callbacks to publisher code.
    // It lives only as long as the presented creative. Each milestone counts once.
    @MainActor final class Display {
        private let session: TapCactusSession
        private var recorded = Set<String>()

        init(_ session: TapCactusSession) {
            self.session = session
        }

        func record(_ name: String) {
            guard !recorded.contains(name) else { return }
            switch name {
            case "shown": session.counts.shown += 1
            case "viewed": session.counts.viewable += 1
            case "tap": session.counts.tapped += 1
            case "video_start": session.counts.videoStarts += 1
            case "video_complete": session.counts.videoCompletions += 1
            case "playable_start": session.counts.playableStarts += 1
            case "playable_complete": session.counts.playableCompletions += 1
            default: return
            }
            recorded.insert(name)
        }
    }
}

/// The publisher supplies two independent decisions. Neither implies Apple
/// tracking permission. A placement restricted to accounting always omits
/// optional analytics. A missing authorization cannot escalate to another mode.
enum SlotReporting: Equatable {
    case local, accounting, detailed

    static func resolve(listed: Bool, accounting: Bool, detailed: Bool) -> Self {
        if listed { return accounting ? .accounting : .local }
        return detailed ? .detailed : .local
    }
}
