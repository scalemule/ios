import XCTest
@testable import TapCactusKit

final class ReportingPolicyTests: XCTestCase {
    @MainActor func testPublisherLookupNeedsALiveRegionalLeaseAndNoChoice() async throws {
        @MainActor final class Host {
            var saved = false
            var eligibility: TapCactusPolicy.Eligibility = .consentOnly
        }
        let host = Host()
        let gate = TapCactusPolicy(hasSavedChoice: { host.saved }, eligibility: { host.eligibility })
        let end = Int(Date.now.timeIntervalSince1970) + 600
        let consent = ReportingRule(version: 1, revision: 10, mode: .consent, until: end, playback: false, regions: [])
        let regional = ReportingRule(version: 1, revision: 11, mode: .regional, until: end, playback: false, regions: ["US-CA"])
        XCTAssertNil(gate.regionalPolicy)
        gate.update(consent)
        XCTAssertNil(gate.regionalPolicy)
        let permission = gate.placementPermission(regional) { false }
        XCTAssertFalse(permission())
        gate.update(regional)
        let request = try XCTUnwrap(gate.regionalPolicy)
        XCTAssertEqual(request.regions, regional.regions)
        XCTAssertEqual(request.revision, regional.revision)
        XCTAssertEqual(request.expiresAt, Date(timeIntervalSince1970: Double(end)))
        XCTAssertFalse(gate.appliesRegionalDefault)
        host.eligibility = .reviewedAdult(region: "US-CA")
        XCTAssertTrue(gate.appliesRegionalDefault)
        XCTAssertFalse(permission(), "An obsolete presentation cannot start reporting")
        let existing = gate.placementPermission(regional) { false }
        XCTAssertTrue(existing())
        gate.invalidatePresentations()
        XCTAssertFalse(existing())
        XCTAssertTrue(gate.placementPermission(regional) { false }())
        host.saved = true
        XCTAssertNil(gate.regionalPolicy)
        XCTAssertFalse(gate.appliesRegionalDefault)
        host.saved = false
        gate.update(nil)
        XCTAssertNil(gate.regionalPolicy)
        XCTAssertFalse(gate.appliesRegionalDefault)
    }

    @MainActor func testFirstPlacementDoesNotDependOnPollOrder() async {
        let rule = ReportingRule(version: 1, revision: 3, mode: .regional,
                                 until: Int(Date.now.timeIntervalSince1970) + 600,
                                 playback: false, regions: ["US-CA"])
        for refreshFirst in [true, false] {
            let gate = TapCactusPolicy(hasSavedChoice: { false }, eligibility: { .reviewedAdult(region: "US-CA") })
            if refreshFirst { XCTAssertTrue(gate.update(rule)) }
            let first = gate.placementPermission(rule) { false }
            XCTAssertTrue(first())
            XCTAssertFalse(gate.update(rule), "An identical poll must not tear down the first display")
            XCTAssertTrue(first())
            XCTAssertTrue(gate.update(nil))
            XCTAssertFalse(first())
            XCTAssertFalse(gate.placementPermission(rule) { true }(), "Do not revive a revoked lease")
            XCTAssertTrue(gate.update(rule))
            XCTAssertFalse(first())
            XCTAssertTrue(gate.placementPermission(rule) { false }())
        }
        let optedOut = TapCactusPolicy(hasSavedChoice: { true }, eligibility: { .reviewedAdult(region: "US-CA") })
        XCTAssertFalse(optedOut.placementPermission(rule) { false }())
        let unreviewed = TapCactusPolicy(hasSavedChoice: { false })
        XCTAssertFalse(unreviewed.placementPermission(rule) { true }())
    }

    @MainActor func testFirstDecisionRespectsConsentAndAnEarlierFailedRefresh() async {
        let rule = ReportingRule(version: 1, revision: 4, mode: .consent,
                                 until: Int(Date.now.timeIntervalSince1970) + 600,
                                 playback: true, regions: [])
        let fresh = TapCactusPolicy(hasSavedChoice: { false })
        XCTAssertFalse(fresh.placementPermission(rule) { true }())
        let allowed = TapCactusPolicy()
        XCTAssertTrue(allowed.placementPermission(rule) { true }())
        let failed = TapCactusPolicy()
        XCTAssertFalse(failed.update(nil))
        XCTAssertFalse(failed.placementPermission(rule) { true }())
        XCTAssertTrue(failed.update(rule))
        XCTAssertTrue(failed.placementPermission(rule) { true }())
    }

    @MainActor func testWithdrawalAndVersioning() async {
        let gate = TapCactusPolicy()
        let rule = ReportingRule(version: 1, revision: 1, mode: .consent, until: Int(Date.now.timeIntervalSince1970)+100, playback: true, regions: [])
        XCTAssertFalse(gate.allows(rule, choice: true))
        XCTAssertTrue(gate.update(rule))
        XCTAssertFalse(gate.allows(rule, choice: nil))
        XCTAssertFalse(gate.allows(rule, choice: false))
        let ticket = gate.permission(rule) { true }
        XCTAssertTrue(ticket())
        XCTAssertFalse(gate.update(rule))
        XCTAssertTrue(ticket())
        XCTAssertTrue(gate.update(nil))
        XCTAssertFalse(ticket())
        XCTAssertTrue(gate.update(rule))
        XCTAssertFalse(ticket())
        XCTAssertFalse(gate.allows(rule, choice: true, at: Date(timeIntervalSince1970: Double(rule.until))))
        let stop = ReportingRule(version: 1, revision: 2, mode: .disabled, until: rule.until, playback: false, regions: [])
        gate.update(stop)
        XCTAssertFalse(gate.allows(stop, choice: true))
        gate.update(rule)
        XCTAssertFalse(gate.allows(rule, choice: true))
    }

    @MainActor func testUncertainAgeAndRegionNeverEnableDefaults() async {
        let rule = ReportingRule(version: 1, revision: 2, mode: .regional, until: Int(Date.now.timeIntervalSince1970)+100, playback: false, regions: ["US-CA"])
        for e: TapCactusPolicy.Eligibility in [.restricted, .consentOnly, .reviewedAdult(region: "US-CA"), .reviewedAdult(region: "US-NY")] {
            let gate = TapCactusPolicy(eligibility: { e })
            gate.update(rule)
            XCTAssertEqual(gate.allows(rule, choice: nil), e == .reviewedAdult(region: "US-CA"))
            XCTAssertFalse(gate.allows(rule, choice: false))
            XCTAssertEqual(gate.allows(rule, choice: true), e != .restricted)
        }
    }

    @MainActor func testCheckpointOnlyPreventsRollbackAndNeverGrantsConsent() async throws {
        let suite = "policy-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let end = Int(Date.now.timeIntervalSince1970) + 600
        let initial = ReportingRule(version: 1, revision: 4, mode: .consent, until: end, playback: false, regions: [])
        let stop = ReportingRule(version: 1, revision: 5, mode: .disabled, until: end, playback: false, regions: [])
        let gate = TapCactusPolicy(revisionScope: "one", storage: defaults)
        let sibling = TapCactusPolicy(revisionScope: "one", storage: defaults)
        let unopened = TapCactusPolicy(revisionScope: "one", storage: defaults)
        gate.update(initial)
        sibling.update(initial)
        let pending = gate.permission(initial) { true }
        XCTAssertTrue(pending())
        let retry = sibling.permission(initial) { true }
        XCTAssertTrue(retry())
        gate.update(stop)
        XCTAssertFalse(pending())
        XCTAssertFalse(retry())
        sibling.update(initial)
        unopened.update(initial)
        XCTAssertFalse(sibling.allows(initial, choice: true))
        XCTAssertFalse(unopened.allows(initial, choice: true))
        let relaunched = TapCactusPolicy(revisionScope: "one", storage: defaults)
        for revision in [4, 5, 6] {
            let proposed = ReportingRule(version: 1, revision: revision, mode: .consent, until: end, playback: false, regions: [])
            relaunched.update(proposed)
            XCTAssertEqual(relaunched.allows(proposed, choice: true), revision == 6)
            XCTAssertFalse(relaunched.allows(proposed, choice: nil))
        }
        let other = TapCactusPolicy(revisionScope: "two", storage: defaults)
        other.update(initial)
        XCTAssertTrue(other.allows(initial, choice: true))
        let cold = TapCactusPolicy(revisionScope: "two", storage: defaults)
        XCTAssertFalse(cold.allows(initial, choice: true))
        defaults.set("damaged", forKey: "TapCactus.policy.v1.two")
        let invalid = TapCactusPolicy(revisionScope: "two", storage: defaults)
        invalid.update(initial)
        XCTAssertFalse(invalid.allows(initial, choice: true))
    }

    @MainActor func testRegionalDefaultIsReversibleWithoutWritingAChoice() async throws {
        @MainActor final class Choices {
            var choice: Bool?
            var eligibility: TapCactusPolicy.Eligibility = .reviewedAdult(region: "US-CA")
        }
        let local = Choices()
        let gate = TapCactusPolicy(hasSavedChoice: { local.choice != nil }, eligibility: { local.eligibility })
        let end = Int(Date.now.timeIntervalSince1970) + 600
        let rule = ReportingRule(version: 1, revision: 1, mode: .regional, until: end, playback: false, regions: ["US-CA"])
        gate.update(rule)
        let ticket = gate.permission(rule) { local.choice }
        XCTAssertTrue(ticket())
        XCTAssertNil(local.choice)
        local.eligibility = .restricted
        XCTAssertFalse(ticket())
        local.eligibility = .consentOnly
        XCTAssertFalse(ticket())
        local.eligibility = .reviewedAdult(region: "US-CA")
        local.choice = false
        XCTAssertFalse(ticket())
        let next = ReportingRule(version: 1, revision: 2, mode: .consent, until: end, playback: false, regions: [])
        gate.update(next)
        XCTAssertFalse(gate.permission(next) { local.choice }())
        local.choice = nil
        XCTAssertFalse(ticket())
        XCTAssertFalse(gate.permission(next) { local.choice }())
        for bad in ["--","CA-","US--CA","us","US-*","USA","US-CA-X","日本","UK-4A52"] {
            XCTAssertFalse(ReportingRule(version: 1, revision: 3, mode: .regional, until: end, playback: false, regions: [bad]).valid(at: .now))
        }
    }
}
