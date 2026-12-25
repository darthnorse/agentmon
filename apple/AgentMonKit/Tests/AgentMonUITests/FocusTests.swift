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
        private let app = AppModel(settings: Settings(UserDefaults(suiteName: UUID().uuidString)!))
        private let fleet: Fleet
        private let workspace: Workspace
        private let router = InputRouter()
        private let connections = Connections()
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        private let talk = PaneRef(serverID: "s1", target: "default", paneID: "%1")
        private let talk2 = PaneRef(serverID: "s1", target: "default", paneID: "%2")
        private let shell = PaneRef(serverID: "s1", target: "default", paneID: "%3")
        private let shell2 = PaneRef(serverID: "s1", target: "default", paneID: "%4")
        private let later = (5...14).map { PaneRef(serverID: "s1", target: "default", paneID: "%\($0)") }

        private final class Connections {
            var talks: [PaneRef: RecordingConversation] = [:]
            var shells: [PaneRef: RecordingConnection] = [:]
        }

        init() throws {
            window.isReleasedWhenClosed = false
            app.settings.openPanes = [talk, talk2, shell, shell2]
            app.settings.conversationPanes = [talk, talk2]
            app.settings.sidebarVisible = true
            let client = HubClient(
                address: try HubAddress(userInput: "http://localhost:1", allowLocalHTTP: true), tokens: MemoryTokenStore())
            fleet = Fleet(client: client)
            workspace = Workspace(client: client, fleet: fleet, states: SessionStates(), settings: app.settings) {
                [connections] ref in
                let connection = RecordingConnection()
                connections.shells[ref] = connection
                return TerminalSession(
                    ref: ref, connection: connection, settle: .zero, snapshot: { Data() }, refresh: {}, onState: { _ in })
            } makeConversation: { [connections] ref in
                let connection = RecordingConversation()
                connections.talks[ref] = connection
                return ConversationSession(ref: ref, connection: connection, refresh: {})
            } onSeen: { _ in }
            workspace.presentation = .wide
        }

        private func show(size: CGSize = CGSize(width: 1200, height: 800)) async throws {
            window.setContentSize(size)
            window.contentView = NSHostingView(
                rootView: Stage(app: app, fleet: fleet, workspace: workspace, router: router, size: size))
            window.contentView!.layoutSubtreeIfNeeded()
            for ref in [talk, talk2] { try say("Some words to select here", in: ref) }
            try await eventually { [self] in text(in: talk) != nil && (size.width < 1200 || text(in: talk2) != nil) }
        }

        private func say(_ text: String, in ref: PaneRef) throws {
            let json = #"""
                {"t":"state","version":1,"agent":"claude","id":"a","folder":"/","model":"m","mode":"plan","status":"idle",
                "since":0,"turns":0,"changes":0,"endedBecause":"","models":[],"modes":[],"commands":[],"tasks":[]}
                """#
            guard case .state(let state, _, _) = try #require(IncomingMessage(json)) else { return }
            connections.talks[ref]?.onEvent?(
                .message(.state(state, items: [Item(id: "a", kind: .text, text: text)], earlier: false)))
        }

        private func view(_ ref: PaneRef) -> NSView {
            switch workspace.session(for: ref) {
            case .terminal(let session): TerminalHost.host(for: session).view
            case .conversation(let session): ComposerHost.host(for: session).textView
            }
        }

        private func hasKeyboard(_ ref: PaneRef) -> Bool { window.firstResponder === view(ref) }

        private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView? = nil) -> [Kind] {
            let view = view ?? window.contentView!
            return [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        private var search: NSTextField { all(NSTextField.self)[0] }

        /// The agent's words in a window, above its message box.
        private func text(in ref: PaneRef) -> SelectableTextView? {
            let box = view(ref)
            guard box.window != nil else { return nil }
            let left = box.convert(box.bounds, to: nil).midX, top = box.convert(box.bounds, to: nil).maxY
            return all(SelectableTextView.self).filter {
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
                try await settled()
                #expect(hasKeyboard(later.last!), "\(round)")
                window.makeFirstResponder(search)
                workspace.selectTile(1)
                try await settled()
                #expect(hasKeyboard(talk), "\(round)")
                workspace.selectTile(workspace.open.count)
            }
        }

        @Test func aWindowScrolledBackIntoSightHasTheKeyboardUnlessItIsElsewhere() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            for ref in [shell, talk] {
                for isSearching in [false, true] {
                    workspace.openSession(ref)
                    try await eventually { hasKeyboard(ref) }
                    workspace.gridPosition = later.last
                    try await settled()
                    #expect(view(ref).visibleRect.isEmpty)
                    if isSearching { window.makeFirstResponder(search) }
                    workspace.gridPosition = ref
                    try await settled()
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
            try await settled()
            type("a")
            #expect(connections.shells[last]?.sent == Array("a".utf8))
            for ref in [shell, talk] {
                workspace.openSession(ref)
                type("b")
                #expect(!hasKeyboard(last))
                try await settled()
                #expect(hasKeyboard(ref))
                workspace.openSession(last)
                try await settled()
                #expect(hasKeyboard(last))
            }
            #expect(connections.shells[last]?.sent == Array("a".utf8))
        }

        /// Or the on-screen keyboard would fall and rise again, which the app tests can't see.
        @Test func whereOneWindowIsShownTheOldOneKeepsTheKeyboardUntilTheNextIsThere() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            let last = later.last!
            try await settled()
            workspace.show(last, as: .maximized)
            workspace.presentation = .narrowSession
            try await settled()
            workspace.openSession(talk)
            #expect(view(talk).window == nil && hasKeyboard(last))
            try await settled()
            #expect(hasKeyboard(talk))
        }

        @Test func backInTheGridTheActiveWindowIsInSightAndHasTheKeyboard() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            let large = later.last!
            for ref in [later[7], shell, talk] {
                workspace.activate(ref)
                try await settled()
                workspace.show(large, as: .maximized)
                try await settled()
                #expect(hasKeyboard(large))
                workspace.showGrid()
                type("b")
                try await settled()
                #expect(workspace.active == ref && hasKeyboard(ref) && !view(ref).visibleRect.isEmpty)
                workspace.openSession(large)
                try await settled()
            }
            #expect(connections.shells[large]?.sent == [])
        }

        @Test func aSessionThatChangesItsKindKeepsTheKeyboard() async throws {
            try await show()
            try await eventually { hasKeyboard(talk) }
            for conversations in [[talk2], [talk, talk2]] {
                let old = view(talk)
                app.settings.conversationPanes = conversations
                fleet.onListed?("s1")
                try await settled()
                #expect(view(talk) !== old && hasKeyboard(talk))
            }
            window.makeFirstResponder(search)
            app.settings.conversationPanes = [talk2]
            fleet.onListed?("s1")
            try await settled()
            #expect(!hasKeyboard(talk), "the search field keeps it")
        }

        @Test func closingAWindowShowsTheNextOne() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            workspace.activate(talk)
            workspace.close(talk)
            try await settled()
            #expect(workspace.active == talk2 && hasKeyboard(talk2))
        }

        @Test func theLastOneSelectedHasTheKeyboard() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            workspace.activate(talk2)
            try await eventually { hasKeyboard(talk2) }
            for ref in later {
                workspace.gridPosition = ref
                try await eventually { view(ref).window != nil }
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
                    try await settled()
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
            try await settled()
            #expect(!hasKeyboard(shell))
        }

        /// SwiftUI has drawn, and drawn again what came of that.
        private func settled() async throws {
            var frames: [NSRect] = [], quiet = 0
            try await eventually {
                let now = all(NSView.self).map { $0.convert($0.bounds, to: nil) }
                quiet = now == frames ? quiet + 1 : 0
                frames = now
                return quiet == 10
            }
        }

        // MARK: Clicking

        private func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        private func press(_ path: NSPoint..., meanwhile: () -> Void = {}) {
            NSApplication.shared.sendEvent(event(.leftMouseDown, path[0]))
            for point in path.dropFirst() { NSApplication.shared.sendEvent(event(.leftMouseDragged, point)) }
            meanwhile()
            NSApplication.shared.sendEvent(event(.leftMouseUp, path.last!))
        }

        private func place(_ view: NSView, x: CGFloat = 0.5, y: CGFloat = 0.5) -> NSPoint {
            view.convert(NSPoint(x: view.bounds.width * x, y: view.bounds.height * y), to: nil)
        }

        @Test func aClickInTheTextOfAWindowSelectsIt() async throws {
            try await show()
            press(place(try #require(text(in: talk2)), x: 0.1))
            try await eventually { hasKeyboard(talk2) }
            #expect(workspace.active == talk2)
        }

        @Test func aClickInTheEmptyPartOfAWindowSelectsIt() async throws {
            try await show()
            let words = place(try #require(text(in: talk2)))
            press(NSPoint(x: words.x, y: words.y + 60))
            try await eventually { hasKeyboard(talk2) }
            #expect(workspace.active == talk2)
        }

        @Test func aClickInABoxOrATerminalSelectsItsWindow() async throws {
            try await show()
            for ref in [talk2, shell, talk, shell2] {
                press(place(view(ref)))
                try await eventually { hasKeyboard(ref) }
                #expect(workspace.active == ref)
            }
        }

        @Test func aClickTakesTheKeyboardBackFromTheSearchField() async throws {
            try await show()
            workspace.activate(talk)
            window.makeFirstResponder(search)
            press(place(try #require(text(in: talk)), x: 0.1))
            try await eventually { hasKeyboard(talk) }
        }

        /// The text view selects with gestures of its own, which take no made-up events.
        @Test func textThatWasJustSelectedKeepsTheKeyboard() async throws {
            try await show()
            let words = try #require(text(in: talk2))
            press(place(words, x: 0.05), place(words, x: 0.2)) {
                window.makeFirstResponder(words)
                words.setSelectedRange(NSRange(location: 0, length: 4))
            }
            try await eventually { workspace.active == talk2 }
            #expect(window.firstResponder === words)

            press(NSPoint(x: place(words).x, y: place(words).y + 60))
            try await eventually { hasKeyboard(talk2) }

            window.makeFirstResponder(words)
            press(place(words, x: 0.02)) { words.setSelectedRange(NSRange()) }
            try await eventually { hasKeyboard(talk2) }
        }

        @Test func draggingInATerminalSelectsItsWindow() async throws {
            try await show()
            workspace.activate(talk)
            press(place(view(shell), x: 0.1), place(view(shell), x: 0.2), place(view(shell), x: 0.3))
            try await eventually { hasKeyboard(shell) }
            #expect(workspace.active == shell)
        }

        @Test func aClickOnTheBarAboveSelectsNoWindowScrolledUnderIt() async throws {
            try await show(size: CGSize(width: 700, height: 700))
            for ref in later { workspace.openSession(ref) }
            try await eventually { hasKeyboard(later.last!) }
            press(NSPoint(x: 460, y: 690))
            try await settled()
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
