import SwiftUI
import AVFoundation

/// Keep the camera and its permission request out of the editor until Take Photo is chosen.
private struct CameraCapture: UIViewControllerRepresentable {
    let finish: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let finish: (UIImage?) -> Void
        init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    }
}

private struct PhotoCapturePresenter: ViewModifier {
    @Binding var requested: Bool
    let insert: (UIImage) -> Void
    @State private var showingCamera = false
    @State private var captured: UIImage?
    @State private var problem: String?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .onChange(of: requested) { takePhoto in
                guard takePhoto else { return }
                requested = false
                guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                    problem = "This device has no available camera. You can still insert a photo from your library."
                    return
                }
                Task { @MainActor in
                    let access = await AVCaptureDevice.requestAccess(for: .video)
                    if access { showingCamera = true }
                    else { problem = "Allow Inkwell to use the camera in Settings to take a photo." }
                }
            }
            .fullScreenCover(isPresented: $showingCamera, onDismiss: {
                if let image = captured { captured = nil; insert(image) }
            }) {
                CameraCapture { image in
                    captured = image
                    showingCamera = false
                }
                .ignoresSafeArea()
            }
            .alert("Camera unavailable", isPresented: Binding(
                get: { problem != nil }, set: { if !$0 { problem = nil } }
            )) {
                if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
    }
}

extension View {
    func capturePhoto(requested: Binding<Bool>, insert: @escaping (UIImage) -> Void) -> some View {
        modifier(PhotoCapturePresenter(requested: requested, insert: insert))
    }
}
