import XCTest
@testable import ScaleMuleInstallMeasurement

final class InstallMeasurementTests: XCTestCase {
    func testExpiredUpgradeAndRetryLimits() throws {
        let date = Date()
        var pending = InstallMeasurement.Pending(date: date, build: "51")
        XCTAssertFalse(pending.valid(at: date, build: "52"))
        XCTAssertFalse(pending.valid(at: date.addingTimeInterval(86400), build: "51"))
        XCTAssertFalse(pending.valid(at: date.addingTimeInterval(-10), build: "51"))
        XCTAssertTrue(pending.reserve(at: date))
        XCTAssertFalse(pending.reserve(at: date.addingTimeInterval(2)))
        for _ in 1..<5 {
            let next = try XCTUnwrap(pending.next)
            XCTAssertTrue(pending.reserve(at: next))
        }
        XCTAssertFalse(pending.valid(at: date.addingTimeInterval(7200), build: "51"))
        let data = try JSONEncoder().encode(pending)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(keys.keys), ["date", "build", "next", "attempts"])
    }

    @MainActor func testOnlyCurrentOriginalPurchase() async {
        let date = Date()
        XCTAssertTrue(InstallMeasurement.eligibleStorePurchase(originalBuild: "50", currentBuild: "50", purchased: date, opened: date))
        XCTAssertFalse(InstallMeasurement.eligibleStorePurchase(originalBuild: "49", currentBuild: "50", purchased: date, opened: date))
        XCTAssertFalse(InstallMeasurement.eligibleStorePurchase(originalBuild: "50", currentBuild: "50",
            purchased: date.addingTimeInterval(-100000), opened: date))
    }

    @MainActor func testMinimalInstallEnvelope() async throws {
        let anonymous = UUID()
        func body(_ id: UUID) -> [String: Any]? {
            InstallMeasurement.body(anonymousID: anonymous.uuidString, advertisingID: id,
                bundleID: "org.example.ios", version: "1.0.3", build: "55", os: "26.1", distribution: .sandbox, date: Date())
        }
        XCTAssertNil(body(anonymous))
        let fields = try XCTUnwrap(body(UUID()))
        XCTAssertEqual(fields["distribution"] as? String, "sandbox")
        XCTAssertEqual(Set(fields.keys), ["first_open", "os_version", "app_version", "app_build", "bundle_id",
            "distribution", "anonymous_id", "advertising_id", "advertiser_tracking_enabled", "application_tracking_enabled"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(fields))
        let request = try InstallMeasurement.request(fields: fields, apiKey: UUID().uuidString)
        XCTAssertEqual(request.url?.absoluteString, "https://measure.scalemule.com/v1/attribution/ios/installs")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.url?.query)
    }

    @MainActor func testRetryNeedsAPositiveReceipt() async {
        let valid = Data(#"{"success":true,"data":{"recorded":true}}"#.utf8)
        XCTAssertEqual(InstallMeasurement.outcome(status: 200, response: valid), .recorded)
        XCTAssertEqual(InstallMeasurement.outcome(status: 403, response: valid), .rejected)
        XCTAssertEqual(InstallMeasurement.outcome(status: 503, response: valid), .unconfirmed)
        XCTAssertEqual(InstallMeasurement.outcome(status: 200, response: Data()), .unconfirmed)
        XCTAssertTrue(InstallMeasurement.finished(status: 200, response: valid))
        XCTAssertFalse(InstallMeasurement.finished(status: 200, response: Data()))
        XCTAssertFalse(InstallMeasurement.finished(status: 429, response: valid))
        XCTAssertFalse(InstallMeasurement.finished(status: 503, response: valid))
        XCTAssertTrue(InstallMeasurement.finished(status: 403, response: Data()))
    }
}
