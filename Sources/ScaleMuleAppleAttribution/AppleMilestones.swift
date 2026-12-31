import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import StoreKit
import UIKit
import OSLog
#endif

/// An alternative to AppleInstallAttribution.activated() for apps with a
/// conversion schema. Use exactly one writer per app. Values must increase
/// with intent and must not encode identifiers or content.
@MainActor
public final class AppleMilestones {
    public enum Milestone: Int, Sendable {
        case open = 0, catalog = 1, checkout = 2, purchase = 3
    }
    public enum Schema: Sendable {
        case gifts, publication
    }

    private let schema: Schema
    private let defaults: UserDefaults
    private let prefix = "scalemule.appleAttribution.milestones."
    private var running = false
    private var requested = 0
    private var attempts = 0
    private var verifiedStart: Date?

    public init(schema: Schema, defaults: UserDefaults = .standard) {
        self.schema = schema
        self.defaults = defaults
    }

    static func window(age: TimeInterval) -> Int? {
        guard (0..<35 * 86400).contains(age) else { return nil }
        return age < 2 * 86400 ? 1 : age < 7 * 86400 ? 2 : 3
    }

    func reserve(_ value: Int, window: Int) -> Int? {
        let key = prefix + String(window)
        let highest = max(value, defaults.integer(forKey: key))
        defaults.set(highest, forKey: key)
        let reported = defaults.object(forKey: key + ".reported") as? Int ?? -1
        return highest > reported ? highest : nil
    }

    func acknowledge(_ value: Int, window: Int) {
        let key = prefix + String(window) + ".reported"
        defaults.set(max(value, defaults.integer(forKey: key)), forKey: key)
    }

    @available(iOS 16.1, *)
    @available(iOSApplicationExtension, unavailable)
    public func published() {
        guard schema == .publication else { return }
        submit(1)
    }

    @available(iOS 16.1, *)
    @available(iOSApplicationExtension, unavailable)
    public func record(_ milestone: Milestone) {
        guard schema == .gifts || milestone == .open else { return }
        submit(milestone.rawValue)
    }

    @available(iOS 16.1, *)
    @available(iOSApplicationExtension, unavailable)
    private func submit(_ value: Int) {
        #if os(iOS) && !targetEnvironment(macCatalyst) && !targetEnvironment(simulator) && !DEBUG
        guard !ProcessInfo.processInfo.isiOSAppOnMac,
              UIApplication.shared.applicationState == .active,
              let bundle = Bundle.main.bundleIdentifier,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        requested = max(requested, value)
        guard !running, attempts < 3 else { return }
        running = true
        Task {
            defer { running = false }
            do {
                if verifiedStart == nil {
                    attempts += 1
                    guard case .verified(let app) = try await AppTransaction.shared,
                          app.environment == .production, app.bundleID == bundle else { return }
                    let key = prefix + "start"
                    if let start = defaults.object(forKey: key) as? Date {
                        verifiedStart = start
                    } else {
                        let now = Date()
                        guard Registration.eligible(original: app.originalAppVersion, current: build,
                                                    age: now.timeIntervalSince(app.originalPurchaseDate)) else { return }
                        defaults.set(now, forKey: key)
                        verifiedStart = now
                    }
                    attempts = 0
                }
                guard let start = verifiedStart else { return }
                while UIApplication.shared.applicationState == .active,
                      let window = Self.window(age: Date().timeIntervalSince(start)) {
                    let value = reserve(requested, window: window)
                    requested = 0
                    guard let value else { return }
                    let coarse: SKAdNetwork.CoarseConversionValue
                    if value == 3 || (schema == .publication && value == 1) { coarse = .high }
                    else if value == 2 { coarse = .medium }
                    else { coarse = .low }
                    attempts += 1
                    try await SKAdNetwork.updatePostbackConversionValue(value, coarseValue: coarse, lockWindow: false)
                    acknowledge(value, window: window)
                    attempts = 0
                    if requested == 0 { return }
                }
            } catch {
                Logger(subsystem: bundle, category: "AppleAttribution")
                    .error("Apple milestone failed with code \((error as NSError).code)")
            }
        }
        #endif
    }
}
