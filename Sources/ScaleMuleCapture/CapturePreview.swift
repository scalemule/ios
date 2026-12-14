#if canImport(UIKit) && !os(watchOS)
import AVFoundation
import SwiftUI
import UIKit

/// Shows the camera session. The controller's preview layer follows the view
/// bounds and shows the picture as soon as the session runs; a
/// rotation coordinator keeps it (and the photo) level when the phone turns.
/// Tap focuses there, double-tap switches cameras, pinch zooms.
@available(iOS 17.0, *)
public struct CapturePreview: UIViewRepresentable {
    @ObservedObject var cameraManager: CaptureController
    var onFocus: (CGPoint) -> Void
    var onDoubleTap: () -> Void

    public init(controller: CaptureController, onFocus: @escaping (CGPoint) -> Void = { _ in }, onDoubleTap: @escaping () -> Void = {}) {
        self.cameraManager = controller
        self.onFocus = onFocus
        self.onDoubleTap = onDoubleTap
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.mount(cameraManager)

        let coordinator = context.coordinator
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: doubleTap)
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched(_:)))
        [doubleTap, tap, pinch].forEach(view.addGestureRecognizer)
        return view
    }

    public func updateUIView(_ view: PreviewUIView, context: Context) {
        if view.previewLayer !== cameraManager.previewLayer {
            view.unmount(context.coordinator.cameraManager)
            view.mount(cameraManager)
        }
        view.follow(cameraManager.currentDevice)
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.cameraManager = cameraManager
        coordinator.onFocus = onFocus
        coordinator.onDoubleTap = onDoubleTap
    }

    public static func dismantleUIView(_ view: PreviewUIView, coordinator: Coordinator) {
        view.unmount(coordinator.cameraManager)
        coordinator.view = nil
        coordinator.cameraManager = nil
    }

    @MainActor
    public final class Coordinator: NSObject {
        weak var view: PreviewUIView?
        var cameraManager: CaptureController?
        var onFocus: (CGPoint) -> Void = { _ in }
        var onDoubleTap: () -> Void = {}

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let point = gesture.location(in: view)
            cameraManager?.focus(at: view.previewLayer.captureDevicePointConverted(fromLayerPoint: point))
            onFocus(point)
        }

        @objc func doubleTapped() { onDoubleTap() }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began: cameraManager?.pinch(began: true, scale: gesture.scale)
            case .changed: cameraManager?.pinch(began: false, scale: gesture.scale)
            default: break
            }
        }
    }

    public final class PreviewUIView: UIView {
        public private(set) lazy var previewLayer = AVCaptureVideoPreviewLayer()

        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?
        var onScreenCaptureChange: ((Bool) -> Void)?

        override public init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            registerForTraitChanges([UITraitSceneCaptureState.self]) { (view: PreviewUIView, _: UITraitCollection) in
                view.reportScreenCaptureState()
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func mount(_ controller: CaptureController) {
            previewLayer = controller.previewLayer
            previewLayer.videoGravity = .resizeAspectFill
            layer.addSublayer(previewLayer)
            setNeedsLayout()
            controller.captureRotationAngle = { [weak self] in self?.captureRotationAngle }
            onScreenCaptureChange = { [weak self, weak controller] captured in
                Task { @MainActor in
                    guard let self, let controller, self.ownsPreview,
                          self.previewLayer === controller.previewLayer,
                          controller.isPreviewScreenCaptured != captured else { return }
                    controller.isPreviewScreenCaptured = captured
                }
            }
            reportScreenCaptureState()
        }

        // SwiftUI can mount the replacement before dismantling the old view.
        // Late layout, rotation and teardown must leave the new owner alone.
        private var ownsPreview: Bool { previewLayer.superlayer === layer }

        func unmount(_ controller: CaptureController?) {
            onScreenCaptureChange = nil
            observation?.invalidate()
            observation = nil
            coordinator = nil
            guard ownsPreview else { return }
            previewLayer.removeFromSuperlayer()
            guard let controller, controller.previewLayer === previewLayer else { return }
            controller.captureRotationAngle = { nil }
            Task { @MainActor [weak controller] in
                guard let controller, controller.previewLayer.superlayer == nil,
                      controller.isPreviewScreenCaptured else { return }
                controller.isPreviewScreenCaptured = false
            }
        }

        override public func layoutSubviews() {
            super.layoutSubviews()
            guard ownsPreview else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
        }

        override public func didMoveToWindow() {
            super.didMoveToWindow()
            reportScreenCaptureState()
        }

        private func reportScreenCaptureState() {
            onScreenCaptureChange?(window != nil && traitCollection.sceneCaptureState == .active)
        }

        var captureRotationAngle: CGFloat? { coordinator?.videoRotationAngleForHorizonLevelCapture }

        func follow(_ device: AVCaptureDevice?) {
            guard ownsPreview, let device else { return }
            if let coordinator, coordinator.device == device {
                // The preview connection can appear after the coordinator: re-apply.
                apply(coordinator.videoRotationAngleForHorizonLevelPreview)
                return
            }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            self.coordinator = coordinator
            apply(coordinator.videoRotationAngleForHorizonLevelPreview)
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async { [weak self, weak coordinator] in
                    guard let self, let coordinator, self.coordinator === coordinator else { return }
                    self.apply(angle)
                }
            }
        }

        private func apply(_ angle: CGFloat) {
            guard ownsPreview, let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }
}
#endif
