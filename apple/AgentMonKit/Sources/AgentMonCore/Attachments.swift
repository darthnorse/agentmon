import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

public func messageText(_ text: String, paths: [String]) -> String {
    ([text] + paths).filter { !$0.isEmpty }.joined(separator: " ")
}

public enum AttachmentError: LocalizedError {
    case notAFile, unreadable, notConnected

    public var errorDescription: String? {
        switch self {
        case .notAFile: "Only files can be sent"
        case .unreadable: "The file can’t be read"
        case .notConnected: "Not connected"
        }
    }
}

/// A picked, pasted or dropped file.
public struct IncomingFile: Sendable {
    /// What to call it until it has been read.
    public let name: String
    /// Makes a copy that belongs to the caller, alone in its folder.
    let load: @Sendable () async throws -> URL

    public init(url: URL) {
        name = url.lastPathComponent
        load = { try Self.copy(url) }
    }

    public init(data: Data, name: String) {
        self.init(name: name) { data }
    }

    public init(name: String, data: @escaping @Sendable () async throws -> Data) {
        self.name = name
        load = {
            let data = try await data()
            let file = try Self.newFile(name)
            try data.write(to: file)
            return file
        }
    }

    /// Nil for text, which is not a file unless it has a name.
    public init?(provider: NSItemProvider) {
        let (loaded, loading) = AsyncThrowingStream.makeStream(of: URL.self)
        @Sendable func take(_ url: URL?, _ error: (any Error)?) {
            // The system's file is gone once this returns.
            loading.yield(with: Result { try Self.copy(url ?? { throw AttachmentError.unreadable }()) })
            loading.finish()
        }

        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        if types.contains(.fileURL) {
            name = provider.suggestedName ?? "file"
            _ = provider.loadObject(ofClass: URL.self, completionHandler: take)
        } else if let type = types.first(where: { $0.conforms(to: .image) }) ?? types.first,
            provider.suggestedName != nil
                || !provider.canLoadObject(ofClass: NSString.self) {
            let suggested = URL(filePath: provider.suggestedName ?? (type.conforms(to: .image) ? "image" : "file"))
            name = suggested.pathExtension.isEmpty
                ? suggested.appendingPathExtension(for: type).lastPathComponent : suggested.lastPathComponent
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: take)
        } else {
            return nil
        }
        load = {
            for try await file in loaded { return file }
            throw AttachmentError.unreadable
        }
    }

    private static func copy(_ url: URL) throws -> URL {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw AttachmentError.notAFile
        }
        let file = try newFile(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: file)
        return file
    }

    private static func newFile(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name.replacing("/", with: "-"))
    }
}

/// A file on its way to a server, from the moment it is picked.
@MainActor @Observable public final class Attachment: Identifiable {
    public enum State: Equatable, Sendable {
        case preparing
        case uploading(Double)
        case uploaded(path: String)
        case failed(String)
    }

    public typealias Upload = (_ file: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> String

    public private(set) var name: String
    public private(set) var state = State.preparing
    public private(set) var thumbnail: CGImage?

    public var path: String? {
        if case .uploaded(let path) = state { path } else { nil }
    }

    @ObservationIgnored private let source: IncomingFile
    @ObservationIgnored private let upload: Upload
    @ObservationIgnored private let deliver: (Attachment, String) throws -> Void
    @ObservationIgnored private var file: URL?
    /// Where it is on the server, though perhaps not delivered.
    @ObservationIgnored private var remotePath: String?
    @ObservationIgnored private var work: Task<Void, Never>?

    /// - Parameter previous: Is waited for, whether or not it can be sent.
    /// - Parameter deliver: Takes the path once the file is there. The attachment
    ///   has failed if this throws.
    public init(
        _ source: IncomingFile, after previous: Attachment? = nil, upload: @escaping Upload,
        deliver: @escaping (Attachment, String) throws -> Void = { _, _ in }
    ) {
        self.source = source
        self.upload = upload
        self.deliver = deliver
        name = source.name
        start(after: previous?.work)
    }

    public func retry() {
        guard case .failed = state else { return }
        start()
    }

    public func cancel() {
        work?.cancel()
        removeFile()
    }

    private func start(after previous: Task<Void, Never>? = nil) {
        state = .preparing
        work = Task {
            await previous?.value
            do {
                try Task.checkCancellation()
                let path = try await send()
                try Task.checkCancellation()
                try deliver(self, path)
                state = .uploaded(path: path)
            } catch {
                if !Task.isCancelled { state = .failed(error.localizedDescription) }
            }
            if Task.isCancelled { removeFile() }
        }
    }

    private func send() async throws -> String {
        if let remotePath { return remotePath }
        if file == nil {
            let loaded = try await source.load()
            (file, thumbnail) = await Preparation.shared.prepared(loaded)
        }
        guard let file else { throw AttachmentError.unreadable }
        name = file.lastPathComponent
        state = .uploading(0)
        let path = try await upload(file) { [weak self] progress in
            Task { @MainActor in
                if case .uploading = self?.state { self?.state = .uploading(progress) }
            }
        }
        remotePath = path
        removeFile()
        return path
    }

    private func removeFile() {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        file = nil
    }
}

/// One at a time, because a large photo takes hundreds of megabytes to convert.
private actor Preparation {
    static let shared = Preparation()

    /// Agents may not read HEIC, so a photo in it becomes a JPEG. Everything else is
    /// sent as it is.
    func prepared(_ file: URL) -> (URL, CGImage?) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return (file, nil) }
        let thumbnail = upright(source, longestSide: 180)
        let jpeg = file.deletingPathExtension().appendingPathExtension("jpg")
        guard type.conforms(to: .heif) || type.conforms(to: .heic), let image = upright(source, longestSide: nil),
            let destination = CGImageDestinationCreateWithURL(jpeg as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return (file, thumbnail) }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return (CGImageDestinationFinalize(destination) ? jpeg : file, thumbnail)
    }
}

/// ImageIO turns an image the way it was taken only when making a thumbnail, which
/// can be as large as the original.
private func upright(_ source: CGImageSource, longestSide: Int?) -> CGImage? {
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let sides = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].compactMap { properties?[$0] as? Int }
    return CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide ?? sides.max() ?? 0,
        ] as CFDictionary)
}
