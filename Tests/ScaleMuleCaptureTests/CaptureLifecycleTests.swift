import XCTest
@testable import ScaleMuleCapture

final class CaptureLifecycleTests: XCTestCase {
    func testForegroundDoesNotOpenCameraUntilRequested() {
        var lifecycle = CaptureSessionLifecycle(isBackgrounded: true)
        lifecycle.isBackgrounded = false
        XCTAssertFalse(lifecycle.shouldRun)
    }

    func testBackgroundResumePreservesCameraIntent() {
        var lifecycle = CaptureSessionLifecycle()
        lifecycle.requestStart()
        XCTAssertTrue(lifecycle.shouldRun)
        lifecycle.isBackgrounded = true
        XCTAssertFalse(lifecycle.shouldRun)
        lifecycle.isBackgrounded = false
        XCTAssertTrue(lifecycle.shouldRun)
    }

    func testLeavingCaptureDuringInterruptionPreventsLateResume() {
        var lifecycle = CaptureSessionLifecycle()
        lifecycle.requestStart()
        lifecycle.isBackgrounded = true
        lifecycle.requestStop()
        lifecycle.isBackgrounded = false
        XCTAssertFalse(lifecycle.shouldRun, "A late foreground or interruption-ended event must not restart a hidden camera")
        XCTAssertFalse(lifecycle.recoverAfterMediaServicesReset())
    }

    func testCameraOpenedInBackgroundWaitsForForeground() {
        var lifecycle = CaptureSessionLifecycle(isBackgrounded: true)
        lifecycle.requestStart()
        XCTAssertFalse(lifecycle.shouldRun)
        lifecycle.isBackgrounded = false
        XCTAssertTrue(lifecycle.shouldRun)
    }

    func testMediaServicesResetRecoveryIsBoundedAndManualRetryRenewsIt() {
        var lifecycle = CaptureSessionLifecycle()
        lifecycle.requestStart()
        XCTAssertTrue(lifecycle.recoverAfterMediaServicesReset())
        XCTAssertFalse(lifecycle.recoverAfterMediaServicesReset(), "Repeated failures must surface rather than loop")
        lifecycle.requestStart()
        XCTAssertTrue(lifecycle.recoverAfterMediaServicesReset())
    }

    func testBackgroundMediaResetDoesNotStartCameraOrConsumeForegroundRecovery() {
        var lifecycle = CaptureSessionLifecycle()
        lifecycle.requestStart()
        lifecycle.isBackgrounded = true
        XCTAssertFalse(lifecycle.recoverAfterMediaServicesReset())
        lifecycle.isBackgrounded = false
        XCTAssertTrue(lifecycle.recoverAfterMediaServicesReset())
    }

    func testUnknownInterruptionHasHonestFallback() {
        XCTAssertEqual(CaptureInterruption(reasonCode: -1), .unavailable)
        XCTAssertEqual(CaptureInterruption(reasonCode: 3), .cameraInUse)
        XCTAssertEqual(CaptureInterruption(reasonCode: 2), .microphoneInUse)
    }
}

#if canImport(UIKit) && !os(watchOS)
import UIKit
import AVFoundation

@available(iOS 17.0, *)
@MainActor
final class CaptureScreenSharingTests: XCTestCase {
    func testTeardownRetainsPreviewConnectionAcrossRepeatedMounts() async {
        let camera = CaptureController()
        let original = camera.previewLayer
        for _ in 0..<40 {
            let view = CapturePreview.PreviewUIView(frame: CGRect(x: 0, y: 0, width: 240, height: 320))
            view.mount(camera)
            view.layoutIfNeeded()
            XCTAssertTrue(view.previewLayer === original)
            XCTAssertTrue(original.session === camera.session)
            XCTAssertEqual(original.frame, view.bounds)
            let coordinator = CapturePreview(controller: camera).makeCoordinator()
            coordinator.cameraManager = camera
            CapturePreview.dismantleUIView(view, coordinator: coordinator)
            XCTAssertNil(original.superlayer)
            XCTAssertTrue(original.session === camera.session, "Teardown must not rebuild the capture graph")
            XCTAssertNil(coordinator.cameraManager)
        }
        XCTAssertFalse(camera.session.isRunning)
    }

    func testLateDismantleAndLayoutLeaveReplacementPreviewIntact() async {
        let camera = CaptureController()
        let old = CapturePreview.PreviewUIView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let current = CapturePreview.PreviewUIView(frame: CGRect(x: 0, y: 0, width: 360, height: 480))
        old.mount(camera)
        current.mount(camera)
        current.layoutIfNeeded()
        old.layoutIfNeeded()
        old.unmount(camera)
        XCTAssertTrue(camera.previewLayer.superlayer === current.layer)
        XCTAssertEqual(camera.previewLayer.frame, current.bounds)
        XCTAssertTrue(camera.previewLayer.session === camera.session)
        current.unmount(camera)
        XCTAssertNil(camera.previewLayer.superlayer)
    }

    func testControllerReplacementCannotReuseTheOldSessionOrScreenState() async {
        let old = CaptureController()
        let current = CaptureController()
        let view = CapturePreview.PreviewUIView(frame: CGRect(x: 0, y: 0, width: 240, height: 320))
        view.mount(old)
        let staleReport = view.onScreenCaptureChange
        view.unmount(old)
        view.mount(current)
        staleReport?(true)
        await Task.yield()
        XCTAssertNil(old.previewLayer.superlayer)
        XCTAssertTrue(old.previewLayer.session === old.session)
        XCTAssertTrue(view.previewLayer === current.previewLayer)
        XCTAssertTrue(view.previewLayer.session === current.session)
        XCTAssertFalse(old.isPreviewScreenCaptured)
        XCTAssertFalse(current.isPreviewScreenCaptured)
        view.unmount(current)
    }

    func testPreviewReportsCaptureChangesAndClearsWhenDetached() async {
        let view = CapturePreview.PreviewUIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        var states: [Bool] = []
        view.onScreenCaptureChange = { states.append($0) }
        let controller = UIViewController()
        controller.view.addSubview(view)
        let window = UIWindow(frame: view.bounds)
        window.rootViewController = controller
        window.isHidden = false
        view.traitOverrides.sceneCaptureState = .active
        view.updateTraitsIfNeeded()
        await Task.yield()
        XCTAssertEqual(states.last, true)
        view.traitOverrides.sceneCaptureState = .inactive
        view.updateTraitsIfNeeded()
        await Task.yield()
        XCTAssertEqual(states.last, false)
        view.traitOverrides.sceneCaptureState = .active
        view.updateTraitsIfNeeded()
        await Task.yield()
        XCTAssertEqual(states.last, true)
        view.removeFromSuperview()
        XCTAssertEqual(states.last, false, "Leaving a mirrored preview must not leave a stale warning")
        window.isHidden = true
    }
}
#endif
