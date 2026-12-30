import XCTest
@testable import ScaleMuleCore

final class AcquisitionRouteTests: XCTestCase {
    func testExhaustiveDiagnosticPolicy() {
        let options = [false, true]
        for debug in options {
            for google in options {
                for meta in options {
                    for gBound in options {
                        for mBound in options {
                            let route = AcquisitionRoute.diagnostic(
                                debugBuild: debug, firebaseRequested: google, metaRequested: meta,
                                firebaseBound: gBound, metaBound: mBound)
                            XCTAssertEqual(route == .firebaseDebug, debug && google && !meta && gBound)
                            XCTAssertEqual(route == .metaSandbox, debug && meta && !google && mBound)
                            XCTAssertEqual(route.fields["acquisition_source"], "unknown")
                            XCTAssertTrue(route.fields["meta_delivery"] == "off" || route.fields["google_delivery"] == "off")
                        }
                    }
                }
            }
        }
    }
}
