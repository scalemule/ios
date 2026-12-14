import Foundation
import XCTest
@testable import ScaleMuleCommerce

final class CommercePrivacyTests: XCTestCase {
    func testBundledReasonsForCatalogueTimerArtworkFilesAndReceiptPreferences() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        let manifest = try XCTUnwrap(plist as? [String: Any])
        let entries = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        for (category, reason) in [("SystemBootTime", "35F9.1"), ("FileTimestamp", "C617.1"), ("UserDefaults", "CA92.1")] {
            let entry = try XCTUnwrap(entries.first {
                $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategory" + category
            })
            let reasons = try XCTUnwrap(entry["NSPrivacyAccessedAPITypeReasons"] as? [String])
            XCTAssertTrue(reasons.contains(reason), "Missing reason for \(category)")
        }
    }
}
