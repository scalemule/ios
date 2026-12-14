#if os(iOS)
import AVFoundation
import UIKit
import XCTest
import ScaleMuleTestHelpers
@testable import ScaleMuleCore
@testable import ScaleMuleVideos

private final class RequestCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func note(_ path: String) { lock.lock(); defer { lock.unlock() }; paths.append(path) }
    func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return paths.filter { $0 == path }.count }
}

final class VideoHandoffTests: XCTestCase {
    @MainActor
    func testVisiblePrerollCanSwitchFromAmbientToPlaybackAndBack() async throws {
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        let session = AVAudioSession.sharedInstance()
        let preloader = VideoPreloader()
        let id = UUID().uuidString
        preloader.buffer(id, url: clip)
        defer { preloader.clear() }
        let acquired = await preloader.acquire(id)
        let loop = try XCTUnwrap(acquired)
        defer { loop.stop() }
        let player = loop.player
        XCTAssertTrue(player.isMuted)
        try VideoPlaybackModel.activateAudio(muted: true)
        XCTAssertEqual(session.category, .ambient)
        XCTAssertEqual(session.mode, .default)
        let ready = Date().addingTimeInterval(5)
        while player.currentItem?.status != .readyToPlay, Date() < ready {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let item = try XCTUnwrap(player.currentItem)
        XCTAssertEqual(item.status, .readyToPlay)
        let audio = try await item.asset.loadTracks(withMediaType: .audio)
        XCTAssertFalse(audio.isEmpty)
        try VideoPlaybackModel.activateAudio(muted: false)
        XCTAssertEqual(session.category, .playback)
        XCTAssertEqual(session.mode, .moviePlayback)
        player.isMuted = false
        player.play()
        let deadline = Date().addingTimeInterval(5)
        while player.currentTime().seconds < 0.1, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(player.timeControlStatus, .playing)
        XCTAssertFalse(player.isMuted)
        XCTAssertGreaterThan(player.volume, 0)
        XCTAssertTrue(player.currentItem?.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio } == true)
        player.isMuted = true
        try VideoPlaybackModel.activateAudio(muted: true)
        XCTAssertEqual(session.category, .ambient)
        XCTAssertEqual(session.mode, .default)
    }

    @MainActor
    func testPrerolledPlayerProvidesAFrameWhileStillPaused() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Player-level frame output requires iOS 18") }
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        let looping = LoopingPlayer()
        looping.player.isMuted = true
        looping.load(clip)
        defer { looping.stop() }
        let prepared = await looping.prepareStart()
        XCTAssertTrue(prepared)
        let sample = looping.player.videoOutput?.taggedBuffers(forHostTime: CMTime(seconds: CACurrentMediaTime(), preferredTimescale: 1_000_000_000))
        XCTAssertNotNil(sample, "preloading must provide a decoded first frame without playing the next video")
        XCTAssertEqual(looping.player.rate, 0)
    }

    @MainActor
    func testOneBackingFramePerPlayingItemWithoutPollingDuringPlaybackOrPause() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Player-level frame output requires iOS 18") }
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-continuous", withExtension: "mov",
                                                   subdirectory: "Fixtures"))
        let loop = LoopingPlayer()
        loop.player.isMuted = true
        let hold = VideoFrameHold()
        defer { hold.attach(nil); loop.stop() }
        var frames = 0
        hold.onFrame = { _ in frames += 1 }
        hold.attach(loop.player)
        hold.isVisible = true
        loop.load(clip)
        let ready = await loop.prepareStart()
        XCTAssertTrue(ready)
        XCTAssertEqual(frames, 0)
        loop.player.play()
        let deadline = ContinuousClock.now + .seconds(10)
        while frames == 0, .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(frames, 1)
        let initial = loop.player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertGreaterThan(loop.player.currentTime().seconds, initial)
        loop.player.pause()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(frames, 1)
        loop.player.play()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(frames, 1, "resuming the same item should keep its existing backing frame")
    }

    @MainActor
    func testLayerReadinessRequiresAnActualFirstFrameAndResetsForAnotherPlayer() async throws {
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        let first = LoopingPlayer(), second = LoopingPlayer()
        let view = PlayerLayerView.PlayerUIView(frame: CGRect(x: 0, y: 0, width: 180, height: 320))
        let root = UIViewController()
        root.view.addSubview(view)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let firstDrawable = expectation(description: "AVPlayerLayer displayed the first frame")
        var ready = false
        view.configure(player: first.player, gravity: .resizeAspectFill) { displayed in
            if displayed && !ready { firstDrawable.fulfill() }
            ready = displayed
        }
        XCTAssertFalse(ready, "no poster handoff before the player has even loaded a frame")
        XCTAssertEqual(view.playerLayer.opacity, 0, "an empty layer must reveal its backing poster immediately")
        first.player.isMuted = true
        var loopCount = 0
        first.onLoop = { loopCount += 1 }
        first.load(clip)
        first.player.play()
        // This tests the order of readiness and opacity events; the device swipe
        // check measures latency. Virtual decoders can start slowly on shared hosts.
        await fulfillment(of: [firstDrawable], timeout: 30)
        XCTAssertTrue(ready, "the real AVPlayerLayer must report a drawable frame")
        XCTAssertEqual(view.playerLayer.opacity, 1)
        if #available(iOS 18.0, *) {
            // Initializing the first Core Image conversion can take several display ticks
            // on the hosted simulator. The release test measures real device latency.
            let heldDeadline = Date().addingTimeInterval(15)
            while view.retainedFrame == nil, Date() < heldDeadline { try await Task.sleep(for: .milliseconds(20)) }
            let held = try XCTUnwrap(view.retainedFrame, "retain an actual decoded frame behind the video surface")
            XCTAssertGreaterThan(held.size.height, held.size.width, "apply the portrait track's display transform")
            XCTAssertLessThanOrEqual(max(held.size.width, held.size.height), 960)
            // The backing frame and the native loop notification are independent.
            // Observe both before inspecting the backing image on a virtual display.
            let frameDeadline = ContinuousClock.now.advanced(by: .seconds(12))
            while loopCount < 2 || view.retainedFrame == nil || view.retainedFrame === held {
                guard ContinuousClock.now < frameDeadline else { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertGreaterThanOrEqual(loopCount, 2, "the backing image must not freeze native playback")
            let next = try XCTUnwrap(view.retainedFrame)
            XCTAssertFalse(next === held, "the backing image must advance with the video")
            XCTAssertNotNil(view.retainedFrame, "queue replicas must not clear the frame backing")
        }
        first.stop()
        if #available(iOS 18.0, *) {
            XCTAssertNotNil(view.retainedFrame, "retain the image even while the video layer has no drawable item")
        }
        XCTAssertEqual(view.playerLayer.opacity, 1, "a queue transition must not reapply the first-frame poster")
        first.load(clip)
        first.player.play()
        let restartDeadline = Date().addingTimeInterval(5)
        while !ready || view.playerLayer.opacity == 0, Date() < restartDeadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(view.playerLayer.opacity, 1)
        view.configure(player: second.player, gravity: .resizeAspectFill) { ready = $0 }
        XCTAssertNil(view.retainedFrame, "never show a previous video's frame for another player")
        XCTAssertEqual(view.playerLayer.opacity, 0, "cover the empty replacement before a later SwiftUI update")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(ready, "a previous player's ready notification must not uncover an empty replacement")
        view.configure(player: nil, gravity: .resizeAspectFill, onReady: nil)
        first.stop()
        second.stop()
        window.isHidden = true
    }

    @MainActor
    func testEndingTheViewingSessionReplacesItsPlayerIdentity() {
        let (app, _) = createTestClient()
        let model = VideoPlaybackModel(videoId: UUID().uuidString, videos: VideosService(app: app))
        let player = model.player
        model.stop()
        XCTAssertFalse(model.player === player, "only a new viewing session should reset first-frame readiness")
        XCTAssertNil(model.player.currentItem)
    }

    @MainActor
    func testCanceledMetadataCannotRestartAStoppedCellOrReplaceItsNewLocalPlayback() async throws {
        let clip = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        PlaybackAnalytics.isEnabled = false
        defer { PlaybackAnalytics.isEnabled = true }
        for replacement in [false, true] {
            let counts = RequestCounts()
            let (app, _) = createTestClient()
            let id = "handoff-\(UUID().uuidString)"
            MockURLProtocol.requestHandler = { request in
                counts.note(request.url!.path)
                Thread.sleep(forTimeInterval: 0.2)
                return TestFixtures.mockResponse(statusCode: 200, json: "{\"success\":true,\"data\":{\"id\":\"\(id)\",\"status\":\"failed\"}}")
            }
            let model = VideoPlaybackModel(videoId: id, videos: VideosService(app: app))
            model.loadsCaptions = false
            model.loopsFromLocalCopy = false
            model.isMuted = true
            model.play()
            let deadline = Date().addingTimeInterval(2)
            while counts.count("/v1/videos/\(id)") == 0, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(counts.count("/v1/videos/\(id)"), 1)
            if replacement { model.play(file: clip) } else { model.stop() }
            try await Task.sleep(nanoseconds: 350_000_000)
            XCTAssertEqual(model.phase, replacement ? .playing : .idle)
            if !replacement { XCTAssertNil(model.player.currentItem) }
            model.stop()
        }
    }

    @MainActor
    func testPosterPreparationAndVisibleCellShareOneDecodedImageRequest() async throws {
        let counts = RequestCounts()
        let (app, session) = createTestClient()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 180)).image { context in
            UIColor.cyan.setFill(); context.fill(CGRect(x: 0, y: 0, width: 120, height: 180))
        }
        let bytes = try XCTUnwrap(image.pngData())
        MockURLProtocol.requestHandler = { request in
            let path = request.url!.path
            counts.note(path)
            if path == "/poster.png" {
                Thread.sleep(forTimeInterval: 0.1)
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, bytes)
            }
            return TestFixtures.mockResponse(statusCode: 200, json: #"{"success":true,"data":{"id":"poster","status":"ready","thumbnail_url":"https://images.test/poster.png"}}"#)
        }
        let posters = VideoPosterStore(session: session)
        let videos = VideosService(app: app)
        async let speculative = posters.load("poster", videos: videos)
        async let visible = posters.load("poster", videos: videos)
        let (first, second) = await (speculative, visible)
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertNotNil(posters.cached("poster"))
        XCTAssertEqual(counts.count("/v1/videos/poster"), 1)
        XCTAssertEqual(counts.count("/poster.png"), 1)
        posters.forget("poster")
        XCTAssertNil(posters.cached("poster"))
    }
}
#endif
