#if os(iOS)
import UIKit
import XCTest
import ScaleMuleTestHelpers
import ScaleMuleVideos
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

    func testNearestFrameRenewsAcrossAnIdlePauseWithoutReloadingBytes() async throws {
        let window = AuthorizedFeedPhotos(lifetime: .milliseconds(300))
        defer { window.cancel() }
        let image = UIImage()
        let farther = FeedPhotoReference(postID: "farther", photoID: "other")
        var checks = [FeedPhotoReference: Int]()
        var loads = 0
        window.prepare([post, farther], authorize: { ref in
            checks[ref, default: 0] += 1
            return ref.photoID
        }, load: { _ in loads += 1; return image })
        try await waitFor { checks[self.post, default: 0] >= 3 }
        XCTAssertTrue(window.image(for: post) === image)
        XCTAssertNil(window.image(for: farther))
        XCTAssertEqual(checks[farther], 1)
        XCTAssertEqual(loads, 2)
    }

    func testStalledRenewalExpiresAndDenialDoesNotRestoreTheFrame() async throws {
        let window = AuthorizedFeedPhotos(lifetime: .milliseconds(200))
        defer { window.cancel() }
        var renewal: CheckedContinuation<String?, Never>?
        var checks = 0
        window.prepare([post], authorize: { ref in
            checks += 1
            if checks == 1 { return ref.photoID }
            return await withCheckedContinuation { renewal = $0 }
        }, load: { _ in UIImage() })
        try await waitFor { renewal != nil }
        try await waitFor { window.image(for: self.post) == nil }
        renewal?.resume(returning: nil)
        await Task.yield()
        XCTAssertNil(window.image(for: post))
    }

    func testCustomFeedStartsImmediatelyAndRequiresOneMatchingGrant() async throws {
        let (app, _) = createTestClient()
        let window = AuthorizedMediaFeed()
        defer { window.cancel() }
        let image = UIImage()
        let denied = FeedPhotoReference(postID: "ambiguous", photoID: "private")
        let video = UUID().uuidString
        let completed = expectation(description: "both ambiguous responses checked")
        completed.expectedFulfillmentCount = 2
        let source = FeedPreparationSource(videos: VideosService(app: app), authorize: { code in
            if code == self.post.postID { return FeedMediaGrant(photoId: self.post.photoID) }
            completed.fulfill()
            return FeedMediaGrant(photoId: denied.photoID, videoId: video)
        }, loadPublicPhoto: { _ in image })
        window.prepare([.photo(post), .photo(denied), .video(postID: "movie")], using: source)
        await fulfillment(of: [completed], timeout: 2)
        try await waitFor { window.photo(for: self.post) === image }
        XCTAssertNil(window.photo(for: denied))
        XCTAssertNil(window.posterID(for: "movie"))
        window.cancel()
        XCTAssertNil(window.photo(for: post))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }
}
#endif
