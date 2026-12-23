@testable import AgentMonCore
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import TestSupport
import UniformTypeIdentifiers

private let uploaded = StubURLProtocol.Reply.json(#"{"path":"/home/dev/.agentmon/uploads/x.png","size":4}"#, status: 201)

private func file(_ name: String = "a.png", _ data: Data = Data("png!".utf8)) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: name)
    try data.write(to: file)
    return file
}

/// 40 by 20 as stored, red on the left. Shown the right way up it stands, red on top.
private func lyingPhoto(_ type: UTType) throws -> Data {
    let context = CGContext(
        data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

@MainActor @Suite struct AttachmentsTests {
    @Test func pathsFollowTheText() {
        #expect(messageText("look", paths: ["/a", "/b"]) == "look /a /b")
        #expect(messageText("", paths: ["/a", "/b"]) == "/a /b")
        #expect(messageText("look", paths: []) == "look")
    }

    @Test func theBodyIsTheFile() async throws {
        let hub = try hub(.json(me), uploaded)
        let answer = try await hub.client.upload(file: file("a b+日.png"), serverID: "s1") { _ in }
        #expect(answer.path == "/home/dev/.agentmon/uploads/x.png")
        let sent = hub.script.received[1]
        #expect(sent.method == "POST")
        #expect(sent.url.hasSuffix("/api/v1/servers/s1/uploads?name=a%20b%2B%E6%97%A5.png"))
        #expect(sent.headers["X-CSRF-Token"] == "csrf-1")
        #expect(sent.headers["Cookie"] == "agentmon_session=T0")
        #expect(sent.body == "png!")
    }

    @Test(arguments: [
        (404, "not found", "Update AgentMon to send files"),
        (404, "unknown server", "unknown server"),
        (501, "Update the agent on this server to send files", "Update the agent on this server to send files"),
        (413, "file is larger than 50 MB", "file is larger than 50 MB"),
        (504, "the upload timed out", "the upload timed out"),
    ])
    func theReasonIsPassedOn(status: Int, said: String, shown: String) async throws {
        let hub = try hub(.json(me), .json(#"{"error":"\#(said)"}"#, status: status))
        await #expect(throws: HubError.rejected(status: status, message: shown)) {
            try await hub.client.upload(file: file(), serverID: "s1") { _ in }
        }
    }

    @Test func tooLargeAFileIsNotSent() async throws {
        let hub = try hub()
        let large = try file()
        try FileHandle(forWritingTo: large).truncate(atOffset: 50 << 20 + 1)
        await #expect(throws: HubError.rejected(status: 413, message: "file is larger than 50 MB")) {
            try await hub.client.upload(file: large, serverID: "s1") { _ in }
        }
        #expect(hub.script.received.isEmpty)
    }

    @Test func heicBecomesAnUprightJPEG() async throws {
        let sent = Sent()
        let attachment = Attachment(IncomingFile(data: try lyingPhoto(.heic), name: "IMG_1.HEIC"), upload: sent.upload)
        try await eventually { attachment.state == .uploaded(path: "/IMG_1.jpg") }
        let source = try #require(CGImageSourceCreateWithData(sent.files[0] as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect((image.width, image.height) == (20, 40))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(properties?[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
        let top = try #require(image.cropping(to: CGRect(x: 10, y: 5, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(top, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(pixel[0] > 200 && pixel[2] < 60)
        #expect(attachment.thumbnail != nil)
    }

    @Test func otherFilesAreSentUnchanged() async throws {
        let sent = Sent()
        let photo = try lyingPhoto(.jpeg)
        let picture = Attachment(IncomingFile(data: photo, name: "a.jpg"), upload: sent.upload)
        try await eventually { picture.state == .uploaded(path: "/a.jpg") }
        let text = Attachment(IncomingFile(url: try file("notes.txt", Data("hi".utf8))), upload: sent.upload)
        try await eventually { text.state == .uploaded(path: "/notes.txt") }
        #expect(sent.files == [photo, Data("hi".utf8)])
        #expect(text.thumbnail == nil)
    }

    @Test func aFailedOneStaysAndCanBeRetried() async throws {
        let sent = Sent()
        sent.failure = HubError.unreachable
        let attachment = Attachment(IncomingFile(data: Data("x".utf8), name: "a"), upload: sent.upload)
        try await eventually { attachment.state == .failed("The hub can’t be reached.") }
        sent.failure = nil
        attachment.retry()
        try await eventually { attachment.state == .uploaded(path: "/a") }
        #expect(sent.files.count == 2)
    }

    @Test func aPathThatCannotBeDeliveredIsNotSentTwice() async throws {
        let sent = Sent()
        var isLive = false
        var delivered: [String] = []
        let attachment = Attachment(IncomingFile(data: Data("x".utf8), name: "a"), upload: sent.upload) {
            guard isLive else { throw AttachmentError.notConnected }
            delivered.append($1)
        }
        try await eventually { attachment.state == .failed("Not connected") }
        isLive = true
        attachment.retry()
        try await eventually { attachment.state == .uploaded(path: "/a") }
        #expect(delivered == ["/a"])
        #expect(sent.files.count == 1)
    }

    @Test func aFileRemovedWhileItWaitsIsNotRead() async throws {
        let sent = Sent()
        let reads = Mutex(0)
        let slow = Attachment(IncomingFile(name: "slow") { try await Task.sleep(for: .milliseconds(100)); return Data() }, upload: sent.upload)
        let next = Attachment(IncomingFile(name: "next") { reads.withLock { $0 += 1 }; return Data() }, after: slow, upload: sent.upload)
        next.cancel()
        try await eventually { slow.state == .uploaded(path: "/slow") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.withLock { $0 } == 0)
    }

    @Test func droppedAndPastedItems() async throws {
        let original = try file("notes.txt", Data("hi".utf8))
        let sent = Sent()
        let finder = try #require(IncomingFile(provider: NSItemProvider(object: original as NSURL)))
        let fromFinder = Attachment(finder, upload: sent.upload)
        try await eventually { sent.files == [Data("hi".utf8)] }
        #expect(sent.names == ["notes.txt"])
        #expect(fromFinder.name == "notes.txt")

        let image = NSItemProvider()
        let png = try lyingPhoto(.png)
        image.registerDataRepresentation(for: .png, visibility: .all) { $0(png, nil); return nil }
        #expect(IncomingFile(provider: image)?.name == "image.png")
        let files = try #require(NSItemProvider(contentsOf: original))
        #expect(IncomingFile(provider: files) != nil)
        let link = NSItemProvider()
        link.registerDataRepresentation(for: .url, visibility: .all) { $0(Data("https://example.com".utf8), nil); return nil }
        #expect(IncomingFile(provider: link) == nil)
        #expect(IncomingFile(provider: NSItemProvider(object: URL(string: "https://example.com")! as NSURL)) == nil)
        #expect(IncomingFile(provider: NSItemProvider(object: "dragged tile" as NSString)) == nil)
    }

    @MainActor final class Sent {
        var files: [Data] = []
        var names: [String] = []
        var failure: (any Error)?

        func upload(_ file: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> String {
            progress(0.5)
            let name = file.lastPathComponent
            files.append(try Data(contentsOf: file))
            names.append(name)
            if let failure { throw failure }
            return "/\(name)"
        }
    }
}
