#if os(iOS)
import UIKit
import XCTest
@testable import ScaleMuleMediaPosts

@MainActor
final class AuthorizedFeedPhotosTests: XCTestCase {
    private let post = FeedPhotoReference(postID: "post", photoID: "original")

    func testIncomingPhotoSurvivesTheScrollAndIsScopedToItsRendition() async throws {
        let window = AuthorizedFeedPhotos()
        defer { window.cancel() }
        let image = UIImage()
        let next = FeedPhotoReference(postID: "next", photoID: "second")
        let loaded = expectation(description: "incoming image started")
        var resume: CheckedContinuation<String?, Never>?
        window.prepare([post, post], authorize: { _ in
            await withCheckedContinuation { resume = $0; loaded.fulfill() }
        }, load: { _ in image })
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertNil(window.image(for: post))
        window.activate(post)
        window.prepare([next], authorize: { _ in nil }, load: { _ in image })
        resume?.resume(returning: post.photoID)
        try await waitFor { window.image(for: self.post) === image }
        XCTAssertNil(window.image(for: FeedPhotoReference(postID: post.postID, photoID: "replacement")))
        window.cancel()
        XCTAssertNil(window.image(for: post))
    }

    func testCapabilityExpiryAndDenialKeepPrefetchedBytesOffscreen() async throws {
        var clock = ContinuousClock.now
        let lifetime = Duration.seconds(600)
        let window = AuthorizedFeedPhotos(authorizationAvailable: false, lifetime: lifetime, now: { clock })
        defer { window.cancel() }
        let image = UIImage()
        let loaded = expectation(description: "public rendition decoded")
        window.prepare([post], authorize: { _ in XCTFail("old source cannot authorize"); return nil },
                       load: { _ in loaded.fulfill(); return image })
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertNil(window.image(for: post))
        window.enableAuthorization(authorize: { $0.photoID }, load: { _ in image })
        try await waitFor { window.image(for: self.post) === image }
        // Check the exact authorization boundary even when the host has suspended the process.
        clock = clock.advanced(by: lifetime - .nanoseconds(1))
        XCTAssertTrue(window.image(for: post) === image)
        clock = clock.advanced(by: .nanoseconds(1))
        XCTAssertNil(window.image(for: post))
        let denied = expectation(description: "server returned a different rendition")
        window.prepare([post], authorize: { _ in denied.fulfill(); return "changed" }, load: { _ in image })
        await fulfillment(of: [denied], timeout: 2)
        XCTAssertNil(window.image(for: post))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }
}
#endif
