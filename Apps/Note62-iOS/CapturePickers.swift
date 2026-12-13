import SwiftUI
import UIKit
import VisionKit

/// The camera of the system (`UIImagePickerController`) for one photo. `onImage` gets the photo (it is encoded off the main thread by the caller);
/// `onClose` is called when the picker is dismissed with or without a photo.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    let onFailure: (String) -> Void
    let onClose: () -> Void

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            } else {
                parent.onFailure(String(localized: "The photo could not be read."))
            }
            parent.onClose()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.onClose() }
    }
}

/// The document scanner of the system (`VNDocumentCameraViewController`). `onPages` gets the scanned pages in
/// order (encoded off the main thread by the caller); `onClose` is called when the scanner is dismissed, with or without pages.
struct DocumentScanner: UIViewControllerRepresentable {
    let onPages: ([UIImage]) -> Void
    let onFailure: (String) -> Void
    let onClose: () -> Void

    static var isAvailable: Bool { VNDocumentCameraViewController.isSupported }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner

        init(_ parent: DocumentScanner) { self.parent = parent }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan
        ) {
            if scan.pageCount > 0 { parent.onPages((0..<scan.pageCount).map { scan.imageOfPage(at: $0) }) }
            parent.onClose()
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.onClose() }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController, didFailWithError error: Error
        ) {
            parent.onFailure(error.localizedDescription)
            parent.onClose()
        }
    }
}
