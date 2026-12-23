#if os(iOS)
    import GameController
    import SwiftUI
    import UIKit

    @MainActor protocol KeyRowField: UIResponder {
        var inputAccessoryView: UIView? { get set }
    }

    /// The key row as an input accessory: attached to the keyboard, it shows
    /// whenever the keyboard does. A hardware keyboard has these keys, and with one
    /// connected there is no row.
    final class KeyboardBar: UIInputView {
        private(set) static weak var onScreen: KeyboardBar?

        private let row: UIHostingController<KeyRow>
        private weak var field: KeyRowField?

        /// - Parameter field: The view whose keyboard this is. Asking the first
        ///   responder through UIKit instead passes SwiftTerm by, which declines
        ///   actions it doesn't know.
        init(router: InputRouter, field: KeyRowField) {
            row = UIHostingController(rootView: KeyRow(router: router) { [weak field] in
                _ = field?.resignFirstResponder()
            })
            super.init(frame: CGRect(x: 0, y: 0, width: 320, height: KeyRow.height), inputViewStyle: .keyboard)
            row.safeAreaRegions = []
            row.view.backgroundColor = .clear
            row.view.frame = bounds
            row.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(row.view)
            self.field = field
            for change in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
                NotificationCenter.default.addObserver(self, selector: #selector(attach), name: change, object: nil)
            }
            attach()
        }

        @objc private func attach() {
            field?.inputAccessoryView = hasHardwareKeyboard ? nil : self
            field?.reloadInputViews()
        }

        private var hasHardwareKeyboard: Bool {
            #if targetEnvironment(simulator)
                // There the Mac's keyboard always counts as one.
                UserDefaults.standard.bool(forKey: "hardwareKeyboard")
            #else
                GCKeyboard.coalesced != nil
            #endif
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { Self.onScreen = self } else if Self.onScreen === self { Self.onScreen = nil }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }
#endif
