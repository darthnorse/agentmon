#if os(iOS)
    import SwiftUI
    import UIKit

    /// The key row as an input accessory: attached to the keyboard, it shows
    /// whenever the keyboard does.
    final class KeyboardBar: UIInputView {
        private(set) static weak var onScreen: KeyboardBar?

        private let row: UIHostingController<KeyRow>

        /// - Parameter field: The view whose keyboard this is. Asking the first
        ///   responder through UIKit instead passes SwiftTerm by, which declines
        ///   actions it doesn't know.
        init(router: InputRouter, field: UIResponder) {
            row = UIHostingController(rootView: KeyRow(router: router) { [weak field] in
                _ = field?.resignFirstResponder()
            })
            super.init(frame: CGRect(x: 0, y: 0, width: 320, height: KeyRow.height), inputViewStyle: .keyboard)
            row.safeAreaRegions = []
            row.view.backgroundColor = .clear
            row.view.frame = bounds
            row.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(row.view)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { Self.onScreen = self } else if Self.onScreen === self { Self.onScreen = nil }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }
#endif
