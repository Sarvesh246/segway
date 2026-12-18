import SwiftUI
import UIKit

/// One-tap camera for the parked scooter. Returns JPEG data.
struct CameraCapture: UIViewControllerRepresentable {
    let onCapture: @MainActor (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraCapture

        init(_ parent: CameraCapture) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.8) {
                parent.onCapture(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

struct RackPhotoViewer: View {
    let photo: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            DesignSystem.Palette.canvas.ignoresSafeArea()
            Image(uiImage: photo)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(min(4, max(1, scale * pinch)))
                .gesture(MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { scale = min(4, max(1, scale * $0.magnification)) })
                .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2 }
                .accessibilityLabel("Saved rack photo")
            Button { dismiss() } label: {
                Image(systemName: "xmark").gloveTapTarget()
                    .background(DesignSystem.Palette.surface1, in: Circle())
            }
            .accessibilityLabel("Close photo")
            .padding(DesignSystem.Spacing.md)
        }
        .foregroundStyle(DesignSystem.Palette.textPrimary)
    }
}
