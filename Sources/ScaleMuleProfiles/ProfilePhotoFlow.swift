#if canImport(UIKit)
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Where the picture to edit comes from.
public enum ProfilePhotoSource: Equatable {
    /// The person's photo library (the system picker: no permission asked).
    case library
    /// The camera. The app's Info.plist needs NSCameraUsageDescription.
    /// Where there is none, `onProblem` is told and nothing opens.
    case camera
    /// A picture the app already has, such as the current photo to edit again.
    case picture(UIImage)

    /// False where there is no camera (the simulator): do not offer it.
    public static var cameraIsAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }
}

extension View {
    /// Choosing, cropping and filtering a profile photo or a logo, start to
    /// finish. Set `source` to begin (after any sheet of your own has closed);
    /// it is put back to nil at once.
    ///
    /// The picker or camera opens, then `ProfilePhotoEditor` with the picture.
    /// On iOS 17 and later the SDK camera and editor share one presentation.
    /// `onSave` gets the finished square picture and returns nil when it was
    /// saved (the editor closes) or the sentence to show (it stays open).
    /// `onProblem` gets a sentence when a chosen picture could not be opened.
    /// `isOpening` is true while a chosen picture is being read.
    public func profilePhotoEditing(
        _ source: Binding<ProfilePhotoSource?>,
        style: ProfilePhotoEditorStyle = ProfilePhotoEditorStyle(),
        isOpening: Binding<Bool> = .constant(false),
        onProblem: @escaping (String) -> Void = { _ in },
        onSave: @escaping (UIImage) async -> String?
    ) -> some View {
        modifier(ProfilePhotoFlow(source: source, style: style, isOpening: isOpening, onProblem: onProblem, onSave: onSave))
    }
}

private struct ProfilePhotoFlow: ViewModifier {
    @Binding var source: ProfilePhotoSource?
    let style: ProfilePhotoEditorStyle
    @Binding var isOpening: Bool
    let onProblem: (String) -> Void
    let onSave: (UIImage) async -> String?

    private struct Draft: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var picked: NSItemProvider?
    @State private var taken: UIImage?
    @State private var draft: Draft?
    @State private var opening: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onChange(of: source) { wanted in
                guard let wanted else { return }
                source = nil
                switch wanted {
                case .library: showLibrary = true
                case .camera:
                    // Asking for a camera that is not there raises an exception.
                    if ProfilePhotoSource.cameraIsAvailable {
                        showCamera = true
                    } else {
                        onProblem("The camera is not available. Choose a photo from your library.")
                    }
                case .picture(let image): open { await ProfilePhotoWorkshop.shared.open(image) }
                }
            }
            // The picker's own dismissal finishes before the editor rises:
            // presenting from the selection callback can leave the editor
            // with the picker's zero safe-area insets.
            .sheet(isPresented: $showLibrary, onDismiss: {
                guard let provider = picked else { return }
                picked = nil
                open {
                    let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
                        ?? UTType.image.identifier
                    let data: Data? = await withCheckedContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    guard let data else { return nil }
                    return await ProfilePhotoWorkshop.shared.open(data)
                }
            }) {
                ProfilePhotoLibraryPicker { picked = $0 }
                    .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $showCamera, onDismiss: {
                if #available(iOS 17, *) { return }
                guard let image = taken else { return }
                taken = nil
                open { await ProfilePhotoWorkshop.shared.open(image) }
            }) {
                if #available(iOS 17, *) {
                    ProfilePhotoCameraEditingFlow(style: style, onSave: onSave)
                } else {
                    ProfilePhotoCameraPicker { taken = $0 }
                        .ignoresSafeArea()
                }
            }
            .fullScreenCover(item: $draft) { item in
                ProfilePhotoEditor(image: item.image, style: style, onCancel: { draft = nil }) { finished in
                    let refusal = await onSave(finished)
                    if refusal == nil { draft = nil }
                    return refusal
                }
            }
    }

    private func open(_ read: @escaping () async -> UIImage?) {
        opening?.cancel()
        isOpening = true
        opening = Task {
            let image = await read()
            guard !Task.isCancelled else { return }
            isOpening = false
            guard let image else {
                onProblem("That photo couldn\u{2019}t be opened. Try again or choose another photo.")
                return
            }
            draft = Draft(image: image)
        }
    }
}

@available(iOS 17, *)
private struct ProfilePhotoCameraEditingFlow: View {
    let style: ProfilePhotoEditorStyle
    let onSave: (UIImage) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var captured: UIImage?

    var body: some View {
        Group {
            if let captured {
                ProfilePhotoEditor(image: captured, style: style, onCancel: { dismiss() }) { finished in
                    let refusal = await onSave(finished)
                    if refusal == nil { dismiss() }
                    return refusal
                }
            } else {
                ProfilePhotoCamera { captured = $0 }
            }
        }
    }
}

/// The system photo picker, one image.
public struct ProfilePhotoLibraryPicker: UIViewControllerRepresentable {
    public init(onSelect: @escaping (NSItemProvider?) -> Void) { self.onSelect = onSelect }
    let onSelect: (NSItemProvider?) -> Void
    @Environment(\.dismiss) private var dismiss

    public func makeCoordinator() -> Coordinator {
        Coordinator { provider in
            onSelect(provider)
            dismiss()
        }
    }

    public func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let completion: (NSItemProvider?) -> Void
        init(completion: @escaping (NSItemProvider?) -> Void) { self.completion = completion }
        public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            completion(results.first?.itemProvider)
        }
    }
}

/// The system camera, front lens first: most profile photos are of the
/// person holding the phone.
public struct ProfilePhotoCameraPicker: UIViewControllerRepresentable {
    public init(onCapture: @escaping (UIImage?) -> Void) { self.onCapture = onCapture }
    let onCapture: (UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss

    public func makeCoordinator() -> Coordinator {
        Coordinator { image in
            onCapture(image)
            dismiss()
        }
    }

    public func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.cameraCaptureMode = .photo
        if UIImagePickerController.isCameraDeviceAvailable(.front) { camera.cameraDevice = .front }
        camera.allowsEditing = false
        camera.delegate = context.coordinator
        return camera
    }

    public func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    public final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        public func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion(info[.originalImage] as? UIImage)
        }
        public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
    }
}
#endif
