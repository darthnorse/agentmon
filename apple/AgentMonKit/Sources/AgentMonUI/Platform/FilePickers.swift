import AgentMonCore
import SwiftUI

enum FileSource { case photos, camera, files }

/// The + button.
struct AttachButton: View {
    let onPick: ([IncomingFile]) -> Void
    @State private var source: FileSource?

    var body: some View {
        FileMenu { source = $0 } label: { PlusSign() }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a file")
            .picksFiles(from: $source, onPick)
    }
}

extension View {
    /// Not part of `FileMenu`: what a menu holds is gone once something is chosen.
    func picksFiles(from source: Binding<FileSource?>, _ onPick: @escaping ([IncomingFile]) -> Void) -> some View {
        fileImporter(isPresented: source.isAt(.files), allowedContentTypes: [.item], allowsMultipleSelection: true) {
            if let urls = try? $0.get() { onPick(urls.map(IncomingFile.init(url:))) }
        }
        .modifier(PicksPictures(source: source, onPick: onPick))
    }
}

extension Binding<FileSource?> {
    @MainActor fileprivate func isAt(_ place: FileSource) -> Binding<Bool> {
        Binding<Bool> { wrappedValue == place } set: { if !$0, wrappedValue == place { wrappedValue = nil } }
    }
}

#if os(macOS)
    /// Where a file can come from: here only the file picker.
    struct FileMenu<Label: View>: View {
        let onChoose: (FileSource) -> Void
        @ViewBuilder let label: Label

        var body: some View { Button { onChoose(.files) } label: { label } }
    }

    private struct PicksPictures: ViewModifier {
        @Binding var source: FileSource?
        let onPick: ([IncomingFile]) -> Void

        func body(content: Content) -> some View { content }
    }
#else
    import PhotosUI
    import UniformTypeIdentifiers

    /// Where a file can come from: photos, the camera and files.
    struct FileMenu<Label: View>: View {
        let onChoose: (FileSource) -> Void
        @ViewBuilder let label: Label

        var body: some View {
            Menu {
                Button("Photos", systemImage: "photo.on.rectangle") { onChoose(.photos) }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Camera", systemImage: "camera") { onChoose(.camera) }
                }
                Button("Files", systemImage: "folder") { onChoose(.files) }
            } label: {
                label
            }
        }
    }

    private struct PicksPictures: ViewModifier {
        @Binding var source: FileSource?
        let onPick: ([IncomingFile]) -> Void
        @State private var photos: [PhotosPickerItem] = []

        func body(content: Content) -> some View {
            content
                .photosPicker(isPresented: $source.isAt(.photos), selection: $photos, matching: .images)
                .onChange(of: photos) {
                    guard !photos.isEmpty else { return }
                    onPick(photos.map(IncomingFile.init(photo:)))
                    photos = []
                }
                .fullScreenCover(isPresented: $source.isAt(.camera)) {
                    Camera { picture in
                        source = nil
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
