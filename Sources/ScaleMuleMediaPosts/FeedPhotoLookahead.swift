#if os(iOS)
import Foundation

/// One travel window shared by photos and videos. Positions are counted before
/// filtering by media type so a distant post cannot become an idle neighbor.
struct FeedPreparationBudget: Equatable {
    let distance: Int
    let videos: Int
    let renewals: Int

    init(rapid: Bool, lowPower: Bool, thermal: ProcessInfo.ThermalState) {
        switch thermal {
        case .critical:
            (distance, videos, renewals) = (0, 0, 0)
        case .serious:
            (distance, videos, renewals) = (2, 0, 0)
        case .fair:
            (distance, videos, renewals) = (3, 1, 1)
        case .nominal:
            (distance, videos, renewals) = lowPower ? (3, 1, 1) : (rapid ? 6 : 4, 2, 2)
        @unknown default:
            (distance, videos, renewals) = (2, 0, 0)
        }
    }
}

/// Shared cadence for native Social and custom authorized feeds.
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

    func budget(lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
                thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> FeedPreparationBudget {
        FeedPreparationBudget(rapid: rapid, lowPower: lowPower, thermal: thermal)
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

    func promote(_ neighbors: Set<Key>) {
        for key in neighbors { waiting.removeValue(forKey: key)?.cancel() }
    }
}
#endif
