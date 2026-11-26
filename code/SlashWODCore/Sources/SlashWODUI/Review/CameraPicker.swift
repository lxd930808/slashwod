#if os(iOS)
import SwiftUI
import UIKit

public struct CameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let receive: (Data?) -> Void
    public init(receive: @escaping (Data?) -> Void) { self.receive = receive }
    public func makeCoordinator() -> Coordinator { Coordinator(self) }
    public func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    public func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    public final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
        public func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            // 只保存在 App 草稿中；没有写入或删除相册的操作。
            parent.receive((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9))
            parent.dismiss()
        }
    }
}
#endif
