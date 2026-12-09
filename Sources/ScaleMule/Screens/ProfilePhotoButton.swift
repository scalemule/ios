#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ScaleMuleProfiles
import ScaleMulePhotos
import ScaleMuleCore
import ScaleMuleMediaPosts

@available(iOS 17, *)
public struct ProfilePhotoButton<Camera: View>: View {
    @Environment(\.socialScreenStyle) private var style
    let size: CGFloat
    let showsActions: Bool
    let identifier: String
    let menu: Bool
    let cameraKeepsPresentation: Bool
    let photos: PhotosService
    let currentUser: () -> AuthUser?
    let displayName: (AuthUser) -> String
    private var usesSystemCamera = false
    let camera: (@escaping (UIImage?) -> Void) -> Camera
    let save: (UIImage) async -> String?
    let remove: () async -> String?

    public init(size: CGFloat = 88, showsActions: Bool = true, identifier: String = "profilePhotoButton",
                menu: Bool = true, cameraKeepsPresentation: Bool = false, photos: PhotosService, currentUser: @escaping () -> AuthUser?,
                displayName: @escaping (AuthUser) -> String = { $0.fullName ?? $0.username ?? "You" },
                @ViewBuilder camera: @escaping (@escaping (UIImage?) -> Void) -> Camera,
                save: @escaping (UIImage) async -> String?, remove: @escaping () async -> String?) {
        self.size = size
        self.showsActions = showsActions
        self.identifier = identifier
        self.photos = photos
        self.currentUser = currentUser
        self.displayName = displayName
        self.menu = menu
        self.cameraKeepsPresentation = cameraKeepsPresentation
        self.camera = camera
        self.save = save
        self.remove = remove
    }
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var showChoices = false
    @State private var nextAction: Action?
    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var captured: UIImage?
    @State private var librarySelection: NSItemProvider?
    @State private var draft: Draft?
    @State private var confirmRemoval = false
    @State private var loading = false
    @State private var saving = false
    @State private var removing = false
    @State private var error: String?
    @State private var loadTask: Task<Void, Never>?

    private enum Action { case library, camera, edit, remove }
    private struct Draft: Identifiable {
        let id = UUID()
        let image: UIImage
        let owner: String
    }
    private var busy: Bool { loading || saving || removing }

    public var body: some View {
        VStack(spacing: 12) {
            if let user = currentUser() {
                if menu {
                    Menu {
                        Button("Take photo", systemImage: "camera") { openCamera() }
                        Button("Choose from library", systemImage: "photo.on.rectangle") { showLibrary = true }
                        if user.avatarURL != nil {
                            Button("Edit current photo", systemImage: "slider.horizontal.3") { nextAction = .edit; performNextAction() }
                            Button("Remove photo", systemImage: "trash", role: .destructive) { confirmRemoval = true }
                        }
                    } label: {
                        VStack(spacing: 4) {
                            avatar(user)
                            if showsActions {
                                Text(user.avatarURL == nil ? "Add photo" : "Change photo")
                                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                            }
                        }.contentShape(Rectangle())
                    }
                    .disabled(busy)
                    .accessibilityLabel(user.avatarURL == nil ? "Add profile photo" : "Edit profile photo")
                    .accessibilityIdentifier(identifier)
                } else {
                Button { showChoices = true } label: {
                    avatar(user)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel(user.avatarURL == nil ? "Add profile photo" : "Edit profile photo")
                .accessibilityHint("Choose, take or edit your photo")
                .accessibilityIdentifier(identifier)
                }
                if busy {
                    Text(removing ? "Removing your photo…" : saving ? "Saving your photo…" : "Opening your photo…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if showsActions && (!menu || user.avatarURL != nil) {
                    HStack(spacing: 20) {
                        if !menu {
                            Button(user.avatarURL == nil ? "Add photo" : "Change photo") { showChoices = true }
                                .accessibilityIdentifier("settingsChangePhoto")
                        }
                        if user.avatarURL != nil {
                            Button("Remove photo") { confirmRemoval = true }
                                .accessibilityIdentifier("settingsRemovePhoto")
                        }
                    }
                    .font(.subheadline.weight(.semibold)).tint(style.accent).disabled(busy)
                }
            }
        }
        .sheet(isPresented: $showChoices, onDismiss: performNextAction) {
            choices
                .presentationDetents(dynamicType.isAccessibilitySize ? [.large] : [.height(currentUser()?.avatarURL == nil ? 280 : 410)])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(30)
                .presentationBackground(Color(white: 0.08))
        }
        .sheet(isPresented: $showLibrary, onDismiss: {
            guard let provider = librarySelection else { return }
            librarySelection = nil
            load {
                let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
                let data: Data? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                guard let data else { return nil }
                return await ProfilePhotoWorkshop.shared.open(data)
            }
        }) {
            ProfilePhotoLibraryPicker { librarySelection = $0 }
        }
        .fullScreenCover(isPresented: $showCamera, onDismiss: {
            guard !cameraKeepsPresentation else { return }
            guard let image = captured else { return }
            captured = nil
            // Camera photos can be edited as captured. PhotoRenderer prepares
            // the screen preview after presentation, so a full-size rescale
            // must not hold the editor closed after the shutter.
            guard let owner = currentUser()?.id else { return }
            #if DEBUG
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sm.profilePhotoTiming.dismissed")
            UserDefaults.standard.synchronize()
            print("PROFILE_PHOTO camera dismissed \(Date().timeIntervalSince1970) size=\(image.size)")
            #endif
            // Give SwiftUI one turn to finish tearing down the camera cover
            // before presenting another cover from the same parent.
            DispatchQueue.main.async {
                guard currentUser()?.id == owner else { return }
                draft = Draft(image: image, owner: owner)
            }
        }) {
            if cameraKeepsPresentation {
                InlineProfileCameraFlow(camera: camera, currentUser: currentUser, save: save)
            } else {
                camera { image in
                    captured = image
                    #if DEBUG
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sm.profilePhotoTiming.callback")
                    UserDefaults.standard.synchronize()
                    print("PROFILE_PHOTO camera callback \(Date().timeIntervalSince1970) size=\(String(describing: image?.size))")
                    #endif
                }
            }
        }
        .fullScreenCover(item: $draft) { photo in
            MediaPhotoEditor(image: photo.image, isUploading: $saving, profileTitle: "Profile photo", onRetake: { draft = nil }) { _, _, image in
                guard currentUser()?.id == photo.owner else { return "Your account changed. Open the photo again to continue." }
                saving = true
                defer { saving = false }
                if let problem = await save(image) { return problem }
                draft = nil
                return nil
            }
            .preferredColorScheme(.dark)
            .onAppear {
                #if DEBUG
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sm.profilePhotoTiming.editor")
                UserDefaults.standard.synchronize()
                print("PROFILE_PHOTO editor appeared \(Date().timeIntervalSince1970)")
                #endif
            }
        }
        .confirmationDialog("Remove your profile photo?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove Photo", role: .destructive) {
                removing = true
                Task {
                    let problem = await remove()
                    removing = false
                    if let problem { error = problem }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn’t update photo", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .onDisappear { loadTask?.cancel() }
    }

    private func avatar(_ user: AuthUser) -> some View {
        ProfileAvatarView(url: user.avatarURL, name: displayName(user), size: size,
                          background: style.accent, foreground: style.onAccent)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(style.onAccent)
                    .frame(width: 28, height: 28)
                    .background(style.accent, in: Circle())
                    .overlay(Circle().stroke(.black, lineWidth: 3))
            }
            .overlay { if busy { Circle().fill(.black.opacity(0.5)); ProgressView().tint(.white) } }
    }

    private var choices: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    ProfileAvatarView(url: currentUser()?.avatarURL, name: currentUser().map(displayName) ?? "",
                                      size: 56, background: style.accent, foreground: style.onAccent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Profile photo").font(.title3.weight(.bold))
                        Text(currentUser().map(displayName) ?? "").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { showChoices = false } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                            .frame(width: 44, height: 44).background(.white.opacity(0.08), in: Circle())
                    }
                    .accessibilityLabel("Close photo choices")
                }
                Text("Your profile photo is visible to everyone.")
                    .font(.footnote).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    action("Choose from library", icon: "photo.on.rectangle", value: .library)
                    action("Take photo", icon: "camera", value: .camera)
                    if currentUser()?.avatarURL != nil {
                        action("Edit current photo", icon: "slider.horizontal.3", value: .edit)
                        Divider().overlay(.white.opacity(0.08)).padding(.vertical, 8)
                        action("Remove photo", icon: "trash", value: .remove)
                    }
                }
            }
            .padding(24).padding(.top, 8)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private func action(_ title: String, icon: String, value: Action) -> some View {
        Button {
            nextAction = value
            showChoices = false
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium))
                    .frame(width: 28).foregroundStyle(value == .remove ? .red : style.accent)
                Text(title).font(.body.weight(.medium)).foregroundStyle(value == .remove ? .red : .white)
                Spacer()
            }
            .frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openCamera() {
        if usesSystemCamera && !ProfilePhotoSource.cameraIsAvailable {
            error = "The camera is unavailable. Choose a photo from your library."
        } else {
            showCamera = true
        }
    }

    private func performNextAction() {
        guard let action = nextAction else { return }
        nextAction = nil
        switch action {
        case .library: showLibrary = true
        case .camera: openCamera()
        case .remove: confirmRemoval = true
        case .edit:
            guard let url = currentUser()?.avatarURL else { return }
            load {
                let data: Data
                if let id = ProfilePhotoService.photoId(fromAvatarURL: url) {
                    guard case .success(let bytes) = await photos.image(id: id, width: 1024, height: 1024, fit: .contain, format: .jpeg, quality: 95) else { return nil }
                    data = bytes
                } else {
                    guard let image = await ProfileAvatarView.cache.avatars.image(url, longestSide: 1024) else { return nil }
                    return image
                }
                return await ProfilePhotoWorkshop.shared.open(data)
            }
        }
    }

    private func load(_ operation: @escaping () async -> UIImage?) {
        guard let owner = currentUser()?.id else { return }
        loadTask?.cancel()
        loading = true
        loadTask = Task {
            let image = await operation()
            loading = false
            guard !Task.isCancelled, currentUser()?.id == owner else { return }
            guard let image else { error = "That photo couldn’t be opened. Try again or choose another photo."; return }
            draft = Draft(image: image, owner: owner)
        }
    }
}

/// Keeps capture and editing inside one full-screen presentation. Dismissing
/// one cover and opening another can stall for seconds on a physical device.
/// The camera supplied here must leave dismissal to this flow after capture.
@available(iOS 17, *)
private struct InlineProfileCameraFlow<Camera: View>: View {
    let camera: (@escaping (UIImage?) -> Void) -> Camera
    let currentUser: () -> AuthUser?
    let save: (UIImage) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var captured: Draft?
    @State private var saving = false

    private struct Draft {
        let image: UIImage
        let owner: String
    }

    var body: some View {
        Group {
            if let captured {
                MediaPhotoEditor(image: captured.image, isUploading: $saving,
                                 profileTitle: "Profile photo", onRetake: { dismiss() }) { _, _, image in
                    guard currentUser()?.id == captured.owner else {
                        return "Your account changed. Open the photo again to continue."
                    }
                    saving = true
                    defer { saving = false }
                    if let problem = await save(image) { return problem }
                    dismiss()
                    return nil
                }
                .preferredColorScheme(.dark)
                .onAppear {
                    #if DEBUG
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sm.profilePhotoTiming.editor")
                    UserDefaults.standard.synchronize()
                    #endif
                }
            } else {
                camera { image in
                    guard let image, let owner = currentUser()?.id else { dismiss(); return }
                    #if DEBUG
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sm.profilePhotoTiming.callback")
                    UserDefaults.standard.synchronize()
                    #endif
                    captured = Draft(image: image, owner: owner)
                    #if DEBUG
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sm.profilePhotoTiming.inlineEditorSet")
                    UserDefaults.standard.synchronize()
                    #endif
                }
            }
        }
    }
}


@available(iOS 17, *)
public extension ProfilePhotoButton where Camera == ProfilePhotoCameraPicker {
    init(photos: PhotosService, profilePhotos: ProfilePhotoService, currentUser: @escaping () -> AuthUser?) {
        self.init(photos: photos, currentUser: currentUser, camera: { ProfilePhotoCameraPicker(onCapture: $0) },
                  save: { image in
                      if case .failure(let error) = await profilePhotos.setProfilePhoto(image) { return error.userFacingMessage }
                      return nil
                  }, remove: {
                      if case .failure(let error) = await profilePhotos.removeProfilePhoto() { return error.userFacingMessage }
                      return nil
                  })
        usesSystemCamera = true
    }
}
#endif
