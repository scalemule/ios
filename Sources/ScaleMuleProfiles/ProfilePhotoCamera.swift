#if os(iOS)
import AVFoundation
import SwiftUI
import ScaleMuleCapture

/// The SDK's profile-photo camera. It starts with the front lens and hands the
/// image to its presenter without dismissing, so the editor can replace it in
/// the same full-screen presentation.
@available(iOS 17, *)
public struct ProfilePhotoCamera: View {
    private let onCapture: (UIImage?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = CaptureController(initialCameraPosition: .front)
    @State private var permission = CaptureController.cameraPermission()
    @State private var capturing = false
    @State private var problem: String?

    public init(onCapture: @escaping (UIImage?) -> Void) {
        self.onCapture = onCapture
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch permission {
            case .authorized:
                preview
            case .denied, .restricted:
                permissionDenied
            case .notDetermined:
                ProgressView("Opening camera…").tint(.white).foregroundStyle(.white)
            @unknown default:
                ProgressView("Opening camera…").tint(.white).foregroundStyle(.white)
            }

            if capturing {
                ProgressView("Preparing your photo…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .padding(20)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityElement(children: .combine)
            }

            VStack {
                HStack {
                    Button("Cancel") { dismiss() }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 70, minHeight: 44)
                        .accessibilityIdentifier("profileCameraCancel")
                    Spacer()
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .task {
            if permission == .notDetermined {
                guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
                    problem = "This app needs a camera usage description before it can take photos."
                    return
                }
                _ = await CaptureController.requestCameraPermission()
                permission = CaptureController.cameraPermission()
            }
            if permission == .authorized { camera.startSession() }
        }
        .onDisappear { camera.stopSession() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            permission = CaptureController.cameraPermission()
            if permission == .authorized { camera.startSession() }
        }
        .alert("Camera problem", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private var preview: some View {
        GeometryReader { geometry in
            let circle = max(0, min(geometry.size.width - 48, 320))
            ZStack {
                CapturePreview(controller: camera, onFocus: { camera.focus(at: $0) }, onDoubleTap: { camera.switchCamera() })
                    .ignoresSafeArea()
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .mask {
                        Rectangle()
                            .overlay { Circle().frame(width: circle, height: circle).blendMode(.destinationOut) }
                            .compositingGroup()
                    }
                    .allowsHitTesting(false)
                Circle()
                    .stroke(.white.opacity(0.8), lineWidth: 2)
                    .frame(width: circle, height: circle)
                    .allowsHitTesting(false)

                cameraStatus

                VStack {
                    Spacer()
                    HStack {
                        Color.clear.frame(width: 56, height: 56)
                        Spacer()
                        Button(action: takePhoto) {
                            Circle()
                                .strokeBorder(.white, lineWidth: 4)
                                .background(Circle().fill(.white.opacity(0.9)).padding(8))
                                .frame(width: 76, height: 76)
                        }
                        .disabled(capturing || camera.isCapturing || !camera.isSessionRunning)
                        .accessibilityLabel("Take photo")
                        .accessibilityIdentifier("profileCameraShutter")
                        Spacer()
                        Button { camera.switchCamera() } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 56, height: 56)
                        }
                        .accessibilityLabel(camera.currentCameraPosition == .front ? "Use back camera" : "Use front camera")
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 32)
                }
            }
        }
    }

    @ViewBuilder
    private var cameraStatus: some View {
        if let interruption = camera.interruption {
            status("Camera paused", detail: interruption.message)
        } else if let error = camera.error {
            VStack(spacing: 12) {
                status("Camera unavailable", detail: error.localizedDescription)
                Button("Try again") { camera.startSession() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("cameraRetry")
            }
        } else if !camera.isSessionRunning {
            ProgressView("Starting camera…").tint(.white).foregroundStyle(.white)
        }
    }

    private func status(_ title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.fill").font(.title2)
            Text(title).font(.headline)
            Text(detail).font(.subheadline)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 310)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    private var permissionDenied: some View {
        VStack(spacing: 20) {
            Image(systemName: "camera.fill").font(.system(size: 52))
            Text("Camera access required").font(.title2.weight(.bold))
            Text("Allow camera access in Settings to take a profile photo.")
                .multilineTextAlignment(.center)
            Button("Open Settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .padding(30)
    }

    private func takePhoto() {
        guard !capturing else { return }
        capturing = true
        Task {
            do {
                let image = try await camera.capturePhoto(maxPixelDimension: 2048)
                onCapture(image)
            } catch {
                capturing = false
                problem = (error as? LocalizedError)?.errorDescription ?? "The photo could not be taken. Try again."
            }
        }
    }
}
#endif
