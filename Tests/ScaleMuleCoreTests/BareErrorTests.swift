import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore

/// Every way a service says no keeps its own code, so an app can act on it.
final class BareErrorTests: XCTestCase {
    private struct Anything: Sendable, Decodable {}

    private func refusal(_ json: String, status: Int = 409) async -> ApiError? {
        let (app, _) = createTestClient()
        MockURLProtocol.requestHandler = { _ in TestFixtures.mockResponse(statusCode: status, json: json) }
        let answer: ApiResponse<Anything> = await app.client.request(RequestOptions(method: .get, path: "/v1/x", credential: .none))
        guard case .failure(let error) = answer else { return nil }
        return error
    }

    func testAnErrorWithNothingAroundItKeepsItsCode() async {
        let error = await refusal("{\"error\": {\"code\": \"GROUP_FULL\", \"message\": \"Разходката е пълна.\"}}")
        XCTAssertEqual(error?.rawCode, "GROUP_FULL")
        XCTAssertEqual(error?.message, "Разходката е пълна.")
        XCTAssertEqual(error?.statusCode, 409)
    }

    func testTheUsualShapesReadAsBefore() async {
        let wrapped = await refusal("{\"success\": false, \"error\": {\"code\": \"QUIZ_CLOSED\", \"message\": \"Closed.\"}}")
        XCTAssertEqual(wrapped?.rawCode, "QUIZ_CLOSED")
        let flat = await refusal("{\"error\": \"Nope\", \"code\": \"OLD_STYLE\"}")
        XCTAssertEqual(flat?.rawCode, "OLD_STYLE")
        let none = await refusal("<html>", status: 403)
        XCTAssertEqual(none?.code, .forbidden)
    }
}
