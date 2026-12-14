#if os(iOS)
import SwiftUI
import UIKit
import XCTest
import AVFoundation
import ScaleMuleTestHelpers
import ScaleMulePhotos
@testable import ScaleMuleMediaPosts
@testable import ScaleMuleFeed
@testable import ScaleMuleVideos

private struct Post: Identifiable { let id: Int }

/// Counts post views alive at once (cells are reused; old posts are freed).
@MainActor
private enum Created { static var total = 0 }

@MainActor
private final class Alive {
    static var count = 0
    static var most = 0
}

private struct PostView: View {
    let post: Post
    let isActive: Bool
    @StateObject private var tracker = Tracker()
    var body: some View {
        Text("Post \(post.id)\(isActive ? " (active)" : "")")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("post-\(post.id)")
    }
}

@MainActor
private final class Tracker: ObservableObject {
    init() { Alive.count += 1; Alive.most = max(Alive.most, Alive.count); Created.total += 1 }
    deinit { MainActor.assumeIsolated { Alive.count -= 1 } }
}

@MainActor private final class TabFeedState: ObservableObject {
    @Published var visible = true
    var prepared = [Int]()
}

private struct TabFeedHarness: View {
    @ObservedObject var state: TabFeedState
    var body: some View {
        MediaFeedPager(items: (0..<6).map(Post.init), activeID: .constant(0), isVisible: state.visible,
                       activate: { _ in }, prepare: { state.prepared = $0.map(\.id) },
                       cancel: { state.prepared = [] }) { post, selected in
            PostView(post: post, isActive: selected)
        }
    }
}

private struct StatefulPager: View {
    let posts: [Post]
    let onUpcoming: ([Post]) -> Void
    let onNearEnd: () -> Void
    let onActive: (Int?) -> Void
    @State private var active: Int?

    var body: some View {
        FeedPager(items: posts, activeID: $active, lookahead: 3,
                  onUpcoming: onUpcoming, onNearEnd: onNearEnd) { post, isActive in
            PostView(post: post, isActive: isActive)
        }
        .onChange(of: active) { onActive($0) }
    }
}

/// A post that says whether it is being pinched larger.
private struct ZoomPostView: View {
    let post: Post
    @StateObject private var tracker = Tracker()
    @Environment(\.feedPostIsZoomed) private var zoomed

    var body: some View {
        Color.gray
            .onChange(of: zoomed) { Zoomed.posts[post.id] = $0 }
    }
}

@MainActor
private enum Zoomed { static var posts: [Int: Bool] = [:] }

@MainActor
private final class VideoUpdates: ObservableObject {
    @Published var revision = 0
}

private struct VideoPager: View {
    let posts: [MediaPost]
    let photos: PhotosService
    let videos: VideosService
    var maximumZoom: CGFloat = 1
    @ObservedObject var updates: VideoUpdates
    @State private var active: String?

    static func posts(_ ids: [String]) throws -> [MediaPost] {
        try ids.map { id in
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id, "mediaId": id, "authorId": "author", "authorName": "Creator",
                "kind": "video", "isMine": false,
            ])
            return try JSONDecoder().decode(MediaPost.self, from: data)
        }
    }

    var body: some View {
        MediaPostFeedPager(items: posts, activeID: $active, photos: photos, videos: videos,
                           maximumZoom: maximumZoom) { post, active in
            MediaPostSurface(post: post, isActive: active, photos: photos, videos: videos)
                .overlay(alignment: .top) { Text("Revision \(updates.revision)") }
        }
        .environment(\.scenePhase, .active)
    }
}

final class FeedPagerTests: XCTestCase {
    @MainActor
    func testStandardPagerDrawsThePreparedPhotoOnTheFirstSettledFrame() async throws {
        let ids = (0..<4).map { _ in UUID().uuidString }
        let posts = try ids.map { id in
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id, "mediaId": id, "authorId": "author", "authorName": "Creator",
                "kind": "photo", "width": 420, "height": 1080, "isMine": false,
            ])
            return try JSONDecoder().decode(MediaPost.self, from: data)
        }
        let colors: [UIColor] = [.white, .red, .green, .blue]
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 1080)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        let images = Dictionary(uniqueKeysWithValues: zip(ids, colors).map { id, color in
            (id, renderer.jpegData(withCompressionQuality: 0.9) { context in
                color.setFill()
                context.fill(bounds)
            })
        })
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let id = url.deletingLastPathComponent().lastPathComponent
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                  headerFields: ["Content-Type": "image/jpeg"])),
                    try XCTUnwrap(images[id]))
        }
        let (app, _) = createTestClient()
        let pager = MediaPostFeedPager(items: posts, activeID: .constant(nil),
                                       photos: PhotosService(app: app), videos: VideosService(app: app))
        let host = UIHostingController(rootView: pager.environment(\.scenePhase, .active).ignoresSafeArea())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            MockURLProtocol.requestHandler = nil
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ids.dropFirst().contains(where: { PhotoImageCache.shared.image(for: PhotoImageCache.key(for: $0)) == nil }) {
            guard .now < deadline else { XCTFail("The standard feed did not warm its next three photos"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: host.view))
        for page in 1...3 {
            collection.setContentOffset(CGPoint(x: 0, y: CGFloat(page) * collection.bounds.height), animated: false)
            collection.layoutIfNeeded()
            let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: page, section: 0)))
            // Sample the actual UIKit cell during this display transaction.
            // Waiting for another network or rendering pass would mask a blank first frame.
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.translateBy(x: -cell.bounds.midX, y: -cell.bounds.midY)
            cell.layer.render(in: ctx)
            let pixel = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            XCTAssertGreaterThan(pixel[page - 1], 190, "Expected the warmed photo on page \(page)")
            for channel in 0..<3 where channel != page - 1 { XCTAssertLessThan(pixel[channel], 65) }
        }
    }

    @MainActor
    func testVisibleVideoKeepsItsLayerAndItemAcrossBindingEchoesAndContentUpdates() async throws {
        PlaybackAnalytics.isEnabled = false
        defer { PlaybackAnalytics.isEnabled = true }
        MockURLProtocol.requestHandler = { _ in TestFixtures.mockResponse(statusCode: 404, json: "{}") }
        let (app, _) = createTestClient()
        // Keep natural queue rollover outside this identity assertion.
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-continuous", withExtension: "mov", subdirectory: "Fixtures"))
        let ids = (0..<6).map { _ in UUID().uuidString }
        for id in ids { VideoFileCache.keep(clip, for: id) }
        let updates = VideoUpdates()
        let host = UIHostingController(rootView: VideoPager(posts: try VideoPager.posts(ids), photos: PhotosService(app: app), videos: VideosService(app: app), updates: updates).ignoresSafeArea())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            VideoPreloader.shared.clear()
            ids.forEach(VideoFileCache.remove)
        }
        try await Task.sleep(for: .milliseconds(300))
        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: host.view))
        for page in 0..<ids.count {
            collection.setContentOffset(CGPoint(x: 0, y: CGFloat(page) * collection.bounds.height), animated: false)
            collection.layoutIfNeeded()
            let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: page, section: 0)))
            let deadline = Date().addingTimeInterval(5)
            while Self.find(PlayerLayerView.PlayerUIView.self, in: cell)?.playerLayer.isReadyForDisplay != true, Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let surface = try XCTUnwrap(Self.find(PlayerLayerView.PlayerUIView.self, in: cell))
            let player = try XCTUnwrap(surface.playerLayer.player)
            let item = try XCTUnwrap(player.currentItem)
            XCTAssertTrue(surface.playerLayer.isReadyForDisplay)
            for _ in 0..<3 {
                updates.revision += 1 // Same path as active-ID echoes, counts and parent state changes.
                try await Task.sleep(for: .milliseconds(80))
                XCTAssertTrue(Self.find(PlayerLayerView.PlayerUIView.self, in: cell) === surface,
                              "updating feed state must not remount the visible video layer")
                XCTAssertTrue(surface.playerLayer.player === player)
                XCTAssertTrue(player.currentItem === item,
                              "a visible video must not be stopped and started from zero on a feed update")
                XCTAssertTrue(surface.playerLayer.isReadyForDisplay,
                              "the displayed frame must survive parent updates")
            }
        }
    }

    @MainActor
    func testScrollingFarKeepsFewPostsAliveAndReportsWhatIsNext() async throws {
        Alive.count = 0
        Alive.most = 0
        Created.total = 0
        let posts = (0..<500).map(Post.init)
        var active: Int? = nil
        var upcoming: [Int] = []
        var nearEnd = 0
        // Exercise real SwiftUI binding echoes as well as UIKit scrolling.
        let pager = StatefulPager(posts: posts,
                                  onUpcoming: { upcoming = $0.map(\.id) },
                                  onNearEnd: { nearEnd += 1 },
                                  onActive: { active = $0 })
        let host = UIHostingController(rootView: pager.ignoresSafeArea())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(upcoming, [1, 2, 3], "the next three posts are announced")

        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: host.view))
        for page in 1..<500 {
            collection.setContentOffset(CGPoint(x: 0, y: CGFloat(page) * collection.bounds.height), animated: false)
            collection.layoutIfNeeded()
            if page % 25 == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        collection.delegate?.scrollViewDidEndDecelerating?(collection)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(active, 499)
        XCTAssertEqual(upcoming, [], "nothing after the last post")
        XCTAssertGreaterThan(nearEnd, 0)
        print("FEEDPAGER alive at most \(Alive.most), now \(Alive.count), created over 500 posts \(Created.total)")
        XCTAssertGreaterThan(Created.total, 100, "posts were really drawn as the feed scrolled")
        XCTAssertGreaterThanOrEqual(Alive.most, 1)
        XCTAssertLessThanOrEqual(Alive.most, 8, "only the cells near the screen exist (\(Alive.most) at most)")
        XCTAssertLessThanOrEqual(Alive.count, 6, "posts scrolled past are freed (\(Alive.count) alive)")
        window.isHidden = true
    }

    @MainActor
    func testPreloaderKeepsAtMostItsCapacity() async throws {
        let preloader = VideoPreloader()
        preloader.capacity = 2
        XCTAssertEqual(VideoPreloader().capacity, 4, "TikTok style: the next four videos")
        XCTAssertEqual(VideoPreloader().bufferSeconds, 1, "about one second of each")
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        for id in ["a", "b", "c"] {
            preloader.buffer(id, url: clip)
        }
        XCTAssertEqual(preloader.preparingIds, ["b", "c"])
        // Two players, each with at most two 5s readiness + 5s native preroll attempts.
        let deadline = Date().addingTimeInterval(45)
        while preloader.bufferedIds.count < 2, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(preloader.bufferedIds, ["b", "c"])
        XCTAssertNotNil(preloader.take("c"))
        XCTAssertNil(preloader.take("c"), "handed over once")
        preloader.clear()
        XCTAssertEqual(preloader.bufferedIds, [])
    }

    @MainActor
    func testVisibleVideoIsHandedOverBeforeTheNextWindowPrunesIt() async throws {
        let preloader = VideoPreloader()
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        preloader.buffer("next", url: clip)
        // A busy decoder can retry the same player once.
        let deadline = Date().addingTimeInterval(25)
        while preloader.bufferedIds.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(preloader.bufferedIds, ["next"], "an actual AVFoundation preroll completed")
        if #available(iOS 18.0, *) {
            let cover = try XCTUnwrap(VideoPosterStore.shared.cached("next"), "a warmed video must already have its decoded cover")
            XCTAssertGreaterThan(cover.size.height, cover.size.width)
        }
        preloader.activate("next")
        let (app, _) = createTestClient()
        preloader.preload([], videos: VideosService(app: app))
        let warmed = try XCTUnwrap(preloader.take("next"), "the cell must still receive the reached video")
        XCTAssertEqual(warmed.player.currentItem?.status, .readyToPlay)
        XCTAssertEqual(warmed.player.rate, 0, "speculative players must stay silent and paused")
        XCTAssertNil(preloader.take("next"))
        warmed.stop()
        preloader.clear()
    }

    @MainActor
    func testRemovingAWarmingVideoLetsTheNextVideoPreroll() async throws {
        let preloader = VideoPreloader()
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        preloader.buffer("first", url: clip)
        preloader.buffer("next", url: clip)
        let visible = await preloader.acquire("first")
        let first = try XCTUnwrap(visible)
        defer { first.stop(); preloader.clear() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while !preloader.bufferedIds.contains("next"), .now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(preloader.bufferedIds, ["next"])
        XCTAssertNotNil(first.player.currentItem, "the foreground player survives the next preroll")
    }

    @MainActor
    func testTakingAnInFlightPlayerAndClearingCacheDoesNotStopItsPlayback() async throws {
        let preloader = VideoPreloader()
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        preloader.buffer("next", url: clip)
        preloader.activate("next")
        let result = await preloader.acquire("next")
        let player = try XCTUnwrap(result)
        preloader.clear()
        let played = expectation(description: "the claimed player presented media time")
        played.assertForOverFulfill = false
        let boundary = NSValue(time: CMTime(seconds: 0.1, preferredTimescale: 600))
        let observer = player.player.addBoundaryTimeObserver(forTimes: [boundary], queue: .main) { played.fulfill() }
        player.player.play()
        await fulfillment(of: [played], timeout: 12)
        player.player.removeTimeObserver(observer)
        player.stop()
    }

    @MainActor
    func testPressureNotificationsPruneBufferedVideosWithoutAnotherSwipe() async throws {
        let (app, _) = createTestClient()
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        let id = UUID().uuidString
        VideoFileCache.keep(clip, for: id)
        let players = VideoPreloader()
        let feed = AuthorizedMediaFeed(preloader: players)
        let source = FeedPreparationSource(videos: VideosService(app: app), authorize: { _ in FeedMediaGrant(videoId: id) },
                                           loadPublicPhoto: { _ in XCTFail("unexpected photo"); return nil })
        var thermal: ProcessInfo.ThermalState = .nominal
        var lowPower = false
        var lastBudget: FeedPreparationBudget?
        let pager = MediaFeedPager(items: (0..<2).map(Post.init), activeID: .constant(0),
                                   activate: { _ in }, prepare: { posts in
            let budget = FeedPreparationBudget(rapid: false, lowPower: lowPower, thermal: thermal)
            lastBudget = budget
            feed.preparePage(posts.map { .video(postID: String($0.id)) }, using: source, budget: budget)
        }, cancel: feed.cancel) { post, selected in
            PostView(post: post, isActive: selected)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: pager.environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; feed.cancel(); VideoFileCache.remove(id) }
        let deadline = ContinuousClock.now + .seconds(25)
        while players.bufferedIds.isEmpty, .now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(players.bufferedIds, [id])
        lowPower = true
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
        XCTAssertEqual(lastBudget?.videos, 1)
        thermal = .serious
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: ProcessInfo.processInfo)
        XCTAssertEqual(lastBudget?.videos, 0)
        XCTAssertNil(feed.posterID(for: "1"))
        XCTAssertTrue(players.bufferedIds.isEmpty)
        XCTAssertTrue(players.preparingIds.isEmpty)
        XCTAssertNil(players.take(id), "the speculative player should have been released")
    }

    @MainActor
    func testReturningToAnUnchangedTabRestartsItsMediaWindowBeforeTheNextSwipe() async throws {
        let state = TabFeedState()
        let tabs = UITabBarController()
        let host = UIHostingController(rootView: TabFeedHarness(state: state).environment(\.scenePhase, .active))
        tabs.viewControllers = [host, UIViewController()]
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func waitForWindow(_ expected: [Int]) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while state.prepared != expected, .now < deadline { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertEqual(state.prepared, expected)
        }
        try await waitForWindow([1, 2, 3, 4, 5])
        for _ in 0..<2 {
            state.visible = false
            tabs.selectedIndex = 1
            try await waitForWindow([])
            tabs.selectedIndex = 0
            // The tab appears before its parent's selection notification arrives.
            try await Task.sleep(for: .milliseconds(50))
            state.visible = true
            try await waitForWindow([1, 2, 3, 4, 5])
        }
    }

    func testMediaWindowProtectsBothNeighborsAndPrioritizesReverseTravelWithinTheSameBudget() {
        let items = Array(0..<10)
        let policy = FeedLookahead.bothDirections
        XCTAssertEqual(policy.items(in: items, at: 4, limit: 3), [5, 3, 6])
        XCTAssertEqual(policy.items(in: items, at: 4, limit: 3, movingBackward: true), [3, 5, 2])
        XCTAssertEqual(policy.items(in: items, at: 0, limit: 3, movingBackward: true), [1, 2, 3])
        XCTAssertEqual(policy.items(in: items, at: 9, limit: 3), [8, 7, 6])
        XCTAssertEqual(FeedLookahead.forwardOnly.items(in: items, at: 4, limit: 3, movingBackward: true), [5, 6, 7])
    }

    func testTravelWindowWarmsFiveForwardAndKeepsThePreviousPostAtPageBoundaries() {
        let posts = Array(0..<30)
        let policy = FeedLookahead.directionOfTravel
        XCTAssertEqual(policy.items(in: posts, at: 20, limit: 6), [21, 19, 22, 23, 24, 25])
        XCTAssertEqual(policy.items(in: posts, at: 20, limit: 6, movingBackward: true), [19, 21, 18, 17, 16, 15])
        XCTAssertEqual(policy.items(in: posts, at: 28, limit: 6), [29, 27, 26, 25, 24, 23])
        XCTAssertEqual(policy.items(in: posts, at: 0, limit: 3), [1, 2, 3])
    }

    @MainActor
    func testCrossingTheSameMidpointTwicePreservesAlreadyPreparedPages() throws {
        var upcoming = [Int]()
        let pager = FeedPager(items: (0..<40).map(Post.init), activeID: .constant(nil),
                              lookahead: 6, lookaheadPolicy: .directionOfTravel,
                              onUpcoming: { upcoming = $0.map(\.id) }) { post, active in
            PostView(post: post, isActive: active)
        }
        let controller = FeedPagerController(pager: pager)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        let list = try XCTUnwrap(Self.find(UICollectionView.self, in: controller.view))
        func scroll(to page: Int) {
            list.setContentOffset(CGPoint(x: 0, y: CGFloat(page) * list.bounds.height), animated: false)
            controller.scrollViewDidScroll(list)
        }
        scroll(to: 23)
        scroll(to: 22)
        XCTAssertEqual(upcoming, [21, 23, 20, 24, 19, 25])
        scroll(to: 23)
        XCTAssertEqual(upcoming, [24, 22, 25, 21, 26, 20])
        scroll(to: 24)
        XCTAssertEqual(upcoming, [25, 23, 26, 27, 28, 29])
        scroll(to: 23)
        scroll(to: 22)
        XCTAssertEqual(upcoming, [21, 23, 20, 19, 18, 17])
    }

    @MainActor
    func testFastScrollingAdvancesPreparationBeforeDecelerationEndsAndDoesNotEchoScrollBack() async throws {
        var active: Int?
        var upcoming: [Int] = []
        var events: [String] = []
        let pager = FeedPager(items: (0..<100).map(Post.init), activeID: Binding(get: { active }, set: { active = $0 }),
                              onUpcoming: { items in upcoming = items.map(\.id); events.append("upcoming") },
                              onActiveChanged: { item in events.append("active:\(item?.id ?? -1)") }) { post, isActive in
            PostView(post: post, isActive: isActive)
        }
        let controller = FeedPagerController(pager: pager)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 250_000_000)
        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: controller.view))
        events.removeAll()
        let pageHeight = collection.bounds.height
        collection.setContentOffset(CGPoint(x: 0, y: pageHeight * 20), animated: false)
        collection.layoutIfNeeded()
        collection.delegate?.scrollViewDidScroll?(collection)
        XCTAssertEqual(upcoming, [21, 22, 23, 24], "preparation moves while scrolling, without an end-deceleration event")
        XCTAssertEqual(events.prefix(2), ["active:20", "upcoming"], "protect the landing item before pruning it from the next window")
        controller.update(pager) // SwiftUI still holds the previous binding this turn.
        XCTAssertEqual(collection.contentOffset.y, pageHeight * 20, accuracy: 1)
        collection.setContentOffset(CGPoint(x: 0, y: pageHeight * 30), animated: false)
        collection.delegate?.scrollViewDidScroll?(collection)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(active, 30, "a queued publish for page 20 must not override page 30")
        XCTAssertEqual(upcoming, [31, 32, 33, 34])
        window.isHidden = true
    }

    // MARK: - Pinch to enlarge

    func testEnlargingKeepsThePinchedPointUnderTheFingers() {
        let anchor = CGPoint(x: -120, y: 200), moved = CGPoint(x: 30, y: -45)
        let transform = FeedZoomGeometry.transform(scale: 3, anchor: anchor, translation: moved)
        // sublayerTransform works from the cell's centre, as these points do.
        let pinched = anchor.applying(transform)
        XCTAssertEqual(pinched.x, anchor.x + moved.x, accuracy: 0.001)
        XCTAssertEqual(pinched.y, anchor.y + moved.y, accuracy: 0.001)
        let other = CGPoint(x: 10, y: 10).applying(transform)
        XCTAssertEqual(other.x - pinched.x, (10 - anchor.x) * 3, accuracy: 0.001, "everything else is three times as far from it")
        XCTAssertTrue(FeedZoomGeometry.transform(scale: 1, anchor: anchor, translation: .zero).isIdentity)
    }

    func testPinchStaysWithinItsLimitsAndAnswersAtOnceWhenReversed() {
        var base: CGFloat = 1
        XCTAssertEqual(FeedZoomGeometry.clamped(raw: 2, base: &base, maximum: 4), 2)
        XCTAssertEqual(FeedZoomGeometry.clamped(raw: 9, base: &base, maximum: 4), 4, "never past the limit")
        XCTAssertEqual(FeedZoomGeometry.clamped(raw: 8.1, base: &base, maximum: 4), 3.6, accuracy: 0.001, "closing the fingers shrinks it at once")
        XCTAssertEqual(FeedZoomGeometry.clamped(raw: 0.5, base: &base, maximum: 4), 1, "never smaller than the screen")
        XCTAssertEqual(FeedZoomGeometry.clamped(raw: 0.6, base: &base, maximum: 4), 1.2, accuracy: 0.001)
    }

    @MainActor
    func testAPagerWithoutZoomHasNoPinchRecognizer() async throws {
        var active: Int?
        let pager = FeedPager(items: (0..<5).map(Post.init), activeID: Binding(get: { active }, set: { active = $0 })) { post, isActive in
            PostView(post: post, isActive: isActive)
        }
        let controller = FeedPagerController(pager: pager)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 200_000_000)
        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: controller.view))
        XCTAssertFalse((collection.gestureRecognizers ?? []).contains { $0.delegate === controller },
                       "a feed that does not allow pinching pays nothing for it")
        controller.beginZoom(at: CGPoint(x: 100, y: 100))
        controller.updateZoom(scale: 2, at: CGPoint(x: 100, y: 100))
        let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: 0, section: 0)))
        XCTAssertTrue(CATransform3DIsIdentity(cell.layer.sublayerTransform))
        XCTAssertTrue(collection.isScrollEnabled)
    }

    @MainActor
    func testPinchEnlargesOnlyThePostOnScreenAndPutsEverythingBack() async throws {
        Alive.count = 0
        Alive.most = 0
        Created.total = 0
        Zoomed.posts = [:]
        var active: Int?
        var zoomed: [Int] = []
        let pager = FeedPager(items: (0..<50).map(Post.init), activeID: Binding(get: { active }, set: { active = $0 }),
                              maximumZoom: 4, onZoom: { zoomed.append($0.id) }) { post, _ in
            ZoomPostView(post: post)
        }
        let controller = FeedPagerController(pager: pager)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 250_000_000)
        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: controller.view))
        XCTAssertEqual((collection.gestureRecognizers ?? []).filter { $0.delegate === controller }.count, 1)
        let height = collection.bounds.height
        collection.setContentOffset(CGPoint(x: 0, y: height * 7), animated: false)
        collection.layoutIfNeeded()
        collection.delegate?.scrollViewDidScroll?(collection)
        try await Task.sleep(nanoseconds: 150_000_000)
        let created = Created.total, alive = Alive.count
        let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: 7, section: 0)))
        let contentFrame = cell.contentView.frame

        // Two fingers drift a few points before a pinch starts: the feed goes back to its post.
        collection.setContentOffset(CGPoint(x: 0, y: height * 7 + 6), animated: false)
        let fingers = CGPoint(x: 95, y: 622) // 100 left of and 200 below the centre
        controller.beginZoom(at: fingers)
        XCTAssertEqual(collection.contentOffset.y, height * 7, accuracy: 0.5)
        XCTAssertFalse(collection.isScrollEnabled, "the feed holds still under a pinch")
        controller.updateZoom(scale: 3, at: CGPoint(x: fingers.x + 20, y: fingers.y - 30))
        let transform = CATransform3DGetAffineTransform(cell.layer.sublayerTransform)
        XCTAssertEqual(transform.a, 3, accuracy: 0.001)
        XCTAssertEqual(transform.tx, -100 * (1 - 3) + 20, accuracy: 0.5)
        XCTAssertEqual(transform.ty, 200 * (1 - 3) - 30, accuracy: 0.5)
        XCTAssertTrue(cell.transform.isIdentity)
        XCTAssertEqual(cell.contentView.frame, contentFrame, "enlarged by the compositor: no view changes its frame")
        controller.updateZoom(scale: 30, at: fingers)
        XCTAssertEqual(CATransform3DGetAffineTransform(cell.layer.sublayerTransform).a, 4, accuracy: 0.001)
        // One finger lifts: the middle of the touches jumps, the post does not.
        let before = CATransform3DGetAffineTransform(cell.layer.sublayerTransform)
        controller.updateZoom(scale: 30, at: CGPoint(x: 300, y: 200), touches: 1)
        let after = CATransform3DGetAffineTransform(cell.layer.sublayerTransform)
        XCTAssertEqual(after.tx, before.tx, accuracy: 0.001)
        XCTAssertEqual(after.ty, before.ty, accuracy: 0.001)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(Zoomed.posts[7], true, "the post hears it is enlarged, to hide what lies over the picture")
        XCTAssertNil(Zoomed.posts[8], "the posts around it do not")
        for sibling in collection.visibleCells where sibling !== cell {
            XCTAssertTrue(CATransform3DIsIdentity(sibling.layer.sublayerTransform))
        }

        controller.endZoom(animated: true)
        XCTAssertTrue(CATransform3DIsIdentity(cell.layer.sublayerTransform), "it springs back from where it was")
        XCTAssertNotNil(cell.layer.animation(forKey: FeedPagerCell.zoomAnimationKey))
        XCTAssertTrue(collection.isScrollEnabled, "the feed scrolls again as soon as the fingers lift")
        XCTAssertEqual(zoomed, [7])
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertNil(cell.layer.animation(forKey: FeedPagerCell.zoomAnimationKey))
        XCTAssertFalse(cell.clipsToBounds)
        XCTAssertEqual(Zoomed.posts[7], false)
        XCTAssertEqual(Created.total, created, "a pinch draws no post again")
        XCTAssertEqual(Alive.count, alive)

        // A pinch that never enlarged anything is not counted, and a reused cell starts plain.
        controller.beginZoom(at: fingers)
        controller.updateZoom(scale: 1.02, at: fingers)
        controller.endZoom(animated: true)
        XCTAssertEqual(zoomed, [7])
        controller.beginZoom(at: fingers)
        controller.updateZoom(scale: 2, at: fingers)
        cell.prepareForReuse()
        XCTAssertTrue(CATransform3DIsIdentity(cell.layer.sublayerTransform))
        controller.endZoom(animated: false)
        XCTAssertTrue(collection.isScrollEnabled)
    }

    @MainActor
    func testEnlargingAPlayingVideoKeepsItsLayerPlayerAndItem() async throws {
        PlaybackAnalytics.isEnabled = false
        defer { PlaybackAnalytics.isEnabled = true }
        MockURLProtocol.requestHandler = { _ in TestFixtures.mockResponse(statusCode: 404, json: "{}") }
        let (app, _) = createTestClient()
        // Keep natural queue rollover outside this identity assertion.
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-continuous", withExtension: "mov", subdirectory: "Fixtures"))
        let ids = (0..<3).map { _ in UUID().uuidString }
        for id in ids { VideoFileCache.keep(clip, for: id) }
        let host = UIHostingController(rootView: VideoPager(posts: try VideoPager.posts(ids), photos: PhotosService(app: app), videos: VideosService(app: app), maximumZoom: 4, updates: VideoUpdates()).ignoresSafeArea())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            VideoPreloader.shared.clear()
            ids.forEach(VideoFileCache.remove)
        }
        try await Task.sleep(for: .milliseconds(300))
        let collection = try XCTUnwrap(Self.find(UICollectionView.self, in: host.view))
        let controller = try XCTUnwrap(collection.delegate as? FeedPagerZooming)
        let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: 0, section: 0)))
        let deadline = Date().addingTimeInterval(5)
        while Self.find(PlayerLayerView.PlayerUIView.self, in: cell)?.playerLayer.isReadyForDisplay != true, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let surface = try XCTUnwrap(Self.find(PlayerLayerView.PlayerUIView.self, in: cell))
        let player = try XCTUnwrap(surface.playerLayer.player)
        let item = try XCTUnwrap(player.currentItem)
        let layerSize = surface.playerLayer.bounds.size
        for round in 0..<3 {
            controller.beginZoom(at: CGPoint(x: 200, y: 400), touches: 2)
            for step in 1...10 {
                controller.updateZoom(scale: 1 + CGFloat(step) * 0.3, at: CGPoint(x: 200 + step, y: 400 - step), touches: 2)
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(CATransform3DGetAffineTransform(cell.layer.sublayerTransform).a, 4, accuracy: 0.001)
            XCTAssertTrue(Self.find(PlayerLayerView.PlayerUIView.self, in: cell) === surface, "round \(round): enlarging must not remount the video layer")
            XCTAssertTrue(surface.playerLayer.player === player)
            XCTAssertTrue(player.currentItem === item, "an enlarged video is the same stream, not a new one")
            XCTAssertEqual(surface.playerLayer.bounds.size, layerSize, "the video layer keeps its size, so the stream keeps its quality level")
            XCTAssertTrue(surface.playerLayer.isReadyForDisplay)
            XCTAssertGreaterThan(player.rate, 0, "it keeps playing")
            controller.endZoom(animated: true)
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertTrue(Self.find(PlayerLayerView.PlayerUIView.self, in: cell) === surface)
            XCTAssertTrue(player.currentItem === item)
        }
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let found = find(type, in: sub) { return found } }
        return nil
    }
}
#endif
