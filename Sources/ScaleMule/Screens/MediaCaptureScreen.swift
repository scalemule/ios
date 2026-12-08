#if os(iOS)
import SwiftUI
import AVFoundation
import PhotosUI
import CoreTransferable
import ScaleMuleCapture
import ScaleMuleMediaEditing
import ScaleMuleMediaPosts
import ScaleMuleMediaQueue
import ScaleMuleLocation

@available(iOS 17, *)
public struct MediaCaptureScreen<Policy: View>: View {
    @Environment(\.socialScreenStyle) private var style
    let queue: MediaUploadQueue
    let settings: LocationSettings
    let includesLocation: Bool
    let looks: [PhotoLook]
    let initialPhoto: () -> UIImage?
    let initialVideo: () -> VideoEdit?
    let initialChoices: () -> LocationChoices?
    let onQueued: () -> Void
    let policy: () -> Policy

    public init(queue: MediaUploadQueue, includesLocation: Bool = false, settings: LocationSettings = .standard,
                looks: [PhotoLook] = PhotoLook.allCases, initialPhoto: @autoclosure @escaping () -> UIImage? = nil,
                initialVideo: @autoclosure @escaping () -> VideoEdit? = nil,
                initialChoices: @autoclosure @escaping () -> LocationChoices? = nil, onQueued: @escaping () -> Void = {},
                @ViewBuilder policy: @escaping () -> Policy = { EmptyView() }) {
        self.queue = queue
        self.includesLocation = includesLocation
        self.settings = settings
        self.looks = looks
        self.initialPhoto = initialPhoto
        self.initialVideo = initialVideo
        self.initialChoices = initialChoices
        self.onQueued = onQueued
        self.policy = policy
    }
    @Environment(\.scenePhase) private var scenePhase
    /// The ScaleMule SDK camera: photos and multi-clip video takes (60 s).
    @StateObject private var cameraManager = CaptureController(maxVideoSeconds: 60)
    /// The ScaleMule SDK's location: real, fresh fixes only.
    @ObservedObject private var location = LocationAccess.shared
    /// On iPhone the screen stays upright; icons turn to face the person and
    /// the photo comes out landscape when the phone is on its side.
    @ObservedObject private var tilt = DeviceTilt.shared

    @State private var permissionStatus: AVAuthorizationStatus = .notDetermined
    @State private var showPreview = false
    @State private var openedInitialMedia = false
    @State private var isUploading = false

    @State private var showGrid = false
    @State private var shutterFlash = false
    @State private var shutterTick = 0
    @State private var captureProblem: String?

    /// Picking from the library (Apple's picker: no permission needed).
    @State private var importItem: PhotosPickerItem?
    @State private var importing = false
    /// A photo picked from the library (camera photos come from the controller).
    @State private var importedImage: UIImage?
    /// The take (or picked video) being edited before posting.
    @State private var videoEdit: EditingTake?
    @State private var confirmDiscardTake = false
    /// The shutter is held: a video starts after a short hold.
    @State private var pressing = false
    @State private var holdTask: Task<Void, Never>?

    /// Where and when it was taken: goes into the uploaded file only, for
    /// ScaleMule to keep privately.
    @State private var capture: CaptureLocation?
    /// The ways that place can be shared (venue, city, spot) and the pick.
    @State private var choices: LocationChoices?
    @State private var locating = false
    @State private var locationSelection = LocationSelection(kind: .city)
    /// Which photo or take the location being looked up belongs to: a late
    /// answer for an earlier one is dropped, never put on the next.
    @State private var locationToken = UUID()

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch permissionStatus {
            case .authorized:
                cameraContent
            case .denied, .restricted:
                CapturePermissionDenied()
            case .notDetermined:
                requestingPermissionView
            @unknown default:
                requestingPermissionView
            }
        }
        .task {
            if !openedInitialMedia, let sample = initialPhoto() {
                openedInitialMedia = true
                importedImage = sample
                showPreview = true
                return
            }
            if !openedInitialMedia, let initialVideo = initialVideo() {
                openedInitialMedia = true
                choices = initialChoices()
                locationSelection = LocationSelection(kind: .city)
                do {
                    let draft = try await Task.detached { try CaptureMovie.copyForEditing(initialVideo) }.value
                    guard !Task.isCancelled else {
                        for file in draft.clips { try? FileManager.default.removeItem(at: file) }
                        return
                    }
                    videoEdit = EditingTake(edit: draft)
                } catch { showCaptureProblem("That video couldn’t be opened.") }
                return
            }
            checkPermission()
            if includesLocation { location.requestPermission(); location.startWatching() }
        }
        .onDisappear { if includesLocation { location.stopWatching() }; holdTask?.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { checkPermission() }
        }
        .onChange(of: cameraManager.capturedImage) { _, newImage in
            if newImage != nil, !showPreview {
                takeHere()
                showPreview = true
            }
        }
        .onChange(of: importItem) { _, item in
            guard let item else { return }
            importItem = nil
            Task { await importPhoto(item) }
        }
        .onChange(of: importedImage) { _, image in
            if image != nil { showPreview = true }
        }
        // A full take (60 s) opens the editor by itself.
        .onChange(of: cameraManager.isRecording) { _, recording in
            if !recording && cameraManager.isTakeFull { finishTake() }
        }
        .fullScreenCover(item: $videoEdit) { take in
            let edit = take.edit
            MediaVideoEditor(
                edit: edit, ownsClipFiles: true, looks: looks,
                onCancel: {
                    for clip in edit.clips { try? FileManager.default.removeItem(at: clip) }
                    videoEdit = nil
                    clearLocation()
                },
                accessory: { locationChip },
                onShare: { finished, _, caption in shareVideo(finished, caption: caption) }
            )
        }
        .confirmationDialog("Discard this video?", isPresented: $confirmDiscardTake, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { cameraManager.discardTake() }
            Button("Keep recording", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showPreview) {
            if let image = importedImage ?? cameraManager.capturedImage {
                MediaPhotoEditor(
                    image: image, isUploading: $isUploading, looks: looks,
                    onRetake: {
                        cameraManager.clearCapturedImage()
                        importedImage = nil
                        clearLocation()
                        showPreview = false
                    },
                    accessory: { locationChip }, policy: policy,
                    submit: { _, caption, finished in
                        await uploadPhoto(finished, caption: caption)
                        return nil
                    }
                )
            }
        }
    }

    @ViewBuilder private var locationChip: some View {
        if includesLocation {
            CaptureLocationChip(choices: choices, locating: locating, settings: settings, selection: $locationSelection)
        }
    }

    // MARK: - Camera Content

    private var cameraContent: some View {
        CaptureViewfinder(controller: cameraManager, showGrid: showGrid, shutterFlash: shutterFlash, shutterTick: shutterTick) { wide in
            statusOverlay
            if wide { wideControls } else { tallControls }
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if let captureProblem {
            Text(captureProblem)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .screenMaterial(in: .capsule)
                .transition(.opacity)
        }
        CaptureAvailabilityOverlay(camera: cameraManager)
    }

    // MARK: - Layouts

    /// Phones held upright: tools top right, lens buttons and shutter at the bottom.
    private var tallControls: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                if cameraManager.hasTake {
                    takeButton(symbol: "xmark", label: "Discard video") { confirmDiscardTake = true }
                        .disabled(cameraManager.isRecording)
                        .padding(.leading, 14)
                }
                Spacer()
                toolRail
            }
            .padding(.top, 8)
            .padding(.trailing, 14)

            Spacer()

            if !cameraManager.zoomPresets.isEmpty {
                zoomBar
                    .padding(.bottom, 18)
            }

            if cameraManager.hasTake {
                TakeProgressBar(
                    clips: cameraManager.clips.map(\.duration),
                    recording: cameraManager.isRecording ? cameraManager.recordedSeconds - cameraManager.clipsDuration : nil,
                    maxSeconds: cameraManager.maxVideoSeconds
                )
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
            }

            ZStack {
                shutterButton
                HStack {
                    if cameraManager.hasTake {
                        takeButton(symbol: "delete.left", label: "Delete last clip") { cameraManager.deleteLastClip() }
                            .disabled(cameraManager.isRecording || cameraManager.clips.isEmpty)
                    } else {
                        libraryButton
                    }
                    Spacer()
                    if cameraManager.hasTake {
                        takeButton(symbol: "checkmark", label: "Done", prominent: true) { finishTake() }
                            .disabled(cameraManager.isRecording || cameraManager.clips.isEmpty)
                            .accessibilityIdentifier("finishTake")
                    }
                }
                .padding(.horizontal, 32)
            }
            .padding(.bottom, 18)
        }
    }

    private var libraryButton: some View {
        PhotosPicker(selection: $importItem, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
            ZStack {
                if importing {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .rotationEffect(tilt.angle)
                        .animation(.snappy(duration: 0.3), value: tilt.angle)
                }
            }
            .frame(width: 52, height: 52)
            .screenMaterial(in: .circle)
        }
        .disabled(importing)
        .accessibilityLabel("Choose from your photos")
        .accessibilityIdentifier("cameraLibrary")
    }

    /// iPad held sideways: shutter on the trailing edge, centred. (iPhone
    /// screens stay upright, so a phone always uses the tall layout.)
    private var wideControls: some View {
        HStack(spacing: 0) {
            Spacer()
            if !cameraManager.zoomPresets.isEmpty {
                zoomBar
                    .padding(.trailing, 18)
            }
            VStack(spacing: 0) {
                toolRail
                    .padding(.top, 8)
                Spacer()
                shutterButton
                Spacer()
                Color.clear.frame(height: 44)
            }
            .padding(.trailing, 20)
        }
    }

    // MARK: - Tools

    private var toolRail: some View {
        VStack(spacing: 6) {
            railButton(symbol: "arrow.triangle.2.circlepath.camera", label: "Switch camera") {
                cameraManager.switchCamera()
            }
            .disabled(!cameraManager.canSwitchCamera)
            .opacity(cameraManager.canSwitchCamera ? 1 : 0.4)
            .accessibilityIdentifier("cameraSwitch")

            if cameraManager.hasFlash {
                railButton(symbol: flashIconName, label: flashLabel, highlighted: cameraManager.flashMode == .on) {
                    cameraManager.toggleFlash()
                }
                .accessibilityIdentifier("cameraFlash")
            }

            railButton(symbol: "grid", label: showGrid ? "Hide grid" : "Show grid", highlighted: showGrid) {
                showGrid.toggle()
            }
            .accessibilityIdentifier("cameraGrid")
        }
        .padding(.vertical, 6)
        .screenMaterial(in: .capsule)
    }

    private func railButton(symbol: String, label: String, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundColor(highlighted ? style.accent : .white)
                .frame(width: 44, height: 44)
                .rotationEffect(tilt.angle)
                .animation(.snappy(duration: 0.3), value: tilt.angle)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private var flashIconName: String {
        switch cameraManager.flashMode {
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        case .off: return "bolt.slash"
        @unknown default: return "bolt.badge.automatic"
        }
    }

    private var flashLabel: String {
        switch cameraManager.flashMode {
        case .auto: return "Flash: auto"
        case .on: return "Flash: on"
        default: return "Flash: off"
        }
    }

    private var zoomBar: some View {
        let presets = cameraManager.zoomPresets
        let current = cameraManager.displayZoom
        // The button for the lens in use: the highest one at or below the zoom.
        let active = presets.last(where: { $0.display <= current + 0.05 }) ?? presets.first
        return HStack(spacing: 4) {
            ForEach(presets) { preset in
                let selected = preset == active
                Button {
                    cameraManager.zoom(to: preset)
                } label: {
                    Text(selected ? zoomText(current) : preset.label)
                        .font(.system(size: selected ? 13 : 12, weight: .bold).monospacedDigit())
                        .foregroundColor(selected ? style.accent : .white)
                        .frame(width: selected ? 40 : 32, height: selected ? 40 : 32)
                        .background(Circle().fill(Color.black.opacity(selected ? 0.55 : 0.35)))
                        .rotationEffect(tilt.angle)
                        .animation(.snappy(duration: 0.3), value: tilt.angle)
                }
                .accessibilityLabel("Zoom \(preset.label)×")
            }
        }
        .padding(4)
        .screenMaterial(in: .capsule)
        .animation(.snappy(duration: 0.2), value: current)
    }

    private func zoomText(_ value: CGFloat) -> String {
        let rounded = (value * 10).rounded() / 10
        let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
        return text + "×"
    }

    /// Tap for a photo; hold for a video (up to 60 s), release to stop.
    private var shutterButton: some View {
        let recording = cameraManager.isRecording
        let progress = cameraManager.recordedSeconds / cameraManager.maxVideoSeconds
        return ZStack {
            Circle()
                .stroke(Color.white, lineWidth: 6)
                .frame(width: recording ? 96 : 82, height: recording ? 96 : 82)
            if recording {
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.red, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 96, height: 96)
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.red)
                    .frame(width: 34, height: 34)
            } else {
                Circle()
                    .fill(cameraManager.isCapturing || pressing ? style.accent.opacity(0.6) : Color.white.opacity(0.08))
                    .frame(width: 70, height: 70)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .scaleEffect(pressing && !recording ? 0.9 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: pressing)
        .animation(.snappy(duration: 0.2), value: recording)
        .overlay(alignment: .top) {
            if recording {
                Text(Self.clock(cameraManager.recordedSeconds))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.red, in: Capsule())
                    .offset(y: -40)
            }
        }
        .contentShape(Circle())
        .onLongPressGesture(minimumDuration: 600, maximumDistance: 120, perform: {}, onPressingChanged: shutterPressed)
        .allowsHitTesting(cameraManager.isSessionRunning && !cameraManager.isCapturing)
        .accessibilityElement()
        .accessibilityLabel(recording ? "Stop recording" : "Take photo")
        .accessibilityHint("Hold to record a video")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { capturePhoto() }
        .accessibilityAction(named: "Record video") { cameraManager.startClip() }
        .accessibilityIdentifier("cameraShutter")
    }

    /// Hold to record, release to pause; hold again to add a clip (TikTok
    /// style). With no take started, a tap takes a photo.
    private func shutterPressed(_ down: Bool) {
        if down {
            pressing = true
            holdTask?.cancel()
            if cameraManager.hasTake {
                cameraManager.startClip()
                return
            }
            holdTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, pressing else { return }
                cameraManager.startClip()
            }
        } else {
            pressing = false
            holdTask?.cancel()
            if cameraManager.isRecording {
                cameraManager.stopClip()
            } else if !cameraManager.hasTake {
                capturePhoto()
            }
        }
    }

    /// The clips so far go to the editor.
    private func finishTake() {
        guard !cameraManager.isRecording, !cameraManager.clips.isEmpty else { return }
        takeHere()
        videoEdit = EditingTake(edit: VideoEdit(clips: cameraManager.finishTake()))
    }

    private func takeButton(symbol: String, label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(prominent ? style.onAccent : .white)
                .frame(width: 52, height: 52)
                .background(prominent ? style.accent : Color.clear, in: Circle())
                .screenMaterial(in: .circle)
        }
        .accessibilityLabel(label)
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: - Requesting Permission View

    private var requestingPermissionView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.5)

            Text("Requesting camera access...")
                .font(.headline)
                .foregroundColor(.white)
        }
        .onAppear {
            requestPermission()
        }
    }

    // MARK: - Actions

    private func checkPermission() {
        permissionStatus = CaptureController.cameraPermission()
    }

    private func requestPermission() {
        Task {
            let granted = await CaptureController.requestCameraPermission()
            await MainActor.run {
                permissionStatus = granted ? .authorized : .denied
            }
        }
    }

    private func capturePhoto() {
        shutterTick += 1
        withAnimation(.easeOut(duration: 0.05)) { shutterFlash = true }
        withAnimation(.easeIn(duration: 0.25).delay(0.08)) { shutterFlash = false }
        Task {
            do {
                _ = try await cameraManager.capturePhoto()
            } catch CaptureError.alreadyCapturing {
                // A second tap while the first photo is still being taken.
            } catch {
                showCaptureProblem((error as? CaptureError)?.localizedDescription ?? CaptureError.imageConversionFailed.localizedDescription)
            }
        }
    }

    /// Load the picked photo at full quality and read where it was taken.
    private func importPhoto(_ item: PhotosPickerItem) async {
        importing = true
        defer { importing = false }
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try? await item.loadTransferable(type: CaptureMovie.self) else {
                showCaptureProblem("That video couldn't be opened.")
                return
            }
            // Where it was recorded (its own metadata), never where the phone is now.
            use(await CaptureMetadata.location(inVideo: movie.url))
            videoEdit = EditingTake(edit: VideoEdit(clips: [movie.url]))
            return
        }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else {
            showCaptureProblem("That photo couldn't be opened.")
            return
        }
        // Where it was taken (its own GPS), never where the phone is now.
        use(CaptureMetadata.location(inImage: data))
        importedImage = image
    }

    // MARK: - Location

    /// A camera photo or take: where the phone is now (a real, fresh fix).
    private func takeHere() {
        guard includesLocation, location.isOn else {
            use(nil)
            return
        }
        let takenAt = Date()
        let token = UUID()
        locationToken = token
        capture = nil
        choices = nil
        locating = true
        Task {
            let here = await location.freshLocation(maxAge: 120, timeout: 8)
            guard locationToken == token else { return }
            use(here.map { CaptureLocation($0, takenAt: takenAt) })
        }
    }

    /// Resolve how this place can be shared; the app's default is chosen.
    private func use(_ found: CaptureLocation?) {
        let token = UUID()
        locationToken = token
        guard includesLocation else { return }
        capture = found
        choices = nil
        guard let found else {
            locating = false
            locationSelection = LocationSelection(kind: .none)
            return
        }
        locating = true
        Task {
            let resolved = await PlaceResolver.shared.choices(for: found.location)
            guard locationToken == token else { return }
            choices = resolved
            locationSelection = LocationSelection(kind: resolved.defaultKind(settings))
            locating = false
        }
    }

    private func clearLocation() {
        locationToken = UUID()
        capture = nil
        choices = nil
        locating = false
    }

    private func showCaptureProblem(_ message: String) {
        withAnimation { captureProblem = message }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if captureProblem == message { withAnimation { captureProblem = nil } }
        }
    }

    /// Hand the edited video to the posting queue (it joins, trims, uploads and posts it).
    private func shareVideo(_ edit: VideoEdit, caption: String) {
        queue.post(
            video: edit,
            attributes: MediaPostAttributes.make(caption: caption, location: locationSelection.location(in: choices)),
            capture: capture
        )
        videoEdit = nil
        clearLocation()
        onQueued()
    }

    /// Hand the photo to the posting queue and go back to the feed at once;
    /// the feed shows it uploading (Instagram does the same).
    private func uploadPhoto(_ image: UIImage, caption: String) async {
        queue.post(
            photo: image,
            attributes: MediaPostAttributes.make(caption: caption, location: locationSelection.location(in: choices)),
            capture: capture
        )
        showPreview = false
        cameraManager.clearCapturedImage()
        importedImage = nil
        clearLocation()
        onQueued()
    }
}

// MARK: - Pieces

// MARK: - Permission Denied View

@available(iOS 17, *)
private struct CapturePermissionDenied: View {
    @Environment(\.socialScreenStyle) private var style
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "camera.fill")
                .font(.system(size: 60))
                .foregroundColor(style.accent)

            Text("Camera Access Required")
                .font(.title2.weight(.bold))
                .foregroundColor(.white)

            Text("Enable camera access in Settings to take photos and record video.")
                .font(.body)
                .foregroundColor(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Button(action: openSettings) {
                Text("Open Settings")
                    .font(.headline)
                    .foregroundColor(style.onAccent)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 14)
                    .background(style.accent)
                    .cornerRadius(24)
            }
            .padding(.top, 10)
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// Each recorded clip as a segment against the take's limit (TikTok style),
/// the clip being recorded in red.
@available(iOS 17, *)
private struct TakeProgressBar: View {
    @Environment(\.socialScreenStyle) private var style
    let clips: [Double]
    let recording: Double?
    let maxSeconds: Double

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 2) {
                ForEach(Array(clips.enumerated()), id: \.offset) { _, seconds in
                    Capsule().fill(style.accent).frame(width: max(2, width * seconds / maxSeconds - 2))
                }
                if let recording, recording > 0 {
                    Capsule().fill(Color.red).frame(width: max(2, width * recording / maxSeconds))
                }
                Spacer(minLength: 0)
            }
            .frame(height: 6)
            .background(Color.white.opacity(0.25), in: Capsule())
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("Recorded \(Int(clips.reduce(0, +) + (recording ?? 0))) of \(Int(maxSeconds)) seconds")
    }
}

/// A take on its way through the editor.
private struct EditingTake: Identifiable {
    let id = UUID()
    let edit: VideoEdit
}

@available(iOS 17, *)
private struct CaptureAvailabilityOverlay: View {
    @Environment(\.socialScreenStyle) private var style
    @ObservedObject var camera: CaptureController

    var body: some View {
        ZStack {
            if let interruption = camera.interruption {
                message(title: "Camera paused", detail: interruption.message)
            } else if let error = camera.error {
                VStack(spacing: 14) {
                    message(title: "Camera unavailable", detail: error.localizedDescription)
                    Button("Try again") { camera.startSession() }
                        .buttonStyle(.borderedProminent)
                        .tint(style.accent)
                        .foregroundStyle(style.onAccent)
                        .accessibilityIdentifier("cameraRetry")
                }
            } else if !camera.isSessionRunning {
                ProgressView("Starting camera…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if camera.isPreviewScreenCaptured {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Screen sharing is on", systemImage: "rectangle.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                    Text("If the camera turns black, stop screen mirroring and use the camera on this phone.")
                        .font(.footnote)
                }
                .foregroundStyle(.white)
                .padding(14)
                .frame(maxWidth: 300)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.top, 70)
                .padding(.horizontal, 24)
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("cameraScreenSharingNotice")
            }
        }
    }

    private func message(title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.fill")
                .font(.title2)
            Text(title).font(.headline)
            Text(detail).font(.subheadline)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 310)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cameraProblem")
    }
}

@available(iOS 17, *)
private struct CaptureLocationChip: View {
    let choices: LocationChoices?
    let locating: Bool
    let settings: LocationSettings
    @Binding var selection: LocationSelection

    var body: some View {
        if let choices {
            LocationChoiceMenu(choices: choices, settings: settings, selection: $selection) { text, kind in
                HStack(spacing: 5) {
                    Image(systemName: kind == .none ? "location.slash.fill" : "location.fill")
                    Text(text ?? "No location")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .screenMaterial(in: .capsule)
                .accessibilityLabel(text.map { "Location: \($0)" } ?? "No location")
                .accessibilityHint("Choose what the post shows")
            }
        } else if locating {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).tint(.white)
                Text("Finding the place")
            }
            .font(.caption.weight(.semibold))
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .screenMaterial(in: .capsule)
        }
    }
}

private struct CaptureMovie: Transferable {
    let url: URL

    static func copyForEditing(_ original: VideoEdit) throws -> VideoEdit {
        var draft = original
        draft.clips = []
        do {
            for file in original.clips { draft.clips.append(try copyForEditing(file)) }
        } catch {
            for file in draft.clips { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        return draft
    }

    static func copyForEditing(_ file: URL) throws -> URL {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(file.pathExtension.isEmpty ? "mov" : file.pathExtension)
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            CaptureMovie(url: try copyForEditing(received.file))
        }
    }
}
#endif
