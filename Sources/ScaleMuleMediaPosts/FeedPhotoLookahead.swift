#if os(iOS)
import Foundation

/// Shared cadence and resource budget for native Social and custom authorized feeds.
struct FeedPhotoLookahead<Selection: Equatable> {
    private var selected: Selection?
    private var lastSelection: ContinuousClock.Instant?
    private var rapid = false

    mutating func activate(_ selection: Selection?, at now: ContinuousClock.Instant = .now) {
        guard selected != selection else { return }
        rapid = lastSelection.map { now - $0 <= .seconds(1) } ?? false
        lastSelection = selection == nil ? nil : now
        selected = selection
    }

    func limit(constrained: Bool) -> Int {
        if constrained { return 3 }
        return rapid ? 6 : 4
    }

    var photoLimit: Int {
        let device = ProcessInfo.processInfo
        return limit(constrained: device.isLowPowerModeEnabled || device.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
    }
}

/// A distant item waits for expiry instead of polling indefinitely. If it moves
/// next to the viewer during that wait, wake its existing authorization loop.
/// The independent expiry task still enforces the original grant deadline.
@MainActor
final class DeferredFeedRenewal<Key: Hashable> {
    private var waiting = [Key: Task<Void, Never>]()

    func wait(for key: Key, until deadline: ContinuousClock.Instant,
              sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async -> Void = {
                  try? await Task.sleep(until: $0, clock: .continuous)
              }) async {
        guard !Task.isCancelled else { return }
        let timer = Task { await sleepUntil(deadline) }
        waiting[key] = timer
        await withTaskCancellationHandler {
            await timer.value
        } onCancel: {
            timer.cancel()
        }
        // An obsolete task must not clear a new wait for the same post.
        if waiting[key] == timer { waiting[key] = nil }
    }

    func promote(_ neighbors: ArraySlice<Key>) {
        for key in neighbors { waiting.removeValue(forKey: key)?.cancel() }
    }
}
#endif
