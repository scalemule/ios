import XCTest
import CoreGraphics
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleAuth
@testable import ScaleMuleStorage
@testable import ScaleMulePhotos
@testable import ScaleMuleProfiles

/// The crop a person chooses, and a public picture that is not a profile
/// photo (a workspace's logo).
final class PublicPictureTests: XCTestCase {
    typealias Fixture = ProfilePhotoServiceTests

    // MARK: - Crop

    func testCenteredSquareTakesTheMiddleOfAWideAndATallPicture() {
        let wide = ProfilePhotoCrop.centeredSquare(in: CGSize(width: 2000, height: 1000))
        XCTAssertEqual(wide.pixelRect(in: CGSize(width: 2000, height: 1000)), CGRect(x: 500, y: 0, width: 1000, height: 1000))
        let tall = ProfilePhotoCrop.centeredSquare(in: CGSize(width: 900, height: 1500))
        XCTAssertEqual(tall.pixelRect(in: CGSize(width: 900, height: 1500)), CGRect(x: 0, y: 300, width: 900, height: 900))
        XCTAssertTrue(ProfilePhotoCrop.centeredSquare(in: CGSize(width: 640, height: 640)).isIdentity)
    }

    func testTheSameChoiceCutsAPreviewAndTheFullPictureAlike() throws {
        // Chosen on a 1600 px preview, applied to the 4000 px picture.
        let crop = ProfilePhotoCrop(rect: CGRect(x: 0.25, y: 0.1, width: 0.4, height: 0.8))
        let preview = try XCTUnwrap(crop.pixelRect(in: CGSize(width: 1600, height: 800)))
        let full = try XCTUnwrap(crop.pixelRect(in: CGSize(width: 4000, height: 2000)))
        XCTAssertEqual(preview, CGRect(x: 400, y: 80, width: 640, height: 640))
        XCTAssertEqual(full, CGRect(x: 1000, y: 200, width: 1600, height: 1600))
    }

    /// A square chosen on a preview (3000 x 2001 shown at 1600 x 1067) falls
    /// between pixels of the full picture; what is cut is still an exact
    /// square, inside it.
    func testTheCutIsAnExactSquareWhenTheChoiceFallsBetweenPixels() throws {
        for size in [CGSize(width: 3000, height: 2001), CGSize(width: 4032, height: 3024), CGSize(width: 2001, height: 3000)] {
            // The preview is the picture at 1600 px, its short side rounded.
            let scale = 1600 / max(size.width, size.height)
            let preview = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            let crop = ProfilePhotoCrop.centeredSquare(in: preview)
            let square = try XCTUnwrap(crop.squarePixelRect(in: size))
            XCTAssertEqual(square.width, square.height, "\(size)")
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(square), "\(size)")
            XCTAssertEqual(square.minX, square.minX.rounded())
            XCTAssertEqual(square.minY, square.minY.rounded())
            XCTAssertLessThanOrEqual(abs(square.width - min(size.width, size.height)), 2, "\(size)")
        }
        let zoomed = ProfilePhotoCrop(rect: CGRect(x: 0.3333, y: 0.2, width: 0.25, height: 0.3745))
        let square = try XCTUnwrap(zoomed.squarePixelRect(in: CGSize(width: 3000, height: 2001)))
        XCTAssertEqual(square.width, square.height)
    }

    func testPixelRectStaysInsideThePictureAndRefusesNothing() {
        let over = ProfilePhotoCrop(rect: CGRect(x: 0.8, y: 0.8, width: 0.5, height: 0.5))
        XCTAssertEqual(over.pixelRect(in: CGSize(width: 100, height: 100)), CGRect(x: 80, y: 80, width: 20, height: 20))
        XCTAssertNil(ProfilePhotoCrop(rect: CGRect(x: 0, y: 0, width: 0, height: 1)).pixelRect(in: CGSize(width: 100, height: 100)))
        XCTAssertNil(ProfilePhotoCrop(rect: CGRect(x: 2, y: 2, width: 0.5, height: 0.5)).pixelRect(in: CGSize(width: 100, height: 100)))
        XCTAssertNil(ProfilePhotoCrop().pixelRect(in: .zero))
        XCTAssertNil(ProfilePhotoCrop(rect: CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)).pixelRect(in: CGSize(width: 100, height: 100)))
    }

    // MARK: - A public picture

    private func makeService() async -> ProfilePhotoService {
        let (app, session) = createTestClient()
        try? await app.sessionManager.setCredentials(CredentialSet(sessionToken: "sess_123", sessionExpiresAt: Date().addingTimeInterval(3600)))
        let storage = StorageService(
            client: app.client,
            conditions: NetworkConditions(fixed: NetworkSnapshot(interface: .wifi, isExpensive: false, isConstrained: false, measuredUplinkMbps: nil)),
            s3Session: session,
            resumeDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("sm-pictures-\(UUID().uuidString)"),
            retryDelays: [0, 0, 0]
        )
        let photos = PhotosService(client: app.client, storage: storage)
        photos.publicRenditionPollDelays = [0, 0, 0]
        return ProfilePhotoService(auth: AuthService(app: app), photos: photos, app: app)
    }

    private static func logoURL(side: Int) -> String {
        "https://cdn-public.scalemule.com/\(Fixture.appId)/anonymous/photos/\(Fixture.newPhotoId)/w\(side)_h\(side)_cover_q85_jpeg.jpg"
    }

    func testAPublicPictureIsUploadedAndItsLinkReturnedWithoutTouchingTheProfile() async {
        let service = await makeService()
        var calls: [String] = []
        MockURLProtocol.requestHandler = { request in
            let url = request.url!
            if let ack = Fixture.telemetry(url) { return ack }
            calls.append("\(request.httpMethod!) \(url.path)")
            if url.host == "s3.test" { return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data()) }
            switch url.path {
            case "/v1/storage/signed-url/upload":
                XCTAssertEqual(self.bodyJSON(request)?["visibility"] as? String, "anonymous_visible")
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"file_id":"file-1","upload_url":"https://s3.test/x","completion_token":"t"}}"#)
            case "/v1/storage/signed-url/complete":
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"file_id":"file-1","filename":"picture.jpg","size_bytes":6,"content_type":"image/jpeg","visibility":"anonymous_visible"}}"#)
            case "/v1/photos/register":
                return TestFixtures.mockResponse(statusCode: 201, json: "{\"success\": true, \"data\": \(Fixture.photoJSON)}")
            case "/v1/photos/public/\(Fixture.newPhotoId)/manifest":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "rendition" }?.value, "w512_h512_cover_q85_jpeg")
                return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\":true,\"data\":{\"photo_id\":\"\(Fixture.newPhotoId)\",\"ready\":true,\"url\":\"\(Self.logoURL(side: 512))\",\"width\":512,\"height\":512}}")
            default:
                XCTFail("Unexpected \(url.path)")
                return TestFixtures.mockResponse(statusCode: 404, json: #"{"success":false}"#)
            }
        }
        let link = assertApiSuccess(await service.uploadPublicPicture(Fixture.sampleJPEG()))
        XCTAssertEqual(link?.absoluteString, Self.logoURL(side: 512))
        XCTAssertFalse(calls.contains { $0.hasSuffix("/v1/auth/profile") }, "a logo is not the person's profile photo")
    }

    func testAPictureWithNoLinkIsNotLeftBehind() async {
        let service = await makeService()
        var deleted = false
        MockURLProtocol.requestHandler = { request in
            let url = request.url!
            if let ack = Fixture.telemetry(url) { return ack }
            if url.host == "s3.test" { return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data()) }
            switch url.path {
            case "/v1/storage/signed-url/upload":
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"file_id":"file-1","upload_url":"https://s3.test/x","completion_token":"t"}}"#)
            case "/v1/storage/signed-url/complete":
                return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"file_id":"file-1","filename":"picture.jpg","size_bytes":6,"content_type":"image/jpeg","visibility":"anonymous_visible"}}"#)
            case "/v1/photos/register":
                return TestFixtures.mockResponse(statusCode: 201, json: "{\"success\": true, \"data\": \(Fixture.photoJSON)}")
            case "/v1/photos/public/\(Fixture.newPhotoId)/manifest":
                return TestFixtures.mockResponse(statusCode: 404, json: #"{"success":false,"error":{"code":"PHOTO_NOT_FOUND","message":"Photo not found"}}"#)
            case "/v1/photos/\(Fixture.newPhotoId)":
                XCTAssertEqual(request.httpMethod, "DELETE")
                deleted = true
                return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            default:
                XCTFail("Unexpected \(url.path)")
                return TestFixtures.mockResponse(statusCode: 404, json: #"{"success":false}"#)
            }
        }
        _ = assertApiFailure(await service.uploadPublicPicture(Fixture.sampleJPEG()))
        XCTAssertTrue(deleted)
    }

    func testAnUnreadablePictureIsRefusedBeforeAnyUpload() async {
        let service = await makeService()
        MockURLProtocol.requestHandler = { request in
            XCTFail("nothing is sent for an unreadable picture: \(request.url!.path)")
            return TestFixtures.mockResponse(statusCode: 500, json: #"{"success":false}"#)
        }
        let error = assertApiFailure(await service.uploadPublicPicture(Data("not a picture".utf8)))
        XCTAssertEqual(error?.rawCode, "unreadable_image")
    }
}
