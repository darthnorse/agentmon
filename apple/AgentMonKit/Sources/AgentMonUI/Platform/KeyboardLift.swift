import AgentMonCore
import SwiftUI

/// How far to move content up so its bottom clears the on-screen keyboard. Worked
/// out from the two frames each time, so it can't be left over from an earlier
/// keyboard. A floating keyboard covers whatever the user puts it over, and moves
/// nothing.
func keyboardLift(container: CGRect, keyboard: CGRect?) -> CGFloat {
    guard let keyboard,
        keyboard.minX <= container.minX, keyboard.maxX >= container.maxX, keyboard.maxY >= container.maxY
    else { return 0 }
    return min(max(0, container.maxY - keyboard.minY), container.height)
}

/// Tells its content how far to move up for the keyboard. The content keeps its
/// size, so that showing the keyboard never resizes a session.
struct KeyboardLifted<Content: View>: View {
    /// Else the content can be seen behind the bar above it.
    var isClipped = true
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var lift: CGFloat = 0

    var body: some View {
        #if os(macOS)
            content(0)
        #else
            VStack(spacing: 0) { content(lift) }
                .background { KeyboardReader(lift: $lift) }
                .clipShape(Rectangle().inset(by: isClipped ? 0 : -1000))
                .ignoresSafeArea(.keyboard)
        #endif
    }
}

/// The room for windows. A single conversation goes on behind the bar, up to the screen's
/// edge.
struct WindowSpace<Content: View>: View {
    let workspace: Workspace
    /// Gets how far to move up for the keyboard, and how much of its top is behind the bar.
    /// That stays the same with the keyboard: a list with another height or inset scrolls,
    /// and the system then hides the menu of a word that is being selected.
    @ViewBuilder let content: (_ lift: CGFloat, _ covered: CGFloat) -> Content

    var body: some View {
        let isBehindBar = workspace.showsOneConversation
        KeyboardLifted(isClipped: !isBehindBar) { lift in
            GeometryReader { space in
                // A split view gives no room at first, and tiles laid out in that stay narrow.
                if space.size.width > 0 {
                    content(lift, isBehindBar ? space.safeAreaInsets.top : 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: isBehindBar ? .top : [])
                }
            }
        }
    }
}

/// Moves the windows up only as far as the active one needs, and never so far that
/// the cursor of a terminal leaves the screen.
struct LiftedForActive: ViewModifier {
    let lift: CGFloat
    /// The room between the active window and the keyboard's side of the screen.
    var spaceBelow: CGFloat = 0
    let workspace: Workspace
    @State private var height: CGFloat = 0

    /// The most that a layout leaves free below a terminal.
    private static let margin: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .offset(y: -max(0, distance - spaceBelow))
    }

    private var distance: CGFloat {
        // Its revision goes up with everything drawn.
        guard lift > 0, let ref = workspace.active, let terminal = workspace.terminal(for: ref), terminal.revision > 0
        else { return lift }
        let host = TerminalHost.host(for: terminal)
        // A file on its way is shown at the bottom.
        let room = workspace.typedFiles[ref] == nil ? host.roomBelowText : 0
        return min(lift - room, height - Self.margin - host.heightFromCursor)
    }
}

#if os(iOS)
    import UIKit

    private struct KeyboardReader: UIViewRepresentable {
        @Binding var lift: CGFloat

        func makeUIView(context: Context) -> ReaderView { ReaderView() }

        func updateUIView(_ view: ReaderView, context: Context) {
            view.onChange = { lift, animation in
                withAnimation(animation) { self.lift = lift }
            }
        }
    }

    private final class ReaderView: UIView {
        var onChange: ((CGFloat, Animation?) -> Void)?
        /// Of all readers, as one that comes while the keyboard is up is told nothing of it.
        private static var keyboard: CGRect?
        private var lift: CGFloat = 0

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(changed), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
            center.addObserver(
                self, selector: #selector(shown), name: UIResponder.keyboardDidShowNotification, object: nil)
            center.addObserver(
                self, selector: #selector(hidden), name: UIResponder.keyboardWillHideNotification, object: nil)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        @objc private func changed(_ note: Notification) {
            // Turning the device just after the keyboard has gone reports it as shown
            // again, without animation. One that does come up like that is noticed once shown.
            guard Self.keyboard != nil || note.keyboardDuration > 0 else { return }
            Self.keyboard = note.keyboardFrame
            update(note)
        }

        /// Once a sheet over the app has closed, the keyboard comes back with a
        /// frame that leaves out the key row on top of it.
        @objc private func shown(_ note: Notification) {
            Self.keyboard = note.keyboardFrame
            if let row = KeyboardBar.onScreen, let window = row.window {
                Self.keyboard = Self.keyboard?.union(window.screen.coordinateSpace.convert(row.bounds, from: row))
            }
            update(note)
        }

        @objc private func hidden(_ note: Notification) {
            Self.keyboard = nil
            update(note)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update(nil)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            update(nil)
        }

        private func update(_ note: Notification?) {
            guard let window else { return }
            // As wide as the window: a sidebar that slides in is still beside the screen here.
            let inWindow = convert(bounds, to: window)
            let container = window.screen.coordinateSpace.convert(
                CGRect(x: 0, y: inWindow.minY, width: window.bounds.width, height: inWindow.height), from: window)
            let next = keyboardLift(container: container, keyboard: Self.keyboard)
            guard next != lift else { return }
            lift = next
            let duration = note?.keyboardDuration ?? 0
            let onChange = onChange
            // Layout may be running, when SwiftUI state can't be changed.
            DispatchQueue.main.async { onChange?(next, duration > 0 ? .easeOut(duration: duration) : nil) }
        }
    }

    extension Notification {
        fileprivate var keyboardFrame: CGRect? { userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect }
        fileprivate var keyboardDuration: Double {
            userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
        }
    }
#endif
