#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    /// Who has the keyboard. On iPhone and iPad a window without an app never has it, so
    /// there the app's own tests show it.
    @MainActor @Suite final class FocusTests {
        private let app = AppModel(settings: newSettings())
        private let panes: OpenPanes
        private var fleet: Fleet { panes.fleet }
        private var workspace: Workspace { panes.workspace }
        private let router = InputRouter()
        private let window = NSWindow.hosting(CGSize(width: 1200, height: 800), styleMask: [.titled])
        private let talk = PaneRef(serverID: "s1", target: "default", paneID: "%1")
        private let talk2 = PaneRef(serverID: "s1", target: "default", paneID: "%2")
        private let shell = PaneRef(serverID: "s1", target: "default", paneID: "%3")
        private let shell2 = PaneRef(serverID: "s1", target: "default", paneID: "%4")
        private let later = (5...14).map { PaneRef(serverID: "s1", target: "default", paneID: "%\($0)") }

        init() throws {
            app.settings.sidebarVisible = true
            panes = try OpenPanes(conversations: [talk, talk2], terminals: [shell, shell2], settings: app.settings)
        }

        private func show(size: CGSize = CGSize(width: 1200, height: 800)) async throws {
            window.setContentSize(size)
            window.show(Stage(app: app, fleet: fleet, workspace: workspace, router: router, size: size))
            for ref in [talk, talk2] { say("Some words to select here", in: ref) }
            try await eventually { [self] in text(in: talk) != nil && (size.width < 1200 || text(in: talk2) != nil) }
        }

        private func say(_ text: String, in ref: PaneRef) {
            panes.conversations[ref]?.say(conversationState(), items: [Item(id: "a", kind: .text, text: text)])
        }

        private func view(_ ref: PaneRef) -> NSView {
            workspace.session(for: ref).host.field
        }

        private func hasKeyboard(_ ref: PaneRef) -> Bool { workspace.session(for: ref).host.isFocused }

        private var search: NSTextField { window.all(NSTextField.self)[0] }

        /// The agent's words in a window, above its message box.
        private func text(in ref: PaneRef) -> SelectableTextView? {
            let box = view(ref)
            guard box.window != nil else { return nil }
            let left = box.convert(box.bounds, to: nil).midX, top = box.convert(box.bounds, to: nil).maxY
            return window.all(SelectableTextView.self).filter {
                let frame = $0.convert($0.bounds, to: nil)
                return abs(frame.midX - left) < 250 && frame.minY > top
            }.min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        }

        // MARK: Selecting

        @Test func selectingAWindowGivesItTheKeyboard() async throws {
            try await show()
            for ref in [talk2, shell, talk, shell2, shell, talk2] {
                workspace.activate(ref)
                try await eventually { hasKeyboard(ref) }
            }
        }

        @Test func theActiveWindowHasTheKeyboardFromTheStart() async throws {
            try await show()
            try await eventually { hasKeyboard(talk) }
        }

        @Test func selectingTheActiveWindowAgainTakesTheKeyboardBack() async throws {
            try await show()
            workspace.activate(talk)
            window.makeFirstResponder(search)
            #expect(!hasKeyboard(talk))
            workspace.openSession(talk)
            try await eventually { hasKeyboard(talk) }
        }

        @Test func aWindowOutOfSightGetsTheKeyboardOnceItIsThere() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            for round in 1...5 {
                try await window.settled()
                #expect(hasKeyboard(later.last!), "\(round)")
                window.makeFirstResponder(search)
                workspace.selectTile(1)
                try await window.settled()
                #expect(hasKeyboard(talk), "\(round)")
                workspace.selectTile(workspace.open.count)
            }
        }

        /// As the user does.
        private func scrollGrid(to ref: PaneRef) {
            let grid = window.all(NSScrollView.self).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }!
            let content = grid.documentView!
            let top = content.convert(view(ref).bounds, from: view(ref)).minY - 100
            grid.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, top), content.frame.height - grid.contentSize.height)))
            grid.reflectScrolledClipView(grid.contentView)
        }

        @Test func aWindowScrolledBackIntoSightHasTheKeyboardUnlessItIsElsewhere() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            for ref in [shell, talk] {
                for isSearching in [false, true] {
                    workspace.openSession(ref)
                    try await window.settled()
                    #expect(hasKeyboard(ref))
                    scrollGrid(to: later.last!)
                    try await window.settled()
                    #expect(view(ref).visibleRect.isEmpty)
                    if isSearching { window.makeFirstResponder(search) }
                    scrollGrid(to: ref)
                    try await window.settled()
                    #expect(hasKeyboard(ref) != isSearching, "\(ref.paneID)")
                }
            }
        }

        private func type(_ key: String) {
            window.sendEvent(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 7)!)
        }

        @Test func whatIsTypedBeforeTheWindowIsThereGoesNowhere() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            let last = later.last!
            try await window.settled()
            type("a")
            #expect(panes.terminals[last]?.sent == Array("a".utf8))
            for ref in [shell, talk] {
                workspace.openSession(ref)
                type("b")
                #expect(!hasKeyboard(last))
                try await window.settled()
                #expect(hasKeyboard(ref))
                workspace.openSession(last)
                try await window.settled()
                #expect(hasKeyboard(last))
            }
            #expect(panes.terminals[last]?.sent == Array("a".utf8))
        }

        /// It names a place in the picture as it was, so it must not wait for the new one.
        @Test func theProgramGetsTheClickThatTakesTheSize() async throws {
            try await show()
            workspace.activate(talk)
            let session = workspace.terminal(for: shell)!, connection = panes.terminals[shell]!
            connection.onEvent?(.open)
            try await window.settled()
            session.reported(row(pane: GridSize(cols: 200, rows: 50), sizedBy: 1), requestedAt: Date())
            connection.onEvent?(.message(.output(Data("\u{1b}[?1000h\u{1b}[?1006hReady".utf8))))
            try await eventually { session.isDrawn && session.shownSize?.cols == 200 }
            connection.log = []

            let terminal = view(shell)
            let middle = terminal.convert(NSPoint(x: terminal.bounds.midX, y: terminal.bounds.midY), to: nil)
            // A window that is not in front keeps the first click from its views.
            window.press(middle) { terminal.mouseDown(with: window.event(.leftMouseDown, middle)) }
            terminal.mouseUp(with: window.event(.leftMouseUp, middle))
            try await eventually { connection.log.contains("hand over") }
            #expect(workspace.active == shell)
            try await window.settled()
            #expect(connection.log.count { $0.hasPrefix("send") } == 2)
            #expect(isMouseReport(connection.sent))
            #expect(connection.log.count { $0 == "hand over" } == 1)
        }

        /// Or the on-screen keyboard would fall and rise again, which the app tests can't see.
        @Test func whereOneWindowIsShownTheOldOneKeepsTheKeyboardUntilTheNextIsThere() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            let last = later.last!
            try await window.settled()
            workspace.show(last, as: .focus)
            workspace.presentation = .narrowSession
            try await window.settled()
            workspace.openSession(talk)
            #expect(view(talk).window == nil && hasKeyboard(last))
            try await window.settled()
            #expect(hasKeyboard(talk))
        }

        @Test func backInTheGridTheActiveWindowIsInSightAndHasTheKeyboard() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            let large = later.last!
            for ref in [later[7], shell, talk] {
                workspace.activate(ref)
                try await window.settled()
                workspace.show(large, as: .maximized)
                try await window.settled()
                #expect(hasKeyboard(large))
                workspace.showGrid()
                type("b")
                try await window.settled()
                #expect(workspace.active == ref && hasKeyboard(ref) && !view(ref).visibleRect.isEmpty)
                workspace.openSession(large)
                try await window.settled()
            }
            #expect(panes.terminals[large]?.sent == [])
        }

        @Test func soIsTheOneThatTheGridWasAt() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            let last = later.last!
            try await window.settled()
            #expect(!view(last).visibleRect.isEmpty)
            workspace.show(last, as: .maximized)
            try await window.settled()
            workspace.showGrid()
            try await window.settled()
            #expect(workspace.active == last && !view(last).visibleRect.isEmpty)
        }

        @Test func aSessionThatChangesItsKindKeepsTheKeyboard() async throws {
            try await show()
            try await eventually { hasKeyboard(talk) }
            for conversations in [[talk2], [talk, talk2]] {
                let old = view(talk)
                app.settings.conversationPanes = conversations
                fleet.onListed?("s1")
                try await window.settled()
                #expect(view(talk) !== old && hasKeyboard(talk))
            }
            window.makeFirstResponder(search)
            app.settings.conversationPanes = [talk2]
            fleet.onListed?("s1")
            try await window.settled()
            #expect(!hasKeyboard(talk), "the search field keeps it")
        }

        @Test func closingAWindowShowsTheNextOne() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            workspace.activate(talk)
            workspace.close(talk)
            try await window.settled()
            #expect(workspace.active == talk2 && hasKeyboard(talk2))
        }

        @Test func theLastOneSelectedHasTheKeyboard() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            workspace.activate(talk2)
            try await eventually { hasKeyboard(talk2) }
            for ref in later {
                scrollGrid(to: ref)
                try await eventually { !view(ref).visibleRect.isEmpty }
            }
            #expect(!later.contains(where: hasKeyboard))
        }

        @Test func closingAWindowHandsTheKeyboardToTheNext() async throws {
            try await show()
            workspace.activate(talk2)
            workspace.close(talk2)
            #expect(workspace.active == shell)
            try await eventually { hasKeyboard(shell) }
        }

        @Test func theKeyboardStaysThroughEveryLayout() async throws {
            try await show()
            for ref in [talk, shell] {
                workspace.activate(ref)
                try await eventually { hasKeyboard(ref) }
                for change in [
                    { self.workspace.show(ref, as: .maximized) }, { self.workspace.showGrid() },
                    { self.workspace.show(ref, as: .focus) }, { self.workspace.activate(self.shell2) },
                    { self.workspace.activate(ref) }, { self.workspace.showGrid() },
                ] {
                    change()
                    let active = workspace.active!
                    try await window.settled()
                    #expect(hasKeyboard(active), "\(active.paneID) \(workspace.arrangement)")
                }
            }
        }

        /// A layout change of its own accord selects nothing.
        @Test func aTerminalKeepsTheKeyboardWhileItsWindowMoves() async throws {
            try await show()
            workspace.activate(shell)
            try await eventually { hasKeyboard(shell) }
            window.makeFirstResponder(search)
            workspace.showGrid()
            try await window.settled()
            #expect(!hasKeyboard(shell))
        }

        // MARK: Clicking

        private func place(_ view: NSView, x: CGFloat = 0.5, y: CGFloat = 0.5) -> NSPoint {
            view.convert(NSPoint(x: view.bounds.width * x, y: view.bounds.height * y), to: nil)
        }

        @Test func aClickInTheTextOfAWindowSelectsIt() async throws {
            try await show()
            window.press(place(try #require(text(in: talk2)), x: 0.1))
            try await eventually { hasKeyboard(talk2) }
            #expect(workspace.active == talk2)
        }

        @Test func aClickInTheEmptyPartOfAWindowSelectsIt() async throws {
            try await show()
            let words = place(try #require(text(in: talk2)))
            window.press(NSPoint(x: words.x, y: words.y + 60))
            try await eventually { hasKeyboard(talk2) }
            #expect(workspace.active == talk2)
        }

        @Test func aClickBesideTheMessageBoxOfAWideWindowSelectsIt() async throws {
            workspace.close(shell)
            workspace.close(shell2)
            try await show(size: CGSize(width: 2400, height: 800))
            try await window.settled()
            for ref in [talk2, talk] {
                let box = view(ref).convert(view(ref).bounds, to: nil)
                window.press(NSPoint(x: box.minX - 80, y: box.midY))
                try await eventually { hasKeyboard(ref) }
                #expect(workspace.active == ref)
            }
        }

        @Test func aClickInABoxOrATerminalSelectsItsWindow() async throws {
            try await show()
            for ref in [talk2, shell, talk, shell2] {
                window.press(place(view(ref)))
                try await eventually { hasKeyboard(ref) }
                #expect(workspace.active == ref)
            }
        }

        @Test func aClickTakesTheKeyboardBackFromTheSearchField() async throws {
            try await show()
            workspace.activate(talk)
            window.makeFirstResponder(search)
            window.press(place(try #require(text(in: talk)), x: 0.1))
            try await eventually { hasKeyboard(talk) }
        }

        /// The text view selects with gestures of its own, which take no made-up events.
        @Test func textThatWasJustSelectedKeepsTheKeyboard() async throws {
            try await show()
            let words = try #require(text(in: talk2))
            window.press(place(words, x: 0.05), place(words, x: 0.2)) {
                window.makeFirstResponder(words)
                words.setSelectedRange(NSRange(location: 0, length: 4))
            }
            try await eventually { workspace.active == talk2 }
            #expect(window.firstResponder === words)

            window.press(NSPoint(x: place(words).x, y: place(words).y + 60))
            try await eventually { hasKeyboard(talk2) }

            window.makeFirstResponder(words)
            window.press(place(words, x: 0.02)) { words.setSelectedRange(NSRange()) }
            try await eventually { hasKeyboard(talk2) }
        }

        @Test func draggingInATerminalSelectsItsWindow() async throws {
            try await show()
            workspace.activate(talk)
            window.press(place(view(shell), x: 0.1), place(view(shell), x: 0.2), place(view(shell), x: 0.3))
            try await eventually { hasKeyboard(shell) }
            #expect(workspace.active == shell)
        }

        @Test func aClickOnTheBarAboveSelectsNoWindowScrolledUnderIt() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            try await eventually { hasKeyboard(later.last!) }
            window.press(NSPoint(x: 370, y: 690))
            try await window.settled()
            #expect(workspace.active == later.last)
        }
    }

    /// As `RootView` shows the sessions.
    private struct Stage: View {
        let app: AppModel
        let fleet: Fleet
        let workspace: Workspace
        let router: InputRouter
        let size: CGSize

        var body: some View {
            WideLayout(app: app, fleet: fleet, workspace: workspace, size: size)
                .environment(router)
                .environment(SessionManager())
                .modifier(HardwareKeys(router: router))
                .onAppear { router.serve(workspace) }
        }
    }
#endif
