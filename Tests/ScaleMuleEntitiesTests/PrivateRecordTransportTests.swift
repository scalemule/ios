import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleEntities

final class PrivateRecordTransportTests: XCTestCase {
    func testPrivateWritesUseSeparatePathsAndPreserveRevisionAndCommand() async throws {
        let (app, _) = createTestClient()
        try await app.sessionManager.setCredentials(CredentialSet(
            sessionToken: UUID().uuidString, sessionExpiresAt: Date().addingTimeInterval(3600)))
        let paths: [PrivateRecordDomain: String] = [
            .veterinary: "/v1/health/veterinary/passports",
            .policies: "/v1/insurance/policies/wallets",
            .claims: "/v1/insurance/claims/wallets"
        ]
        for domain in PrivateRecordDomain.allCases {
            let base = try XCTUnwrap(paths[domain])
            let scope = try XCTUnwrap(UUID(uuidString: EntityRecord.newID()))
            let entry = try XCTUnwrap(UUID(uuidString: EntityRecord.newID()))
            let command = EntityRecord.newID()
            let records = PrivateRecordsService(client: app.client, domain: domain)
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.httpMethod, "DELETE")
                let path = base + "/" + scope.uuidString.lowercased() + "/entries/" + entry.uuidString.lowercased()
                XCTAssertEqual(request.url?.path, path)
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"4\"")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Idempotency-Key"), command)
                return TestFixtures.envelopedResponse(json: """
                    {"id":"\(entry.uuidString)","revision":5,"etag":"\(EntityRecord.newID())"}
                    """)
            }
            let result = await records.remove(scope: scope, id: entry, revision: 4, command: command)
            XCTAssertEqual(assertApiSuccess(result)?.id, entry)
        }
    }
}
