import Foundation

#if os(iOS) && !targetEnvironment(macCatalyst)
import OSLog
import StoreKit
import UIKit
#endif

/// Optional for advertised iPhone apps that own their conversion value schema.
/// This is a request to Apple. Acceptance does not establish a paid install.
@MainActor
public enum AppleInstallAttribution {
    private static let registration = Registration()

    /// Call on active scene transitions. Never run alongside another conversion writer.
    @available(iOS 16.1, *)
    @available(iOSApplicationExtension, unavailable)
    public static func activated() {
        #if os(iOS) && !targetEnvironment(macCatalyst) && !targetEnvironment(simulator) && !DEBUG
        guard !ProcessInfo.processInfo.isiOSAppOnMac,
              UIApplication.shared.applicationState == .active,
              let bundle = Bundle.main.bundleIdentifier,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        let defaults = UserDefaults.standard
        let key = "scalemule.appleAttribution.open.completed"
        guard !defaults.bool(forKey: key), registration.begin() else { return }
        Task {
            var completed = false
            defer {
                registration.finish()
                if completed { defaults.set(true, forKey: key) }
            }
            do {
                // Do not refresh, prompt for an account, or send a receipt off device.
                guard case .verified(let app) = try await AppTransaction.shared,
                      app.environment == .production, app.bundleID == bundle else { return }
                guard Registration.eligible(original: app.originalAppVersion, current: build,
                                            age: Date().timeIntervalSince(app.originalPurchaseDate)) else { return }
                guard UIApplication.shared.applicationState == .active else { return }
                try await SKAdNetwork.updatePostbackConversionValue(
                    0, coarseValue: .low, lockWindow: false
                )
                completed = true
            } catch {
                Logger(subsystem: bundle, category: "AppleAttribution")
                    .error("Apple install registration failed with code \((error as NSError).code)")
            }
        }
        #endif
    }
}

// Main-actor isolation serializes scene callbacks through the asynchronous update.
@MainActor
final class Registration {
    private var inFlight = false
    private var attempts = 0

    static func eligible(original: String, current: String, age: TimeInterval) -> Bool {
        !original.isEmpty && original == current && (-300..<86400).contains(age)
    }

    func begin() -> Bool {
        guard !inFlight, attempts < 3 else { return false }
        attempts += 1
        inFlight = true
        return true
    }

    func finish() { inFlight = false }
}
