import Foundation

/// Content of the screen, never the person's activity, answers or profile.
/// Values are deliberately finite so an identifier cannot be passed as a topic.
public enum TapCactusTopic: String, CaseIterable, Sendable {
    case puzzles, games, education, news, technology, arts, business, food, travel, sports, pets
}

/// Callbacks contain no web address, test code, device or account identifier.
/// A receipt means Analytics accepted a report. Settlement is a separate server decision.
public enum TapCactusDiagnostic: Sendable, Equatable {
    case disabled, invalidConfiguration, noFill, malformedResponse, testMismatch, suppressed
    case available(test: Bool, count: Int)
    case httpFailure(status: Int?)
    case accepted(event: String)
    case rejected(event: String, status: Int?)
}
public typealias TapCactusObserver = @MainActor @Sendable (TapCactusDiagnostic) -> Void

/// AVPlayer can deliver repeated progress samples or replay the same item.
/// One milestone per showing, never a substitute for the view clock.
struct VideoProgress {
    private var started = false
    private var terminal = false
    private var next = 0
    private static let steps: [TapCactus.Event] = [.video25, .video50, .video75]

    mutating func sample(seconds: Double, duration: Double) -> [TapCactus.Event] {
        guard !terminal, seconds.isFinite, seconds > 0 else { return [] }
        var events: [TapCactus.Event] = []
        if !started { started = true; events.append(.videoStart) }
        guard duration.isFinite, duration > 0 else { return events }
        while next < Self.steps.count && seconds / duration >= Double(next + 1) / 4 {
            events.append(Self.steps[next])
            next += 1
        }
        return events
    }
    mutating func finish(failed: Bool) -> [TapCactus.Event] {
        guard !terminal else { return [] }
        terminal = true
        if failed { return [.videoError] }
        return started ? [.videoComplete] : []
    }
}
