#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    /// Two conversations beside each other, as `RootView` shows them, and clicked with the
    /// mouse.
    @MainActor @Suite(.serialized) final class DrawerTests {
        private let app = AppModel(settings: newSettings())
        private let panes: OpenPanes
        private var workspace: Workspace { panes.workspace }
        private let router = InputRouter()
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        private let talk = PaneRef(serverID: "s1", target: "default", paneID: "%1")
        private let talk2 = PaneRef(serverID: "s1", target: "default", paneID: "%2")

        init() throws {
            window.isReleasedWhenClosed = false
            app.settings.sidebarVisible = false
            panes = try OpenPanes(conversations: [talk, talk2], settings: app.settings)
            // SwiftUI makes accessibility elements only once something like VoiceOver asks.
            NSApplication.shared.perform(
                Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
            // Buttons take clicks only in a window that is on screen.
            window.orderBack(nil)
        }

        isolated deinit { window.close() }

        // MARK: What the host says

        private func step(_ id: String, _ output: String, _ state: Item.Step.State = .done, cut: Bool = false) -> Item {
            var step = Item.Step(verb: .run, title: "make \(id)", state: state)
            step.output = output
            step.cut = cut
            return Item(id: id, kind: .step, step: step)
        }

        private func text(_ id: String) -> Item { Item(id: id, kind: .text, text: "Text \(id)") }

        private func say(
            _ items: [Item]? = nil, _ status: ConversationState.Status = .idle, tasks: Int = 0, in ref: PaneRef? = nil
        ) {
            panes.conversations[ref ?? talk]?.say(conversationState(status, tasks: runningTasks(tasks)), items: items)
        }

        private func receive(_ item: Item) { panes.conversations[talk]?.onEvent?(.message(.item(item))) }

        private var sent: [OutgoingMessage] { panes.conversations.values.flatMap(\.sent) }

        private func lines(_ count: Int) -> String { (1...count).map { "line \($0)\n" }.joined() }

        // MARK: What is on screen

        private func show(_ items: [Item]? = nil, _ status: ConversationState.Status = .idle, tasks: Int = 0) async throws {
            show(size: CGSize(width: 1200, height: 800))
            say(items ?? [text("t"), step("a", "from a"), text("u"), step("b", "from b"), text("v")], status, tasks: tasks)
            say([text("t"), step("c", "from c"), text("u")], in: talk2)
            try await settled()
        }

        private func show(size: CGSize) {
            window.setContentSize(size)
            window.contentView = NSHostingView(
                rootView: WideLayout(app: app, fleet: panes.fleet, workspace: workspace, size: size)
                    .modifier(DrawerHost(app: app, workspace: workspace, size: size))
                    .environment(router)
                    .environment(SessionManager())
                    .onAppear { [router, workspace] in router.serve(workspace) })
            window.contentView!.layoutSubtreeIfNeeded()
        }

        private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView? = nil) -> [Kind] {
            let view = view ?? window.contentView!
            return [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        private func shown(_ text: String) -> NSRect? {
            all(SelectableTextView.self).first { $0.string.hasPrefix(text) }.map(frame)
        }

        private func elements(_ matches: (AnyObject) -> Bool) -> [AnyObject] {
            func all(_ element: AnyObject) -> [AnyObject] {
                [element] + ((element.accessibilityChildren?() ?? []) ?? []).flatMap { all($0 as AnyObject) }
            }
            return all(window.contentView!).filter(matches)
        }

        private func buttons(_ label: String) -> [NSRect] {
            elements { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label }
                .compactMap { $0.accessibilityFrame?() }.map(window.convertFromScreen)
        }

        private func click(_ rect: NSRect) async throws {
            window.press(NSPoint(x: rect.minX + 20, y: rect.midY))
            try await settled()
        }

        private func click(_ button: String, in ref: PaneRef? = nil) async throws {
            let frames = buttons(button)
            try await click(try #require(ref == talk2 ? frames.last : frames.first, "\(button)"))
        }

        private func press(_ key: String, _ code: UInt16) {
            NSApplication.shared.sendEvent(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }

        private func hasKeyboard(_ ref: PaneRef) -> Bool {
            window.firstResponder === ComposerHost.host(for: workspace.conversation(for: ref)!).textView
        }

        private func settled() async throws {
            var frames: [NSRect] = [], quiet = 0
            try await eventually(.seconds(20)) {
                let now = self.all(NSView.self).map(self.frame)
                quiet = now == frames ? quiet + 1 : 0
                frames = now
                return quiet == 10
            }
        }

        // MARK: Opening and closing

        @Test func aClickOnAnActivityShowsItsStepsOverTheRightSide() async throws {
            try await show()
            let before = try #require(shown("Text u"))
            #expect(shown("make a") == nil)
            try await click("Ran make a")
            #expect(router.drawer == .activity(talk, "a"))
            #expect(drawer.map(frame)?.maxX == 1200)
            #expect(shown("from a").map { $0.minX > 780 } == true)
            #expect(shown("Text u") == before, "nothing is moved")
        }

        @Test func anotherActivityChangesItAndTheSameOneClosesIt() async throws {
            try await show()
            try await click("Ran make a")
            try await click("Ran make b")
            #expect(router.drawer == .activity(talk, "b"))
            #expect(shown("from b") != nil && shown("from a") == nil)
            try await click("Ran make b")
            #expect(router.drawer == nil && shown("from b") == nil)
        }

        @Test func itClosesWithItsButtonAndAClickBesideIt() async throws {
            try await show()
            try await click("Ran make a")
            try await click("Close")
            #expect(router.drawer == nil)
            try await click("Ran make a")
            try await click(try #require(shown("Text u")))
            #expect(router.drawer == nil)
        }

        /// In a message box it would stop the agent.
        @Test func escapeClosesItAndStopsNothing() async throws {
            try await show([step("a", "from a", .running)], .working)
            workspace.activate(talk)
            try await eventually { self.hasKeyboard(self.talk) }
            try await click("Running make a")
            for hasText in [false, true] {
                if hasText { router.show(.activity(talk, "a")) }
                try await settled()
                if hasText { window.makeFirstResponder(all(SelectableTextView.self).first { $0.string == "from a" }) }
                press("\u{1B}", 53)
                try await settled()
                #expect(router.drawer == nil, "\(hasText)")
            }
            #expect(!sent.contains { $0.t == .stop })
        }

        @Test func aClickInItReachesNothingBehindIt() async throws {
            try await show()
            workspace.activate(talk)
            try await click("Ran make a")
            try await click(try #require(shown("from a")))
            window.press(NSPoint(x: 1000, y: 300))
            try await settled()
            #expect(router.drawer == .activity(talk, "a"))
            #expect(workspace.active == talk)
        }

        @Test func itClosesWithItsConversationOrItsActivity() async throws {
            try await show()
            try await click("Ran make c", in: talk2)
            #expect(router.drawer == .activity(talk2, "c"))
            workspace.close(talk2)
            try await settled()
            #expect(router.drawer == nil)
            try await click("Ran make a")
            say([text("new")])
            try await settled()
            #expect(router.drawer == nil)
        }

        /// The request is in the list, which the drawer can cover.
        @Test func aNewRequestClosesIt() async throws {
            try await show([text("t"), step("a", "from a")], .working)
            try await click("Ran make a")
            receive(Item(id: "r", kind: .request, request: .init(ask: .command, title: "Run?", command: "ls")))
            say(nil, .waiting)
            try await settled()
            #expect(router.drawer == nil)
        }

        @Test func itsTitleSaysWhatItShowsAndWhoseItIs() async throws {
            func titles() -> [String] {
                elements { element in
                    let label: String? = element.accessibilityLabel?()
                    return label?.hasPrefix("Ran make c") == true && element.accessibilityRole?() != .button
                }.compactMap { $0.accessibilityLabel?() }
            }
            try await show()
            router.show(.activity(talk2, "c"))
            try await settled()
            #expect(titles() == ["Ran make c, session"], "no session has a name here")
            workspace.close(talk)
            try await settled()
            #expect(titles() == ["Ran make c"], "there is only one window")
        }

        // MARK: The keyboard

        @Test func theKeyboardIsBackWhereItWasOnceItIsClosed() async throws {
            try await show()
            for ref in [talk, talk2] {
                workspace.activate(ref)
                try await eventually { self.hasKeyboard(ref) }
                router.show(.activity(ref, ref == talk ? "a" : "c"))
                try await settled()
                #expect(!hasKeyboard(ref))
                try await click("Close")
                #expect(hasKeyboard(ref))
            }
        }

        @Test func aWindowSelectedMeanwhileGetsTheKeyboardAfterwards() async throws {
            try await show()
            workspace.activate(talk)
            try await click("Ran make a")
            workspace.selectTile(2)
            try await settled()
            #expect(!hasKeyboard(talk) && !hasKeyboard(talk2))
            press("\u{1B}", 53)
            try await settled()
            #expect(hasKeyboard(talk2))
        }

        // MARK: What it shows

        private var drawer: NSScrollView? {
            all(NSScrollView.self).filter { frame($0).minX > 700 && frame($0).width == 420 }.max { $0.frame.height < $1.frame.height }
        }
        private var below: CGFloat {
            guard let drawer else { return .nan }
            return drawer.documentView!.frame.height - drawer.documentVisibleRect.maxY
        }

        @Test func theLatestStaysInViewUntilTheReaderScrollsUp() async throws {
            try await show([text("t"), step("a", lines(60), .running)], .working)
            try await click("Running make a")
            #expect(abs(below) < 2)
            receive(step("a", lines(90), .running))
            try await settled()
            #expect(shown("line 1\n") != nil && abs(below) < 2)
            receive(step("a", lines(90)))
            receive(step("b", lines(30), .running))
            try await settled()
            #expect(shown("make b") != nil && abs(below) < 2)

            try await scroll(up: 100)
            let before = try #require(shown("make b"))
            receive(step("c", lines(30), .running))
            try await settled()
            #expect(shown("make c") != nil && shown("make b") == before)

            try await scroll(up: -5000)
            #expect(abs(below) < 2)
            receive(step("d", lines(30), .running))
            try await settled()
            #expect(shown("make d") != nil && abs(below) < 2)
        }

        /// As a trackpad does.
        private func scroll(up distance: CGFloat) async throws {
            let center = NotificationCenter.default, scroll = try #require(drawer)
            center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            for part in [0, distance] {
                let end = scroll.documentView!.frame.height - scroll.documentVisibleRect.height
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(end, scroll.documentVisibleRect.minY - part)))
                scroll.reflectScrolledClipView(scroll.contentView)
                center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
                try await settled()
            }
            center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            try await settled()
        }

        /// As a sheet that is pulled down to half its height.
        @Test func theLatestStaysInViewWhenTheRoomGetsLess() async throws {
            try await show([text("t"), step("a", lines(90), .running)], .working, tasks: 1)
            for drawer in [Drawer.activity(talk, "a"), .task(talk, "0")] {
                window.setContentSize(CGSize(width: 1200, height: 800))
                router.show(drawer)
                try await settled()
                panes.conversations[talk]?.onEvent?(.message(.output(task: "0", lines(90))))
                try await settled()
                #expect(abs(below) < 2, "\(drawer)")
                window.setContentSize(CGSize(width: 1200, height: 500))
                try await settled()
                #expect(abs(below) < 2, "\(drawer)")
            }
        }

        @Test func whatIsFinishedIsReadFromItsStart() async throws {
            try await show([step("a", lines(200)), text("t")])
            try await click("Ran make a")
            #expect(drawer?.documentVisibleRect.minY == 0)
            #expect(below > 1000)
        }

        @Test func allOfAnOutputComesInItsPlace() async throws {
            try await show([text("t"), step("a", lines(50), .running), step("b", lines(3), cut: true)], .working)
            router.show(.activity(talk, "a"))
            try await settled()
            let before = try #require(shown("make b"))
            try await click("Show all")
            #expect(sent.contains(OutgoingMessage(.open, id: "b")))
            panes.conversations[talk]?.onEvent?(.message(.full(step("b", lines(200)))))
            try await settled()
            #expect(shown("make b") == before)
        }

        @Test func olderStepsJoinWhatIsShown() async throws {
            try await show([step("b", "from b"), text("t")])
            try await click("Ran make b")
            say([step("a", "from a"), step("b", "from b"), text("t")])
            try await settled()
            #expect(shown("from a") != nil && shown("from b") != nil)
            try await click("Ran 2 commands")
            #expect(router.drawer == nil)
        }

        // MARK: Tasks

        @Test func tasksOpenInItAndOneOfThemWithItsOutput() async throws {
            try await show(tasks: 1)
            try await click("1 running task")
            #expect(router.drawer == .tasks(talk))
            let task = elements {
                let label: String? = $0.accessibilityLabel?()
                return label?.hasPrefix("t, Shell") == true
            }.first
            #expect(task?.accessibilityPerformPress?() == true)
            try await settled()
            #expect(router.drawer == .task(talk, "0"))
            #expect(sent.contains(OutgoingMessage(.output, id: "0")))
            panes.conversations[talk]?.onEvent?(.message(.output(task: "0", "from the task")))
            try await eventually { self.shown("from the task") != nil }
            try await click("Stop t")
            #expect(sent.contains(OutgoingMessage(.stopTask, id: "0")))
            try await click("Background tasks")
            #expect(router.drawer == .tasks(talk))
            say(tasks: 0)
            try await settled()
            #expect(shown("No background tasks") != nil, "it stays when the last one ends")
        }

        // MARK: Room

        private func showNarrow() async throws {
            try await show()
            workspace.presentation = .narrowSession
            window.setContentSize(CGSize(width: 390, height: 800))
            window.contentView = NSHostingView(
                rootView: SessionScreen(app: app, workspace: workspace, ref: talk)
                    .modifier(DrawerHost(app: app, workspace: workspace, size: CGSize(width: 390, height: 800)))
                    .environment(router)
                    .environment(SessionManager()))
            try await settled()
        }

        @Test func aNarrowWindowShowsItAsASheet() async throws {
            try await showNarrow()
            try await click("Ran make a")
            try await eventually { self.window.attachedSheet != nil }
            let sheet = try #require(window.attachedSheet)
            try await eventually { self.all(SelectableTextView.self, in: sheet.contentView!).contains { $0.string == "from a" } }
            router.closeDrawer()
            try await eventually { self.window.attachedSheet == nil }
            try await eventually { self.hasKeyboard(self.talk) }
        }

        /// As a tap on a notification does.
        @Test func anotherConversationOnANarrowWindowIsNotBehindTheSheet() async throws {
            try await showNarrow()
            router.show(.activity(talk, "a"))
            try await eventually { self.window.attachedSheet != nil }
            workspace.openSession(talk2)
            try await eventually { self.window.attachedSheet == nil }
            #expect(router.drawer == nil)
        }
    }
#else
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    @MainActor @Suite struct DrawerTests {
        /// The app's own question about a link would not appear over a sheet.
        @Test func itAsksAboutALinkItself() async throws {
            let panes = try OpenPanes(conversations: [testRef])
            var step = Item.Step(verb: .run, title: "make", state: .done)
            step.output = "See https://example.com"
            panes.conversations[testRef]?.say(conversationState(), items: [Item(id: "a", kind: .step, step: step)])
            let screen = ListScreen()
            screen.show(
                DrawerView(app: AppModel(settings: newSettings()), workspace: panes.workspace, drawer: .activity(testRef, "a"))
                    .environment(InputRouter()))
            try await screen.rests()
            screen.follow("https://example.com")
            try await eventually { screen.hasAlert }
        }
    }
#endif
