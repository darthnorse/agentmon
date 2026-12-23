#if os(iOS)
    import SwiftUI
    import UIKit

    /// The key row as an input accessory: attached to the keyboard, it shows
    /// whenever the keyboard does.
    final class KeyboardBar: UIInputView {
        private let row: UIHostingController<KeyRow>

        init(router: InputRouter) {
            row = UIHostingController(rootView: KeyRow(router: router) {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            })
            super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
            row.safeAreaRegions = []
            row.view.backgroundColor = .clear
            row.view.frame = bounds
            row.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(row.view)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }
#endif
