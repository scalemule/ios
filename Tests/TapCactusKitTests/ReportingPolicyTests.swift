import XCTest
@testable import TapCactusKit

final class ReportingPolicyTests: XCTestCase {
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
            let gate = TapCactusPolicy { e }
            gate.update(rule)
            XCTAssertEqual(gate.allows(rule, choice: nil), e == .reviewedAdult(region: "US-CA"))
            XCTAssertFalse(gate.allows(rule, choice: false))
            XCTAssertEqual(gate.allows(rule, choice: true), e != .restricted)
        }
    }
}
