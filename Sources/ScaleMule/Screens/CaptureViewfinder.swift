#if os(iOS)
import SwiftUI
import ScaleMuleCapture

@available(iOS 17, *)
public struct CaptureViewfinder<Controls: View>: View {
    @ObservedObject private var controller: CaptureController
    private let prepareMicrophone: Bool
    private let showGrid: Bool
    private let shutterFlash: Bool
    private let shutterTick: Int
    private let controls: (Bool) -> Controls
    @State private var focusPoint: CGPoint?
    @State private var focusTick = 0

    public init(controller: CaptureController, showGrid: Bool = false, shutterFlash: Bool = false,
                shutterTick: Int = 0, prepareMicrophone: Bool = false, @ViewBuilder controls: @escaping (Bool) -> Controls) {
        self.controller = controller
        self.prepareMicrophone = prepareMicrophone
        self.showGrid = showGrid
        self.shutterFlash = shutterFlash
        self.shutterTick = shutterTick
        self.controls = controls
    }

    public var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            ZStack {
                CapturePreview(
                    controller: controller,
                    onFocus: { point in
                        focusPoint = point
                        focusTick += 1
                    },
                    onDoubleTap: { controller.switchCamera() }
                )
                .ignoresSafeArea()

                if showGrid {
                    GridOverlay()
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                if let focusPoint {
                    FocusSquare(tick: focusTick)
                        .position(focusPoint)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                controls(wide)
                Color.white
                    .opacity(shutterFlash ? 0.75 : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: shutterTick)
        .task {
            if prepareMicrophone { _ = await CaptureController.microphoneAllowed() }
            if !Task.isCancelled { controller.startSession() }
        }
        .onDisappear { controller.stopSession() }
    }

}

/// Rule-of-thirds lines.
private struct GridOverlay: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                let w = proxy.size.width, h = proxy.size.height
                for i in 1...2 {
                    let x = w * CGFloat(i) / 3, y = h * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: h))
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.7)
        }
    }
}

/// Shows where the camera is focusing, then fades.
@available(iOS 17, *)
private struct FocusSquare: View {
    @Environment(\.socialScreenStyle) private var style
    let tick: Int
    @State private var scale: CGFloat = 1.4
    @State private var opacity: Double = 1

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .stroke(style.accent, lineWidth: 1.5)
            .frame(width: 74, height: 74)
            .scaleEffect(scale)
            .opacity(opacity)
            .task(id: tick) {
                scale = 1.4
                opacity = 1
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { scale = 1 }
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(.easeOut(duration: 0.4)) { opacity = 0 }
            }
    }
}

// MARK: - Camera Preview View (UIViewRepresentable)
#endif
