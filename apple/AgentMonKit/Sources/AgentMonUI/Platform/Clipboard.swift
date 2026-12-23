import AgentMonCore
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@MainActor enum Clipboard {
    #if os(macOS)
        static func read(onFiles: ([IncomingFile]) -> Void, onText: (String) -> Void) {
            let files = files(on: .general)
            if !files.isEmpty {
                onFiles(files)
            } else if let text = NSPasteboard.general.string(forType: .string) {
                onText(text)
            }
        }
    #else
        /// Refused by the system except after ⌘V or Paste in its own menu.
        static func read(onFiles: ([IncomingFile]) -> Void, onText: @escaping @MainActor (String) -> Void) {
            read(UIPasteboard.general.itemProviders, onFiles: onFiles, onText: onText)
        }

        static func read(
            _ items: [NSItemProvider], onFiles: ([IncomingFile]) -> Void, onText: @escaping @MainActor (String) -> Void
        ) {
            let files = items.compactMap(IncomingFile.init(provider:))
            if !files.isEmpty { return onFiles(files) }
            if let item = items.first(where: { $0.canLoadObject(ofClass: String.self) }) {
                _ = item.loadObject(ofClass: String.self) { text, _ in
                    if let text { Task { @MainActor in onText(text) } }
                }
            } else if let item = items.first(where: { $0.canLoadObject(ofClass: URL.self) }) {
                _ = item.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in onText(url.absoluteString) } }
                }
            }
        }
    #endif

    #if os(macOS)
        static func files(on board: NSPasteboard) -> [IncomingFile] {
            // Finder adds the names as text.
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !urls.isEmpty { return urls.map(IncomingFile.init(url:)) }
            guard board.string(forType: .string) == nil else { return [] }
            let png = board.data(forType: .png) ?? board.data(forType: .tiff)
                .flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
            return png.map { [IncomingFile(data: $0, name: "image.png")] } ?? []
        }
    #endif

    static func copy(_ text: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #else
            UIPasteboard.general.string = text
        #endif
    }
}
