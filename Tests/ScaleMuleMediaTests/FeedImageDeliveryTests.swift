#if os(iOS)
import UIKit
import XCTest
import ScaleMulePhotos
import ScaleMuleTestHelpers

@MainActor
final class FeedImageDeliveryTests: XCTestCase {
    private func jpeg() throws -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 80)
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        return try XCTUnwrap(renderer.image { context in
            UIColor.blue.setFill()
            context.fill(bounds)
        }.jpegData(compressionQuality: 0.9))
    }

    func testPrefetchAndVisibleCellDecodeOneRenditionAndReuseItOnReturn() async throws {
        let bytes = try jpeg()
        let hit = expectation(description: "one photo transfer")
        hit.assertForOverFulfill = true
        MockURLProtocol.requestHandler = { request in
            hit.fulfill()
            // Hold the response until both consumers can subscribe.
            Thread.sleep(forTimeInterval: 0.10)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "image/jpeg"])!, bytes)
        }
        defer { MockURLProtocol.requestHandler = nil }
        let (app, _) = createTestClient()
        let service = PhotosService(app: app)
        let cache = PhotoImageCache(folderName: "feed-test-\(UUID())")
        let id = UUID().uuidString
        async let ahead = service.loadImage(id: id, width: 100, cache: cache)
        async let selected = service.loadImage(id: id, width: 100, cache: cache)
        let (a, b) = await (ahead, selected)
        let ready = try XCTUnwrap(assertApiSuccess(a))
        XCTAssertTrue(ready === assertApiSuccess(b))
        let returning = await service.loadImage(id: id, width: 100, cache: cache)
        XCTAssertTrue(ready === assertApiSuccess(returning))
        await fulfillment(of: [hit], timeout: 2)
    }

    func testAvatarTransfersCoalesceAndUseTheEntireURLAndDecodeSize() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let cache = PublicRenditionCache(configuration: config, allowsTransientImages: true)
        let bytes = try jpeg()
        let first = URL(string: "https://avatars.example/tenant-a/person/photo.jpg?v=1")!
        let second = URL(string: "https://avatars.example/tenant-b/person/photo.jpg?v=1")!
        let changed = URL(string: "https://avatars.example/tenant-a/person/photo.jpg?v=2")!
        let hit = expectation(description: "one request for ten views, another on pixel-size change")
        hit.expectedFulfillmentCount = 2
        hit.assertForOverFulfill = true
        MockURLProtocol.requestHandler = { request in
            hit.fulfill()
            Thread.sleep(forTimeInterval: 0.06)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Cache-Control": "public, max-age=60"])!, bytes)
        }
        defer { MockURLProtocol.requestHandler = nil }
        let callers = (0..<10).map { _ in Task { await cache.image(first, longestSide: 32) } }
        for caller in callers {
            let image = await caller.value
            XCTAssertEqual(image?.cgImage?.width, 32)
        }
        XCTAssertNil(cache.cached(second, longestSide: 32))
        XCTAssertNil(cache.cached(changed, longestSide: 32))
        XCTAssertNil(cache.cached(first, longestSide: 64))
        let larger = await cache.image(first, longestSide: 64)
        XCTAssertEqual(larger?.cgImage?.width, 64)
        await fulfillment(of: [hit], timeout: 2)

        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                             headerFields: ["Cache-Control": "no-store"])!, bytes)
        }
        let transient = await cache.image(second, longestSide: 32)
        XCTAssertNotNil(transient)
        XCTAssertNil(cache.cached(second, longestSide: 32))
    }

    func testOnlyExplicitlyPublicRenditionsCanSupplyAnAnonymousFirstFrame() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        config.httpAdditionalHeaders = ["Authorization": "test-only"]
        let cache = PublicRenditionCache(configuration: config)
        let bytes = try jpeg()
        defer { MockURLProtocol.requestHandler = nil }
        for directive in ["private, max-age=90", "public, no-store", "no-cache, public", "public, max-age=90"] {
            MockURLProtocol.requestHandler = { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Cache-Control": directive, "Content-Type": "image/jpeg"])!, bytes)
            }
            let url = try XCTUnwrap(URL(string: "https://media.example/\(UUID())"))
            let image = await cache.image(url, longestSide: 64)
            if directive == "public, max-age=90" {
                let ready = try XCTUnwrap(image)
                XCTAssertEqual(ready.cgImage?.width, 64)
                XCTAssertTrue(cache.cached(url, longestSide: 64) === ready)
                XCTAssertNil(cache.cached(url, longestSide: 1080))
            } else {
                XCTAssertNil(image)
                XCTAssertNil(cache.cached(url, longestSide: 64))
            }
        }
    }
}
#endif
