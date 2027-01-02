import Foundation

/// Read exclusively from the publisher's scoped production Flag. It sets a ceiling,
/// never an opt-in. The host supplies the choice again for every presentation.
struct ReportingRule: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case disabled, consent, regional }
    let version: Int
    let revision: Int
    let mode: Mode
    let until: Int
    let playback: Bool
    let regions: [String]
    // Older clients read this as consent-only. Never grant an adult scope to
    // a guest, or combine an anonymous audience with regional targeting.
    var guest: TapCactusPolicy.GuestPolicy? = nil

    func valid(at now: Date) -> Bool {
        if let guest {
            guard mode == .consent, guest.revision == revision, guest.until == until,
                  guest.since > 0, guest.since < until, guest.noticeVersion > 0,
                  guest.noticeSHA256.utf8.count == 64,
                  guest.noticeSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return false }
        }
        return version == 1 && revision > 0 && Double(until) > now.timeIntervalSince1970 &&
        regions.count <= 100 && Set(regions).count == regions.count &&
        regions.allSatisfy(Self.regionCode) &&
        ((mode == .regional) == !regions.isEmpty)
    }

    // Exact country or subdivision, no prefix matching or implicit country fallback.
    private static func regionCode(_ code: String) -> Bool {
        let parts = code.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let country = parts.first,
              country.utf8.count == 2, country.utf8.allSatisfy({ (65...90).contains($0) })
        else { return false }
        return parts.dropFirst().allSatisfy {
            (1...3).contains($0.utf8.count) &&
            $0.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) }
        }
    }
}

/// Use one instance per publisher slot. No age, geography or reason for
/// the decision is included in a request. A flag alone never authorizes reporting.
@MainActor public final class TapCactusPolicy {
    public enum Eligibility: Equatable, Sendable {
        case restricted, consentOnly
        /// For adults only. The host must independently establish the lawful basis,
        /// jurisdiction and current notice before providing this value.
        case reviewedAdult(region: String)
        /// Requires independent publisher clearance explicitly covering guests
        /// without an age or regional signal. This is never an adult assertion.
        case reviewedGuest(GuestPolicy)
    }

    /// An offer to check a particular published notice. Do not echo it as
    /// clearance. Verify coverage separately, including older installations.
    public struct GuestPolicy: Codable, Equatable, Sendable {
        public let revision: Int
        public let since: Int
        public let until: Int
        public let noticeVersion: Int
        public let noticeSHA256: String
    }

    public var guestPolicy: GuestPolicy? {
        guard !hasSavedChoice(), let rule = active, let scope = rule.guest,
              reconcile(), newest == rule, .now < deadline, rule.valid(at: .now),
              Double(scope.since) <= Date.now.timeIntervalSince1970 else { return nil }
        return scope
    }

    /// A withdrawal or expired lease also clears the displayed default.
    public var appliesBasicDefault: Bool {
        !hasSavedChoice() && allows(active, choice: nil)
    }

    /// Public configuration for an independent publisher-side eligibility
    /// check. Contains no information about the player and grants no permission.
    public struct RegionalPolicy: Equatable, Sendable {
        public let revision: Int
        public let regions: [String]
        public let expiresAt: Date
    }

    /// Available only while the live lease is valid and no preference exists.
    /// Compare again after async work and before using any cached clearance.
    /// A checkpoint by itself can never authorize an audience.
    public var regionalPolicy: RegionalPolicy? {
        guard !hasSavedChoice(), let rule = active, rule.mode == .regional,
              reconcile(), newest == rule, .now < deadline, rule.valid(at: .now) else { return nil }
        return RegionalPolicy(revision: rule.revision, regions: rule.regions,
                              expiresAt: Date(timeIntervalSince1970: Double(rule.until)))
    }

    /// For the publisher's privacy UI. Placement-level controls can narrow
    /// this further. A saved choice is never presented as a regional default.
    public var appliesRegionalDefault: Bool {
        regionalPolicy != nil && allows(active, choice: nil)
    }

    /// Revoke tickets when the publisher's authorization changes independently
    /// of the flag, including a change of signed-in account. The live rule and
    /// preference remain untouched. Renew existing eligibility without calling
    /// this when the same authorization continues without interruption.
    public func invalidatePresentations() {
        generation = UUID()
    }

    private let eligibility: @MainActor @Sendable () -> Eligibility
    private let hasSavedChoice: @MainActor @Sendable () -> Bool
    private var newest: ReportingRule?
    private let revisionKey: String?
    private let storage: UserDefaults
    private var active: ReportingRule?
    private var observed = false
    private var generation = UUID()
    private var deadline = ContinuousClock.now

    /// A stable, publisher-scoped configuration name (never a person or device).
    /// Persist only the published rule as an anti-rollback checkpoint. A cold
    /// launch still needs a live policy and a fresh, independent authorization.
    public init(revisionScope: String? = nil, storage: UserDefaults = .standard,
                hasSavedChoice: @escaping @MainActor @Sendable () -> Bool = { true },
                eligibility: @escaping @MainActor @Sendable () -> Eligibility = { .consentOnly }) {
        self.eligibility = eligibility
        self.hasSavedChoice = hasSavedChoice
        self.storage = storage
        revisionKey = revisionScope.map { "TapCactus.policy.v1." + $0 }
    }

    // A sibling slot can revoke this lease. Always compare shared and local
    // versions on the main actor, including before an already scheduled retry.
    private func reconcile() -> Bool {
        guard let revisionKey else { return true }
        guard let stored = storage.object(forKey: revisionKey) else { return newest == nil }
        guard let data = stored as? Data,
              let rule = try? JSONDecoder().decode(ReportingRule.self, from: data),
              rule.valid(at: Date(timeIntervalSince1970: 0)),
              newest.map({ rule == $0 || rule.revision > $0.revision }) ?? true
        else { return false }
        newest = rule
        return true
    }

    @discardableResult
    func update(_ rule: ReportingRule?, at now: Date = .now) -> Bool {
        observed = true
        let previous = active
        let expired = previous != nil && ContinuousClock.now >= deadline
        if reconcile(), let rule, rule.valid(at: now),
           newest.map({ rule == $0 || rule.revision > $0.revision }) ?? true {
            if let revisionKey, rule != newest {
                guard let data = try? JSONEncoder().encode(rule) else {
                    active = nil
                    generation = UUID()
                    return true
                }
                storage.set(data, forKey: revisionKey)
            }
            newest = rule
            active = rule
            deadline = .now.advanced(by: .seconds(150))
        } else {
            active = nil
        }
        if expired || previous != active { generation = UUID() }
        return expired || previous != active
    }

    func allows(_ rule: ReportingRule?, choice: Bool?, at now: Date = .now) -> Bool {
        guard let rule, reconcile(), newest == rule, active == rule, .now < deadline, rule.valid(at: now),
              rule.mode != .disabled else { return false }
        let scope = eligibility()
        guard scope != .restricted else { return false }
        if let choice { return choice }
        if case .reviewedGuest(let approved) = scope {
            return rule.guest == approved && Double(approved.since) <= now.timeIntervalSince1970
        }
        guard rule.mode == .regional, case .reviewedAdult(let region) = scope else { return false }
        return rule.regions.contains(region)
    }

    /// A placement and the independent refresh can race at launch. Both read the
    /// same publisher flag. Use the first live decision before routing the ad,
    /// without needing a second round trip. After any observation (even a failed
    /// refresh) only the independent refresh may renew or replace the lease.
    /// A delayed placement must never reopen a stopped or expired policy.
    func placementPermission(_ rule: ReportingRule?, choice: @escaping @MainActor @Sendable () -> Bool?) -> @MainActor @Sendable () -> Bool {
        if !observed { update(rule) }
        return permission(rule, choice: choice)
    }

    func permission(_ rule: ReportingRule?, choice: @escaping @MainActor @Sendable () -> Bool?) -> @MainActor @Sendable () -> Bool {
        let id = generation
        return { [weak self] in
            guard let self, id == self.generation else { return false }
            return self.allows(rule, choice: self.hasSavedChoice() ? choice() : nil)
        }
    }
}
