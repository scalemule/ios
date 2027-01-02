import XCTest
@testable import TapCactusKit

final class ReportingPolicyTests: XCTestCase {
    @MainActor func testGuestLeaseRequiresIndependentCurrentClearance() async throws {
        @MainActor final class State {
            var decision: Bool?
            var clearance: TapCactusPolicy.Eligibility = .consentOnly
        }
        let host = State()
        let gate = TapCactusPolicy(hasSavedChoice: { host.decision != nil }, eligibility: { host.clearance })
        let end = Int(Date.now.timeIntervalSince1970) + 1200
        let notice = TapCactusPolicy.GuestPolicy(revision: 12, since: end - 1800, until: end,
            noticeVersion: 12, noticeSHA256: String(repeating: "a", count: 64))
        var rule = ReportingRule(version: 1, revision: 12, mode: .consent, until: end,
                                 playback: false, regions: [], guest: notice)
        let old = gate.placementPermission(rule) { host.decision }
        XCTAssertEqual(gate.guestPolicy, notice)
        XCTAssertFalse(old())
        host.clearance = .reviewedAdult(region: "US")
        XCTAssertFalse(old())
        gate.invalidatePresentations()
        host.clearance = .reviewedGuest(notice)
        XCTAssertFalse(old())
        let fresh = gate.permission(rule) { host.decision }
        XCTAssertTrue(fresh())
        XCTAssertTrue(gate.appliesBasicDefault)
        XCTAssertFalse(gate.appliesRegionalDefault)
        XCTAssertNil(host.decision)
        host.decision = false
        XCTAssertNil(gate.guestPolicy)
        XCTAssertFalse(gate.appliesBasicDefault)
        XCTAssertFalse(fresh())
        host.decision = nil
        rule = ReportingRule(version: 1, revision: 13, mode: .disabled, until: end, playback: false, regions: [])
        gate.update(rule)
        XCTAssertFalse(fresh())
        XCTAssertNil(gate.guestPolicy)
        XCTAssertFalse(gate.permission(rule) { true }())
        let later = TapCactusPolicy.GuestPolicy(revision: 14, since: end - 1800, until: end,
            noticeVersion: 13, noticeSHA256: String(repeating: "b", count: 64))
        let changed = ReportingRule(version: 1, revision: 14, mode: .consent, until: end,
                                    playback: false, regions: [], guest: later)
        gate.update(changed)
        XCTAssertFalse(gate.permission(changed) { host.decision }())
        for mode in [ReportingRule.Mode.disabled, .regional, .consent] {
            var invalid = ReportingRule(version: 1, revision: 14, mode: mode, until: end, playback: false,
                                        regions: mode == .regional ? ["US"] : [], guest: notice)
            XCTAssertFalse(invalid.valid(at: .now))
            invalid.guest = later
            XCTAssertEqual(invalid.valid(at: .now), mode == .consent)
        }
    }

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

#if os(iOS)
extension ReportingPolicyTests {
    @MainActor func testCancelledRefreshCannotMaskDisableAndOldTicketsCannotRevive() async throws {
        let state = TapCactusSlot.DeliveryState()
        let decision = try JSONDecoder().decode(TapCactusSlot.Decision.self,
            from: Data(#"{"version":2,"mode":"network"}"#.utf8))
        let first = state.begin()
        XCTAssertEqual(state.commit(decision, for: first), true)
        XCTAssertEqual(state.recent(), decision)
        XCTAssertNil(state.recent(at: ContinuousClock.now.advanced(by: .seconds(2))))
        let pending = state.ticket(for: decision)
        let original = state.generation
        let revocation = state.begin()
        _ = state.begin() // Later refresh cancelled without committing.
        XCTAssertEqual(state.commit(nil, for: revocation), true)
        XCTAssertNil(state.recent())
        XCTAssertFalse(pending())
        XCTAssertNil(state.commit(decision, for: first))
        XCTAssertEqual(state.commit(decision, for: state.begin()), true)
        XCTAssertNotEqual(original, state.generation)
        XCTAssertFalse(pending())
        let candidate = state.ticket(for: decision)
        let same = state.generation
        XCTAssertEqual(state.commit(decision, for: state.begin()), false)
        XCTAssertEqual(state.generation, same)
        state.retire() // Same decision after expiry of a policy lease.
        XCTAssertNotEqual(state.generation, same)
        XCTAssertFalse(candidate())
    }

    @MainActor func testInlineModeRequiresMatchingOpportunityAndFreshDecision() async throws {
        let state = TapCactusSlot.DeliveryState()
        XCTAssertEqual(state.mode, .off)
        var decision = try JSONDecoder().decode(TapCactusSlot.Decision.self,
            from: Data(#"{"version":2,"mode":"network","opportunities":["rewarded"]}"#.utf8))
        XCTAssertEqual(decision.modeForInline, .automatic)
        let older = state.begin()
        XCTAssertEqual(state.commit(decision, for: state.begin()), true)
        let first = state.ticket(for: decision)
        XCTAssertTrue(first())
        XCTAssertEqual(state.commit(decision, for: state.begin()), false)
        XCTAssertTrue(first())
        decision.inlineMode = .rewarded
        XCTAssertFalse(state.ticket(for: decision)())
        XCTAssertEqual(state.commit(decision, for: state.begin()), true)
        XCTAssertEqual(state.mode, .rewarded)
        XCTAssertFalse(first())
        let video = state.ticket(for: decision)
        XCTAssertTrue(video())
        XCTAssertNil(state.commit(nil, for: older))
        XCTAssertTrue(video())
        XCTAssertEqual(state.commit(nil, for: state.begin()), true)
        XCTAssertFalse(video())
        XCTAssertEqual(state.mode, .off)
        XCTAssertEqual(state.commit(decision, for: state.begin()), true)
        XCTAssertFalse(video())
        decision.inlineMode = .playable
        XCTAssertEqual(decision.modeForInline, .off)
        decision.opportunities = ["playable"]
        XCTAssertEqual(decision.modeForInline, .playable)
        decision.inlineMode = .off
        XCTAssertEqual(decision.modeForInline, .off)
        XCTAssertThrowsError(try JSONDecoder().decode(TapCactusSlot.Decision.self,
            from: Data(#"{"version":2,"mode":"network","inlineMode":"autoplay"}"#.utf8)))
    }
}
#endif
