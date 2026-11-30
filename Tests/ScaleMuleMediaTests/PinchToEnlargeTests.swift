#if canImport(UIKit)
import SwiftUI
import UIKit
import XCTest
@testable import ScaleMuleFeed

/// What the content saw, kept outside the views.
@MainActor
private final class EnlargeProbe: ObservableObject {
    var appeared = 0
    var enlarged: [Bool] = []
}

/// Needs an object from the surrounding screen's environment, as app views do.
private struct ProbedPicture: View {
    @EnvironmentObject private var probe: EnlargeProbe
    @Environment(\.feedPostIsZoomed) private var enlarged

    var body: some View {
        Color.red
            .onAppear { probe.appeared += 1 }
            .onChange(of: enlarged) { probe.enlarged.append($0) }
    }
}

final class PinchToEnlargeTests: XCTestCase {
    @MainActor
    private func show<Screen: View>(_ screen: Screen) async throws -> (UIWindow, UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIHostingController(rootView: screen)
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        return (window, root)
    }

    @MainActor
    private func enlarging(in controller: UIViewController) -> [PinchEnlarging] {
        var found: [PinchEnlarging] = []
        if let one = controller as? PinchEnlarging { found.append(one) }
        for child in controller.children { found += enlarging(in: child) }
        return found
    }

    @MainActor
    private func scrollViews(above view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        var above = view.superview
        while let current = above {
            if let scroll = current as? UIScrollView { found.append(scroll) }
            above = current.superview
        }
        return found
    }

    @MainActor
    func testAPinchLiftsTheViewOverTheScreenAndPutsItBack() async throws {
        let probe = EnlargeProbe()
        let (window, root) = try await show(
            ScrollView {
                VStack(spacing: 20) {
                    Color.blue.frame(height: 120)
                    PinchToEnlarge(maximum: 4) { ProbedPicture() }
                        .frame(height: 240)
                    Color.blue.frame(height: 900)
                }
            }
            .environmentObject(probe)
        )
        defer { window.isHidden = true }

        // The object from the screen's environment reached the content.
        XCTAssertEqual(probe.appeared, 1)
        let controller = try XCTUnwrap(enlarging(in: root).first)
        let controllerView = try XCTUnwrap((controller as? UIViewController)?.view)
        let home = controllerView.convert(controllerView.bounds, to: window)
        XCTAssertEqual(home.height, 240, accuracy: 0.5)
        let lists = scrollViews(above: controllerView)
        XCTAssertFalse(lists.isEmpty)
        XCTAssertFalse(controller.isLifted)
        let picture = controller.liftedView
        let hosted = try XCTUnwrap(picture.subviews.first)

        let pinched = CGPoint(x: home.midX + 40, y: home.midY - 30)
        controller.beginEnlarging(at: pinched, touches: 2)
        XCTAssertTrue(controller.isLifted)
        XCTAssertTrue(picture.superview === window, "the picture is above everything in the window")
        XCTAssertTrue(window.subviews.last === picture)
        XCTAssertEqual(picture.frame.origin.x, home.origin.x, accuracy: 0.5)
        XCTAssertEqual(picture.frame.origin.y, home.origin.y, accuracy: 0.5)
        XCTAssertTrue(lists.allSatisfy { !$0.panGestureRecognizer.isEnabled }, "the list stands still during a pinch")

        controller.updateEnlarging(scale: 2, at: pinched, touches: 2)
        XCTAssertEqual(picture.transform.a, 2, accuracy: 0.001)
        // The point under the fingers has not moved.
        let local = CGPoint(x: home.width / 2 + 40, y: home.height / 2 - 30)
        let onScreen = picture.convert(local, to: window)
        XCTAssertEqual(onScreen.x, pinched.x, accuracy: 0.5)
        XCTAssertEqual(onScreen.y, pinched.y, accuracy: 0.5)

        controller.updateEnlarging(scale: 9, at: pinched, touches: 2)
        XCTAssertEqual(picture.transform.a, 4, accuracy: 0.001, "no larger than the maximum")

        // A finger lifts: the middle of the fingers jumps, the picture does not.
        let before = picture.transform
        controller.updateEnlarging(scale: 9, at: CGPoint(x: pinched.x + 70, y: pinched.y + 50), touches: 1)
        XCTAssertEqual(picture.transform.tx, before.tx, accuracy: 0.001)
        XCTAssertEqual(picture.transform.ty, before.ty, accuracy: 0.001)

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(probe.enlarged, [true], "the content knows it is enlarged")
        XCTAssertTrue(picture.subviews.first === hosted, "the same hosted view the whole time")
        XCTAssertEqual(probe.appeared, 1)

        controller.endEnlarging(animated: false)
        XCTAssertFalse(controller.isLifted)
        XCTAssertTrue(picture.superview === controllerView)
        XCTAssertTrue(picture.transform.isIdentity)
        XCTAssertEqual(picture.frame, controllerView.bounds)
        XCTAssertTrue(lists.allSatisfy { $0.panGestureRecognizer.isEnabled }, "the list scrolls again")
        XCTAssertEqual(window.subviews.count, 1, "nothing is left over the screen")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(probe.enlarged, [true, false])
        XCTAssertEqual(probe.appeared, 1)
    }

    @MainActor
    func testAnimatedReleaseSpringsBackAndTheNextPinchWorks() async throws {
        var enlargements = 0
        let (window, root) = try await show(
            PinchToEnlarge(maximum: 3, onEnlarge: { enlargements += 1 }) { Color.green }
                .frame(width: 300, height: 200)
        )
        defer { window.isHidden = true }
        let controller = try XCTUnwrap(enlarging(in: root).first)
        let controllerView = try XCTUnwrap((controller as? UIViewController)?.view)
        let centre = controllerView.convert(CGPoint(x: 150, y: 100), to: window)

        controller.beginEnlarging(at: centre, touches: 2)
        controller.updateEnlarging(scale: 2.5, at: centre, touches: 2)
        controller.endEnlarging(animated: true)
        XCTAssertEqual(enlargements, 1)
        // Still on its way back: a new pinch waits for it.
        controller.beginEnlarging(at: centre, touches: 2)
        XCTAssertTrue(controller.isLifted)
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertFalse(controller.isLifted)
        XCTAssertEqual(window.subviews.count, 1)

        // A pinch that never enlarged is not reported.
        controller.beginEnlarging(at: centre, touches: 2)
        XCTAssertTrue(controller.isLifted)
        controller.updateEnlarging(scale: 0.6, at: centre, touches: 2)
        XCTAssertEqual(controller.liftedView.transform.a, 1, accuracy: 0.001, "never smaller than its place")
        controller.endEnlarging(animated: false)
        XCTAssertFalse(controller.isLifted)
        XCTAssertEqual(enlargements, 1)
    }

    @MainActor
    func testAMaximumOfOneNeverLifts() async throws {
        let (window, root) = try await show(
            PinchToEnlarge(maximum: 1) { Color.green }.frame(width: 300, height: 200)
        )
        defer { window.isHidden = true }
        let controller = try XCTUnwrap(enlarging(in: root).first)
        controller.beginEnlarging(at: CGPoint(x: 195, y: 422), touches: 2)
        XCTAssertFalse(controller.isLifted)
    }

    @MainActor
    func testLeavingTheScreenWhileEnlargedPutsEverythingBack() async throws {
        let (window, root) = try await show(
            PinchToEnlarge(maximum: 4) { Color.green }.frame(width: 300, height: 200)
        )
        defer { window.isHidden = true }
        let controller = try XCTUnwrap(enlarging(in: root).first)
        controller.beginEnlarging(at: CGPoint(x: 195, y: 422), touches: 2)
        controller.updateEnlarging(scale: 3, at: CGPoint(x: 195, y: 422), touches: 2)
        XCTAssertEqual(window.subviews.count, 3)

        window.rootViewController = UIViewController()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(controller.isLifted)
        XCTAssertFalse(window.subviews.contains { $0 === controller.liftedView })
        XCTAssertTrue(controller.liftedView.transform.isIdentity)
    }
}
#endif
