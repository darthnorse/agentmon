import AgentMonCore
import SwiftUI

#if os(macOS)
    struct PasteKey: View {
        let router: InputRouter
        var body: some View { EmptyView() }
    }
#else
    import UIKit
    import UniformTypeIdentifiers

    /// The system's own paste button. Any other button that reads the clipboard is
    /// refused, or makes the system ask each time.
    struct PasteKey: UIViewRepresentable {
        let router: InputRouter

        func makeCoordinator() -> Target { Target(router) }

        func makeUIView(context: Context) -> UIPasteControl {
            let configuration = UIPasteControl.Configuration()
            configuration.displayMode = .iconOnly
            configuration.baseBackgroundColor = UIColor(Palette.sidebar)
            configuration.baseForegroundColor = UIColor(Palette.text)
            configuration.cornerRadius = 13
            let control = UIPasteControl(configuration: configuration)
            control.maximumContentSizeCategory = .extraExtraExtraLarge
            control.target = context.coordinator
            return control
        }

        func updateUIView(_ control: UIPasteControl, context: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIPasteControl, context: Context) -> CGSize? {
            CGSize(width: 44, height: 44)
        }

        final class Target: UIResponder {
            private let router: InputRouter

            init(_ router: InputRouter) {
                self.router = router
                super.init()
                pasteConfiguration = UIPasteConfiguration(
                    acceptableTypeIdentifiers: [UTType.item.identifier])
            }

            override func paste(itemProviders: [NSItemProvider]) {
                Clipboard.read(itemProviders, onFiles: router.attach, onText: router.pasteText())
            }
        }
    }
#endif
