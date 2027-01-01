import Foundation

/// Read exclusively from the publisher's scoped production Flag. It sets a ceiling,
/// never an opt-in. The host supplies the choice again for every presentation.
struct ReportingRule: Decodable, Equatable, Sendable {
    enum Mode: String, Decodable, Sendable { case disabled, consent, regional }
    let version: Int
    let revision: Int
    let mode: Mode
    let until: Int
    let playback: Bool
    let regions: [String]

    func valid(at now: Date) -> Bool {
        version == 1 && revision > 0 && Double(until) > now.timeIntervalSince1970 &&
        regions.count <= 100 && Set(regions).count == regions.count &&
        regions.allSatisfy { (2...8).contains($0.utf8.count) && $0.utf8.allSatisfy { (65...90).contains($0) || $0 == 45 } } &&
        ((mode == .regional) == !regions.isEmpty)
    }
}

/// Use one instance per publisher slot. No age, geography or reason for
/// the decision is included in a request. Unknown eligibility never defaults on.
@MainActor public final class TapCactusPolicy {
    public enum Eligibility: Equatable, Sendable {
        case restricted, consentOnly
        /// For adults only. The host must independently establish the lawful basis,
        /// jurisdiction and current notice before providing this value.
        case reviewedAdult(region: String)
    }

    private let eligibility: @MainActor @Sendable () -> Eligibility
    private let hasSavedChoice: @MainActor @Sendable () -> Bool
    private var newest: ReportingRule?
    private var active: ReportingRule?
    private var generation = UUID()
    private var deadline = ContinuousClock.now

    public init(hasSavedChoice: @escaping @MainActor @Sendable () -> Bool = { true },
                eligibility: @escaping @MainActor @Sendable () -> Eligibility = { .consentOnly }) {
        self.eligibility = eligibility
        self.hasSavedChoice = hasSavedChoice
    }

    @discardableResult
    func update(_ rule: ReportingRule?, at now: Date = .now) -> Bool {
        let previous = active
        let expired = previous != nil && ContinuousClock.now >= deadline
        if let rule, rule.valid(at: now),
           newest.map({ rule == $0 || rule.revision > $0.revision }) ?? true {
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
        guard let rule, active == rule, .now < deadline, rule.valid(at: now),
              rule.mode != .disabled, eligibility() != .restricted else { return false }
        if let choice { return choice }
        guard rule.mode == .regional, case .reviewedAdult(let region) = eligibility() else { return false }
        return rule.regions.contains(region)
    }

    func permission(_ rule: ReportingRule?, choice: @escaping @MainActor @Sendable () -> Bool?) -> @MainActor @Sendable () -> Bool {
        let id = generation
        return { [weak self] in
            guard let self, id == self.generation else { return false }
            return self.allows(rule, choice: self.hasSavedChoice() ? choice() : nil)
        }
    }
}
