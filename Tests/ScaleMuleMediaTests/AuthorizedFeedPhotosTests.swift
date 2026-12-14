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

    // Drive the same deadlines as a real viewer without depending on simulator
    // scheduling a task during a 200 ms window on a shared CI machine.
    @MainActor private final class Clock {
        var now = ContinuousClock.now
        var sleepCounts = [ContinuousClock.Instant: Int]()
        func sleep(until deadline: ContinuousClock.Instant) async {
            sleepCounts[deadline, default: 0] += 1
            while now < deadline && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
        }
        func window(renewing count: Int = 1) -> AuthorizedFeedPhotos {
            AuthorizedFeedPhotos(authorizationAvailable: true, lifetime: .seconds(15),
                                 renewalCount: count, now: { self.now }, sleepUntil: sleep(until:))
        }
    }

    func testBothNeighborsRenewAcrossAnIdlePauseWithoutReloadingBytes() async throws {
        let clock = Clock()
        let window = clock.window(renewing: 2)
        defer { window.cancel() }
        let image = UIImage()
        let previous = FeedPhotoReference(postID: "previous", photoID: "back")
        let farther = FeedPhotoReference(postID: "farther", photoID: "other")
        let refs = [post, previous, farther]
        var checks = [FeedPhotoReference: Int]()
        var loads = 0
        window.prepare(refs, authorize: { ref in
            checks[ref, default: 0] += 1
            return ref.photoID
        }, load: { _ in loads += 1; return image })
        try await waitFor { refs.allSatisfy { window.image(for: $0) === image } }
        for expected in 2...3 {
            clock.now = clock.now.advanced(by: .seconds(10))
            try await waitFor { checks[self.post] == expected && checks[previous] == expected }
        }
        XCTAssertTrue(window.image(for: post) === image)
        XCTAssertTrue(window.image(for: previous) === image)
        XCTAssertNil(window.image(for: farther))
        XCTAssertEqual(checks[farther], 1)
        XCTAssertEqual(loads, 3)
    }

    func testLatePromotionRenewsOnlyTheNewNeighborWithoutFetchingBytesTwice() async throws {
        let clock = Clock()
        let window = clock.window()
        defer { window.cancel() }
        let image = UIImage()
        let next = FeedPhotoReference(postID: "next", photoID: "first")
        let refs = [next, post]
        var checks = [FeedPhotoReference: Int]()
        var loads = 0
        let authorize: AuthorizedFeedPhotos.Authorize = { ref in
            checks[ref, default: 0] += 1
            return ref.photoID
        }
        let load: AuthorizedFeedPhotos.Load = { _ in loads += 1; return image }
        window.prepare(refs, authorize: authorize, load: load)
        let expires = clock.now.advanced(by: .seconds(15))
        try await waitFor { clock.sleepCounts[expires] == 2 && refs.allSatisfy { window.image(for: $0) === image } }
        clock.now = clock.now.advanced(by: .seconds(11))
        // Both initial expiry tasks plus the farther photo's deferred wait.
        try await waitFor { clock.sleepCounts[expires] == 3 && checks[next] == 2 }
        XCTAssertEqual(checks[post], 1)
        window.activate(next)
        window.prepare([post], authorize: authorize, load: load)
        window.prepare([post], authorize: authorize, load: load)
        try await waitFor { checks[self.post] == 2 }
        clock.now = expires
        XCTAssertTrue(window.image(for: post) === image)
        XCTAssertEqual(loads, 2)
    }

    func testDeniedPromotionClearsTheFrameBeforeItsOldDeadline() async throws {
        let clock = Clock()
        let window = clock.window()
        defer { window.cancel() }
        let neighbor = FeedPhotoReference(postID: "near", photoID: "one")
        let expires = clock.now.advanced(by: .seconds(15))
        var attempts = 0
        let authorize: AuthorizedFeedPhotos.Authorize = { ref in
            if ref == self.post {
                attempts += 1
                if attempts > 1 { return nil }
            }
            return ref.photoID
        }
        window.prepare([neighbor, post], authorize: authorize, load: { _ in UIImage() })
        try await waitFor { clock.sleepCounts[expires] == 2 && window.image(for: self.post) != nil }
        clock.now = clock.now.advanced(by: .seconds(12))
        try await waitFor { clock.sleepCounts[expires] == 3 }
        window.prepare([post], authorize: authorize, load: { _ in XCTFail("Unexpected second load"); return nil })
        try await waitFor { attempts == 2 && window.image(for: self.post) == nil }
        XCTAssertLessThan(clock.now, expires)
    }

    func testStalledRenewalExpiresAndDenialDoesNotRestoreTheFrame() async throws {
        let clock = Clock()
        let window = clock.window()
        defer { window.cancel() }
        var renewal: CheckedContinuation<String?, Never>?
        var checks = 0
        window.prepare([post], authorize: { ref in
            checks += 1
            if checks == 1 { return ref.photoID }
            return await withCheckedContinuation { renewal = $0 }
        }, load: { _ in UIImage() })
        try await waitFor { window.image(for: self.post) != nil }
        clock.now = clock.now.advanced(by: .seconds(10))
        try await waitFor { renewal != nil }
        clock.now = clock.now.advanced(by: .seconds(5))
        XCTAssertNil(window.image(for: post))
        renewal?.resume(returning: nil)
        await Task.yield()
        XCTAssertNil(window.image(for: post))
    }

    func testCoveredTabRestoresValidNeighborsImmediatelyAndWithdrawsADeniedRenewal() async throws {
        let clock = Clock()
        let window = clock.window()
        defer { window.cancel() }
        let image = UIImage()
        window.prepare([post], authorize: { $0.photoID }, load: { _ in image })
        try await waitFor { window.image(for: self.post) === image }
        window.suspend()
        XCTAssertNil(window.image(for: post))
        clock.now = clock.now.advanced(by: .seconds(1))
        var recheck: CheckedContinuation<String?, Never>?
        window.prepare([post], authorize: { _ in await withCheckedContinuation { recheck = $0 } },
                       load: { _ in image })
        XCTAssertTrue(window.image(for: post) === image)
        try await waitFor { recheck != nil }
        recheck?.resume(returning: nil)
        try await waitFor { window.image(for: self.post) == nil }
    }

    func testCoveredTabNeverExtendsAnExpiredGrant() async throws {
        let clock = Clock()
        let window = clock.window()
        defer { window.cancel() }
        window.prepare([post], authorize: { $0.photoID }, load: { _ in UIImage() })
        try await waitFor { window.image(for: self.post) != nil }
        window.suspend()
        clock.now = clock.now.advanced(by: .seconds(18))
        window.prepare([post], authorize: { _ in nil }, load: { _ in UIImage() })
        XCTAssertNil(window.image(for: post))
    }

    func testPhotoBudgetTracksDistinctSelectionsAndResourcePressure() {
        var window = FeedPhotoLookahead<String>()
        let start = ContinuousClock.now
        window.activate("first", at: start)
        window.activate("first", at: start + .milliseconds(50))
        XCTAssertEqual(window.limit(constrained: false), 4)
        window.activate("second", at: start + .milliseconds(330))
        XCTAssertEqual(window.limit(constrained: false), 6)
        XCTAssertEqual(window.limit(constrained: true), 3)
        window.activate("third", at: start + .seconds(3))
        XCTAssertEqual(window.limit(constrained: false), 4)
    }

    func testExpandedPhotoWindowCapsGrantsAndDropsDistantFramesWhenItShrinks() async throws {
        let window = AuthorizedFeedPhotos()
        defer { window.cancel() }
        let refs = (0..<8).map { FeedPhotoReference(postID: "post-\($0)", photoID: "photo-\($0)") }
        let image = UIImage()
        var checked = Set<String>()
        let authorize: AuthorizedFeedPhotos.Authorize = { ref in
            checked.insert(ref.postID)
            return ref.photoID
        }
        window.prepare([refs[0]] + refs, limit: 10, authorize: authorize, load: { _ in image })
        try await waitFor { refs.prefix(6).allSatisfy { window.image(for: $0) === image } }
        XCTAssertEqual(checked, Set(refs.prefix(6).map(\.postID)))
        window.prepare(refs, limit: 3, authorize: authorize, load: { _ in image })
        XCTAssertTrue(refs.dropFirst(3).allSatisfy { window.image(for: $0) == nil })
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
