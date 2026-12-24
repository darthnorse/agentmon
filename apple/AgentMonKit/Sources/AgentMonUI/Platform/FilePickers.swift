import AgentMonCore
import SwiftUI

#if os(macOS)
    /// The + button.
    struct AttachButton: View {
        let onPick: ([IncomingFile]) -> Void
        @State private var isPickingFiles = false

        var body: some View {
            Button { isPickingFiles = true } label: { PlusSign() }
                .buttonStyle(.plain)
                .accessibilityLabel("Add a file")
                .picksFiles(isPresented: $isPickingFiles, onPick)
        }
    }
#else
    import PhotosUI
    import UniformTypeIdentifiers

    /// The + button: photos, the camera and files.
    struct AttachButton: View {
        let onPick: ([IncomingFile]) -> Void
        @State private var isPickingPhotos = false
        @State private var isPickingFiles = false
        @State private var isTakingPicture = false
        @State private var photos: [PhotosPickerItem] = []

        var body: some View {
            Menu {
                Button("Photos", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Camera", systemImage: "camera") { isTakingPicture = true }
                }
                Button("Files", systemImage: "folder") { isPickingFiles = true }
            } label: {
                PlusSign()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a file")
            .photosPicker(isPresented: $isPickingPhotos, selection: $photos, matching: .images)
            .onChange(of: photos) {
                guard !photos.isEmpty else { return }
                onPick(photos.map(IncomingFile.init(photo:)))
                photos = []
            }
            .picksFiles(isPresented: $isPickingFiles, onPick)
            .fullScreenCover(isPresented: $isTakingPicture) {
                Camera { picture in
                    isTakingPicture = false
                    if let picture { onPick([IncomingFile(data: picture, name: "photo.jpg")]) }
                }
                .ignoresSafeArea()
            }
        }
    }

    extension IncomingFile {
        fileprivate init(photo: PhotosPickerItem) {
            let type = photo.supportedContentTypes.first ?? .jpeg
            let name = URL(filePath: "photo").appendingPathExtension(for: type).lastPathComponent
            self.init(name: name) {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw AttachmentError.unreadable }
                return data
            }
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let onDone: (Data?) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(onDone) }

        func makeUIViewController(context: Context) -> UIImagePickerController {
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = context.coordinator
            return picker
        }

        func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

        final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
            private let onDone: (Data?) -> Void

            init(_ onDone: @escaping (Data?) -> Void) { self.onDone = onDone }

            func imagePickerController(
                _ picker: UIImagePickerController,
                didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
            ) {
                onDone((info[.originalImage] as? UIImage).map(uprightJPEG))
            }

            func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }

            /// An agent may ignore the note that says which way up a picture goes.
            private func uprightJPEG(_ image: UIImage) -> Data {
                let format = UIGraphicsImageRendererFormat()
                format.scale = image.scale
                return UIGraphicsImageRenderer(size: image.size, format: format)
                    .jpegData(withCompressionQuality: 0.9) { _ in image.draw(at: .zero) }
            }
        }
    }
#endif

private struct PlusSign: View {
    var body: some View {
        Image(systemName: "plus")
            .textSize(20)
            .foregroundStyle(Palette.text)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

extension View {
    fileprivate func picksFiles(isPresented: Binding<Bool>, _ onPick: @escaping ([IncomingFile]) -> Void) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            if let urls = try? $0.get() { onPick(urls.map(IncomingFile.init(url:))) }
        }
    }
}
