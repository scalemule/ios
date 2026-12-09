#if os(iOS)
import XCTest
import SwiftUI
import ScaleMule
import ScaleMuleTestHelpers

@available(iOS 17.0, *)
@MainActor
final class SocialFeedScreenTests: XCTestCase {
    func testNewConsumerLoadsMediaAndAdvancesTheCursorWithoutAppCallbacks() async throws {
        let (app, _) = createTestClient()
        let session = SocialAppSession(app: app)
        let viewer = UUID().uuidString
        let ids = (0..<4).map { _ in UUID().uuidString }
        let first = expectation(description: "first Social page")
        let next = expectation(description: "next cursor requested while the first post is visible")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 540, height: 1080), format: format)
            .jpegData(withCompressionQuality: 0.8) { context in
                context.cgContext.setFillColor(UIColor.red.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 540, height: 1080))
            }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/v1/social/feed" {
                let before = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "before" }?.value
                if let before { XCTAssertEqual(before, ids[1]); next.fulfill() } else { first.fulfill() }
                let posts = (before == nil ? ids.prefix(2) : ids.suffix(2)).map { id in
                    ["id": id, "user_id": viewer, "media_ids": [id], "visibility": "public",
                     "created_at": "2026-12-08T10:00:00Z", "metadata": ["kind": "photo"]] as [String: Any]
                }
                var page: [String: Any] = ["posts": posts, "as_of": 100]
                if before == nil { page["next_cursor"] = ids[1] }
                let data = try JSONSerialization.data(withJSONObject: page)
                return TestFixtures.envelopedResponse(json: String(decoding: data, as: UTF8.self))
            }
            if url.path.hasSuffix("/transform") {
                return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                      headerFields: ["Content-Type": "image/jpeg"])), bytes)
            }
            return TestFixtures.envelopedResponse(json: "null")
        }

        let screen = SocialFeedScreen(session: session, viewerID: viewer)
        let host = UIHostingController(rootView: screen.environment(\.scenePhase, .active))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; MockURLProtocol.requestHandler = nil }
        await fulfillment(of: [first, next], timeout: 6)
        let key = PhotoImageCache.key(for: ids[3])
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while PhotoImageCache.shared.image(for: key) == nil && .now < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(PhotoImageCache.shared.image(for: key), "The next page's photo should be decoded before a swipe.")
    }
}
#endif
