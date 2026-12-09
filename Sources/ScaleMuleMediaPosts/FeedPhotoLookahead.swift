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
#endif
