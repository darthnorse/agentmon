import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// One after another: each opens windows, and all share the one main thread.
@MainActor @Suite(.serialized) final class ConversationViewTests {
    private let connection = RecordingConversation()
    private lazy var session = ConversationSession(ref: testRef, connection: connection, refresh: {})
    private let screen = ListScreen()

    // MARK: What the host says

    private func receive(_ message: IncomingMessage) { connection.onEvent?(.message(message)) }

    private func state(
        _ status: ConversationState.Status = .working, items: [Item]? = nil, earlier: Bool = false, endedBecause: String = ""
    ) {
        connection.say(conversationState(status, endedBecause: endedBecause), items: items, earlier: earlier)
    }

    private func message(_ number: Int) -> Item {
        Item(
            id: "m\(number)", kind: number.isMultiple(of: 4) ? .user : .text,
            text: "Message \(number). " + String(repeating: "word ", count: number * 7 % 60))
    }

    private func messages(_ numbers: Range<Int>) -> [Item] { numbers.map(message) }

    private func step(_ id: String, _ title: String = "make", _ state: Item.Step.State = .done) -> Item {
        Item(id: id, kind: .step, step: Item.Step(verb: .run, title: title, state: state))
    }

    private var asked: [String?] { connection.sent.filter { $0.t == .older }.map(\.before) }

    // MARK: What is on screen

    /// - Parameter bar: The height of one that the list goes on behind.
    private func open(_ items: [Item], earlier: Bool = false, bar: Double = 0) async throws {
        session.role = .visible
        screen.resize(height: 600 + bar)
        screen.show(MessageList(session: session, fontSize: 15).covered(bar).environment(InputRouter()))
        state(items: items, earlier: earlier)
        try await screen.rests()
    }

    private func expectTheEnd(_ comment: Comment? = nil, at location: SourceLocation = #_sourceLocation) {
        #expect(ListScreen.endOrLine.contains(screen.endsAbove), comment, sourceLocation: location)
    }

    /// Where a text that starts so is, from the top of the window.
    private func place(_ start: String) -> CGFloat? { screen.place(start) }

    private func reading() throws -> String {
        let text = try #require(screen.allTexts.first { $0.text.hasPrefix("Message ") && (0..<500).contains($0.top) }?.text)
        return text.prefix { $0 != "." } + "."
    }

    @Test(arguments: [0.0, 90]) func itOpensAtTheLatest(bar: Double) async throws {
        try await open(messages(0..<100), bar: bar)
        expectTheEnd()
        #expect(place("Message 99.") != nil)
    }

    /// All that are there are laid out, which takes time.
    @Test func onlyTheNewestAreThereUntilTheReaderNearsThem() async throws {
        try await open(messages(0..<200))
        #expect(place("Message 180.") != nil && place("Message 179.") == nil)
        for number in 200..<210 {
            receive(.item(message(number)))
            try await screen.rests()
        }
        #expect(place("Message 190.") != nil && place("Message 189.") == nil)
        try await screen.scrollToTop()
        #expect(place("Message 0.") != nil)
    }

    @Test func aWindowIsFilledThoughTheNewestAreShort() async throws {
        try await open((0..<200).map { Item(id: "m\($0)", kind: .text, text: "Short \($0).") })
        #expect(screen.contentHeight > screen.height)
        expectTheEnd()
        #expect(place("Short 90.") != nil && place("Short 89.") == nil)
        try await screen.scrollToTop()
        #expect(place("Short 0.") != nil)
    }

    @Test func itStaysAtTheBottomWhileTextComes() async throws {
        try await open(messages(0..<100))
        for _ in 0..<20 {
            receive(.text(id: "m99", "More words, enough of them for another line of text in here. "))
            try await screen.rests()
            expectTheEnd()
        }
        state(.done)
        try await screen.rests()
        expectTheEnd()
    }

    @Test(arguments: [10, 30, 60, 120, 200]) func soItDoesWhenALongTextComesAtOnce(lines: Int) async throws {
        try await open(messages(0..<30))
        receive(.item(Item(id: "long", kind: .text, text: String(repeating: "A line.\n", count: lines))))
        try await screen.rests()
        expectTheEnd()
        receive(.item(message(31)))
        try await screen.rests()
        expectTheEnd()
    }

    @Test func itStaysAtTheBottomWhenTheMessageBoxGrows() async throws {
        let box = Box()
        session.role = .visible
        screen.show(AboveABox(box: box, session: session).environment(InputRouter()))
        state(items: messages(0..<100))
        for height in [100.0, 300, 0, 20, 40, 60, 0] {
            box.height = height
            try await screen.rests()
            expectTheEnd("\(height)")
        }
    }

    /// SwiftUI leaves out reports then, and nothing comes after.
    @Test(arguments: [1, 3, 12]) func itIsAtTheEndAfterManyLayoutsInOneFrame(count: Int) async throws {
        try await open(messages(0..<30))
        for _ in 0..<count {
            receive(.text(id: "m29", String(repeating: "More words. ", count: 30)))
            screen.layOut()
        }
        try await screen.rests()
        expectTheEnd()
    }

    @Test func aShortConversationSitsAboveTheMessageBox() async throws {
        try await open([])
        for number in 0..<30 {
            receive(.item(message(number)))
            try await screen.rests()
            expectTheEnd()
        }
    }

    private func output(_ lines: Int, cut: Bool = false) -> Item {
        var step = Item.Step(verb: .run, title: "make", state: .done)
        step.output = String(repeating: "a line of output\n", count: lines)
        step.cut = cut
        return Item(id: "s", kind: .step, step: step)
    }

    @Test(arguments: [5, 30, 40, 80, 120, 200], [0, 3])
    func openingOrClosingAnActivityLeavesItsLineWhereItIs(lines: Int, after: Int) async throws {
        try await open(messages(0..<30) + [output(lines)] + messages(31..<31 + after))
        expectTheEnd()
        let before = try #require(place("Message 29."))
        for _ in 0..<2 {
            session.opened = ["s"]
            try await screen.rests()
            #expect(place("Message 29.").map { abs($0 - before) < 1 } == true)
            #expect(place("make").map { $0 > before && $0 < screen.height } == true)
            session.opened = []
            try await screen.rests()
            #expect(place("Message 29.").map { abs($0 - before) < 1 } == true)
            expectTheEnd()
        }
        receive(.item(message(40)))
        try await screen.rests()
        expectTheEnd()
    }

    @Test(arguments: [40, 200]) func soDoesShowingAllOfAnOutput(lines: Int) async throws {
        session.opened = ["s"]
        try await open(messages(0..<30) + [output(5, cut: true)] + messages(31..<33))
        let before = try #require(place("make"))
        let whole = Task { await session.loadWhole("s") }
        try await eventually { self.connection.sent.contains { $0.t == .open } }
        receive(.full(output(lines)))
        #expect(await whole.value != nil)
        try await screen.rests()
        #expect(place("make").map { abs($0 - before) < 1 } == true)
    }

    /// They were asked for before, and the reader has not scrolled.
    @Test(arguments: [4, 9, 15], [0.0, 90]) func olderMessagesLeaveAnOpenedActivityInView(count: Int, bar: Double) async throws {
        try await open(messages(1..<count) + [output(80)], earlier: true, bar: bar)
        #expect(asked == ["m1"])
        session.opened = ["s"]
        try await screen.rests()
        let before = try #require(place("make"))
        #expect(before > 0 && before < screen.height)
        receive(.older(messages(100..<160), earlier: true))
        try await screen.rests()
        // At most the row at the top moves into view.
        #expect(place("make").map { (0..<130).contains($0 - before + 5) } == true)
        #expect(asked == ["m1"])
    }

    @Test(arguments: [0.0, 90]) func whatIsReadStaysWhileTextComesBelow(bar: Double) async throws {
        try await open(messages(0..<100), bar: bar)
        try await screen.scroll(up: 1200)
        let reading = try reading()
        let before = place(reading)
        for number in 100..<110 {
            receive(.text(id: "m\(number - 1)", String(repeating: "More words. ", count: 30)))
            receive(.item(message(number)))
            try await screen.rests()
        }
        #expect(place(reading) == before)
        #expect(screen.space > 1200)
    }

    /// Once at rest, the list would else be laid out again and again.
    @Test func anEmptyConversationComesToRest() {
        let rows = Rows()
        _ = rows.entries([])
        let shown = rows.shown
        for _ in 0..<3 { #expect(rows.entries([]).isEmpty && rows.shown == shown) }
    }

    /// The row at the top is wrapped anew, which moves the next one by a few lines.
    @Test(arguments: [350.0, 700]) func whatIsReadStaysWhenTheWidthChanges(width: Double) async throws {
        try await open(messages(0..<100))
        try await screen.scroll(up: 2400)
        let reading = try reading()
        let before = try #require(place(reading))
        screen.resize(width: width, height: 600)
        try await screen.rests()
        #expect(place(reading).map { abs($0 - before) < 60 } == true)
    }

    @Test(arguments: 0..<4) func whatIsReadStaysWhenOlderAndNewMessagesComeTogether(delay: Int) async throws {
        try await open(messages(300..<400), earlier: true)
        try await screen.scrollToTop()
        let before = try #require(place("Message 301."))
        receive(.older(messages(200..<300), earlier: true))
        for _ in 0..<delay { await Task.yield() }
        for number in 0..<60 {
            receive(.item(Item(id: "new\(number)", kind: .text, text: String(repeating: "A line.\n", count: 5))))
            await Task.yield()
        }
        try await screen.rests()
        #expect(place("Message 301.").map { abs($0 - before) < 1 } == true)
    }

    /// The host lists the latest, and what is older goes if a step in it still ran.
    @Test(arguments: [0, 22, 60]) func whatIsReadStaysWhenAReconnectDropsTheFirstShown(listed: Int) async throws {
        try await open([step("r", "sleep", .running)] + messages(0..<100))
        try await screen.scroll(up: 2400)
        let reading = try reading()
        let before = try #require(place(reading))
        connection.onEvent?(.dropped)
        state(items: messages(listed..<105))
        try await screen.rests()
        #expect(place(reading).map { abs($0 - before) < 1 } == true)
    }

    /// An allowed request joins the activity before it.
    @Test(arguments: [0, 200]) func theNextMessageStaysWhenTheRowReadIsGone(words: Int) async throws {
        func request(_ outcome: String?) -> Item {
            let reason = "Because. " + String(repeating: "\n\nA paragraph.", count: 6)
            return Item(
                id: "q", kind: .request, request: Item.Request(ask: .command, title: "Run", command: "make", text: reason, outcome: outcome))
        }
        let next = Item(id: "n", kind: .text, text: "Next. " + String(repeating: "word ", count: words))
        try await open(messages(0..<30) + [step("s"), request(nil), next] + messages(31..<43))
        for _ in 0..<80 where place("Next.").map({ $0 < 100 }) ?? true { try await screen.scroll(up: 60) }
        let before = try #require(place("Next."))
        #expect(before < 200, "The request is the first row in view.")
        receive(.item(request("allow")))
        try await screen.rests()
        #expect(place("Next.").map { abs($0 - before) < 1 } == true)
    }

    @Test func aSelectionOutlivesTheNextMessage() async throws {
        try await open(messages(0..<30))
        let view = try #require(screen.textView("Message 29."))
        view.selectedRange = NSRange(location: 0, length: 7)
        receive(.item(message(30)))
        try await screen.rests()
        #expect(screen.textView("Message 29.")?.selectedRange.length == 7)
    }

    @Test(arguments: [0.0, 10, 30]) func textThatComesWhileOneHoldsTheListIsFollowed(up: Double) async throws {
        // The oldest rows go as new ones come, and long ones move the rest far.
        let long = (0..<20).map { Item(id: "m\($0)", kind: .text, text: "Long.\n\nLong.\n\nLong.\n\nLong.\n\nLong.") }
        try await open(long + messages(20..<30))
        try await screen.hold {
            screen.move(up: up)
            try await screen.rests()
            for number in 30..<33 {
                receive(.text(id: "m29", "\n\nMore."))
                try await screen.rests()
                receive(.item(message(number)))
                try await screen.rests()
            }
        }
        expectTheEnd()
        receive(.item(message(33)))
        try await screen.rests()
        expectTheEnd()
    }

    @Observable fileprivate final class Keyboard { var height: CGFloat = 0 }

    private struct AboveKeyboard: View {
        let keyboard: Keyboard, session: ConversationSession

        var body: some View {
            MessageList(session: session, fontSize: 15).covered(90 + keyboard.height).offset(y: -keyboard.height)
        }
    }

    /// At its end the list is only moved up: where it scrolls, the system hides the menu of a
    /// selected word. What is read further up stays where it is on the screen.
    @Test(arguments: [0.0, 120, 1200]) func theListMakesRoomForTheKeyboard(up: Double) async throws {
        let keyboard = Keyboard()
        screen.resize(height: 690)
        session.role = .visible
        screen.show(AboveKeyboard(keyboard: keyboard, session: session).environment(InputRouter()))
        state(items: messages(0..<100))
        try await screen.rests()
        try await screen.scroll(up: up)
        let offset = screen.offset
        for height in [336.0, 0, 336] {
            withAnimation(.easeOut(duration: 0.25)) { keyboard.height = height }
            try await screen.rests()
            if up == 0 {
                #expect(screen.offset == offset, "\(height)")
            } else {
                // Each frame of the movement is rounded to pixels.
                #expect(abs(screen.offset - (offset - height)) < 5, "\(height)")
            }
        }
        let before = screen.offset
        receive(.item(message(100)))
        try await screen.rests()
        #expect((screen.offset > before) == (up == 0), "only at the end does it follow")
        try await screen.scrollToTop()
        #expect(place("Message 0.").map { (426..<460).contains($0) } == true, "it can be read above the keyboard")
    }

    @Test(arguments: [100.0, 300], [0.0, 90]) func butNotOnceOneHasScrolledUp(up: Double, bar: Double) async throws {
        try await open(messages(0..<30), bar: bar)
        let before = try #require(place("Message 28."))
        try await screen.hold {
            screen.move(up: up)
            try await screen.rests()
            receive(.item(message(30)))
            try await screen.rests()
        }
        receive(.item(message(31)))
        try await screen.rests()
        #expect(place("Message 28.").map { abs($0 - before - up) < 1 } == true)
    }

    @Test func whoGoesUpFromTheNewEndHasLeftIt() async throws {
        try await open(messages(0..<15))
        try await screen.hold {
            receive(.item(Item(id: "long", kind: .text, text: String(repeating: "A line.\n", count: 40))))
            try await screen.rests()
            screen.moveToEnd()
            try await screen.rests()
            expectTheEnd()
            screen.move(up: 200)
            try await screen.rests()
        }
        #expect(screen.endsAbove < -100)
    }

    /// One who follows the text pulls the list past its end, and iOS takes that back when
    /// the finger is lifted: 52 points in a recording from an iPad.
    @Test(arguments: [false, true]) func textThatComesInSmallStepsIsFollowed(isPulled: Bool) async throws {
        try await open(messages(0..<30))
        try await screen.hold {
            for _ in 0..<8 {
                receive(.text(id: "m29", "\n\nMore."))
                try await screen.rests()
                if isPulled {
                    screen.moveToEnd()
                    try await screen.rests()
                }
            }
            if isPulled { screen.move(up: 52) }
        }
        expectTheEnd()
    }

    @Test func whoSendsAMessageGoesToTheEnd() async throws {
        try await open(messages(0..<100))
        try await screen.scroll(up: 1200)
        session.send("look", id: "sent")
        try await screen.rests()
        expectTheEnd()
        receive(.item(Item(id: "sent", kind: .user, text: "look")))
        try await screen.rests()
        expectTheEnd()
    }

    @Test(arguments: [0.0, 90]) func reachingTheTopAsksForEachBatchOnce(bar: Double) async throws {
        try await open(messages(300..<400), earlier: true, bar: bar)
        #expect(asked == [])
        try await screen.scrollToTop()
        #expect(asked == ["m300"])
        receive(.text(id: "m399", "More."))
        try await screen.rests()
        #expect(asked == ["m300"])

        let before = place("Message 301.")
        #expect(before != nil)
        receive(.older(messages(200..<300), earlier: true))
        try await screen.rests()
#expect(place("Message 301.") == before)
        #expect(asked == ["m300"])

        try await screen.scrollToTop()
        #expect(asked == ["m300", "m200"])
        receive(.older(messages(100..<200), earlier: false))
        try await screen.rests()
        try await screen.scrollToTop()
        #expect(asked.count == 2)
    }

    @Test func soItDoesAfterAReconnectAtTheTop() async throws {
        try await open(messages(300..<400), earlier: true)
        connection.onEvent?(.dropped)
        try await screen.scrollToTop()
        #expect(asked == [])
        state(items: messages(300..<400), earlier: true)
        try await screen.rests()
        #expect(asked == ["m300"])
    }

    @Test func aListThatDoesNotFillTheWindowIsFilled() async throws {
        try await open([step("s9"), message(3)], earlier: true)
        #expect(asked == ["s9"])
        receive(.older([step("s8")], earlier: true))
        try await screen.rests()
        #expect(asked == ["s9", "s8"])
        receive(.older(messages(0..<60), earlier: true))
        try await screen.rests()
        #expect(asked == ["s9", "s8"])
        expectTheEnd()
    }

    /// The id of an activity is that of its first step, which is another one then.
    @Test func whatIsReadStaysWhenOlderStepsJoinTheFirstActivity() async throws {
        try await open([step("s9")] + messages(300..<400), earlier: true)
        try await screen.scrollToTop()
        let before = place("Message 300.")
        #expect(before != nil)
        receive(.older(messages(200..<300) + [step("s8")], earlier: true))
        try await screen.rests()
        #expect(place("Message 300.") == before)
        #expect(asked == ["s9"])
    }

    @Test func anActivityKeepsItsPlaceInTheListWhenStepsJoinIt() {
        let rows = Rows()
        #expect(rows.entries([step("b"), message(1)]).map(\.id) == ["b", "m1"])
        #expect(rows.entries([step("a"), step("b"), step("c"), message(1)]).map(\.id) == ["b", "m1"])
        #expect(rows.entries([step("x"), message(2)]).map(\.id) == ["x", "m2"])
    }

    @Test func openedStepsStayOpenWhenOlderOnesJoinThemOrTheLayoutChanges() async throws {
        session.opened = ["s2"]
        try await open([step("s1", "one"), step("s2", "two")])
        #expect(place("one") != nil && place("two") != nil)
        state(items: [step("s0", "zero"), step("s1", "one"), step("s2", "two")] + messages(0..<100))
        try await screen.rests()
        try await screen.scrollToTop()
        #expect(place("zero") != nil)
        try await open([step("s0", "zero"), step("s2", "two")])
        #expect(place("zero") != nil)
    }

    // MARK: The end of the list

    /// What it does is said by the step above.
    @Test func theWorkingLineSaysOnlyThatTheAgentWorks() {
        func line(_ status: ConversationState.Status) -> String? {
            state(status, items: [step("a"), step("b", "go test ./...", .running)])
            return MessageList(session: session, fontSize: 15).line
        }
        session.role = .visible
        #expect(line(.working) == "Working")
        for status in [ConversationState.Status.waiting, .done, .idle, .ended] { #expect(line(status) == nil) }
    }

    @Test func anEndSaysWhyOnce() {
        func reason() -> String? { MessageList(session: session, fontSize: 15).reason }
        session.role = .visible
        let notice = Item(id: "n", kind: .notice, text: "Claude ended: out of memory", offer: .restart)
        state(.ended, items: [message(1), notice], endedBecause: "out of memory")
        #expect(reason() == nil)
        state(.ended, endedBecause: "claude was not found")
        #expect(reason() == "claude was not found")
        state(.idle)
        #expect(reason() == nil)
    }
}

/// With the message box, in a workspace.
@MainActor @Suite(.serialized) final class ConversationWindowTests {
    private let app = AppModel(settings: newSettings())
    private let panes: OpenPanes
    private var workspace: Workspace { panes.workspace }
    private var connection: RecordingConversation { panes.conversations[talk]! }
    private let screen = ListScreen()
    private let talk = PaneRef(serverID: "s1", target: "default", paneID: "%1")
    private let shell = PaneRef(serverID: "s1", target: "default", paneID: "%2")
    private let lines = Item(id: "l", kind: .text, text: (1...8).map { "Line \($0)" }.joined(separator: "\n"))

    init() throws {
        panes = try OpenPanes(conversations: [talk], terminals: [shell], settings: app.settings)
    }

    private func show(_ items: [Item], bar: Double = 0) async throws {
        screen.show(
            ConversationView(app: app, workspace: workspace, session: workspace.conversation(for: talk)!)
                .covered(bar).environment(InputRouter()))
        state(.idle, items)
        try await screen.rests()
    }

    private func state(_ status: ConversationState.Status, _ items: [Item]) {
        connection.say(conversationState(status), items: items)
    }

    private func messages(_ numbers: Range<Int>) -> [Item] {
        numbers.map { Item(id: "m\($0)", kind: .text, text: "Message \($0). " + String(repeating: "word ", count: $0 * 7 % 60)) }
    }

    enum Reader: CaseIterable { case atTheEnd, scrolledUp, openedAnActivity }

    /// After a restart, and when the host's latest do not follow on what was there.
    @Test(arguments: [500..<501, 500..<503, 500..<540, 29..<30, 27..<30, 10..<30], Reader.allCases)
    func aShorterListIsShownFromItsEnd(left: Range<Int>, reader: Reader) async throws {
        let running = Item(id: "r", kind: .step, step: Item.Step(verb: .run, title: "make", state: .running))
        let long = Item(id: "long", kind: .text, text: String(repeating: "A line.\n", count: 200))
        try await show([running, long] + messages(0..<30))
        switch reader {
        case .atTheEnd: break
        case .scrolledUp: try await screen.scroll(up: 900)
        case .openedAnActivity:
            workspace.conversation(for: talk)?.opened = ["r"]
            try await screen.rests()
        }
        state(.idle, messages(left))
        try await screen.rests()
        #expect(!screen.texts.isEmpty)
        if reader == .atTheEnd || left.lowerBound == 500 {
            #expect(ListScreen.end.contains(screen.endsAbove))
        }
    }

    /// A tile that is taken away and put back meanwhile can lose its place for good.
    @Test(arguments: [0, 1, 5, 20]) func itStaysAtTheEndWhenTheGridGetsASecondRow(before: Int) async throws {
        func expectTheEnd(at location: SourceLocation = #_sourceLocation) {
            #expect(ListScreen.end.contains(screen.endsAbove), sourceLocation: location)
        }
        func long(_ id: String) -> Item {
            Item(id: id, kind: .text, text: (1...100).map { "Line \($0)" }.joined(separator: "\n"))
        }
        workspace.close(shell)
        screen.resize(width: 1100, height: 680)
        screen.isInGrid = true
        screen.show(GridView(app: app, workspace: workspace, lift: 0).environment(InputRouter()).environment(SessionManager()))
        state(.idle, messages(0..<before) + [long("a")])
        try await screen.rests()
        expectTheEnd()
        let wide = screen.height
        for pane in 2...6 {
            workspace.openSession(PaneRef(serverID: "s1", target: "default", paneID: "%\(pane)"))
            await Task.yield()
        }
        try await screen.rests()
        #expect(screen.height < wide / 2)
        expectTheEnd()
        connection.onEvent?(.message(.item(long("b"))))
        try await screen.rests()
        expectTheEnd()
    }

    @Test func aGridWithMoreTilesThanFitScrollsToThem() async throws {
        let panes = (1...9).map { PaneRef(serverID: "s1", target: "default", paneID: "%\($0)") }
        for pane in panes { workspace.openSession(pane) }
        let lift = Box()
        screen.resize(width: 700, height: 700)
        screen.show(LiftedGrid(app: app, workspace: workspace, lift: lift).environment(InputRouter()).environment(SessionManager()))
        try await screen.rests()
        let grid = GridView(app: app, workspace: workspace, lift: 0)
        let layout = tileLayout(
            count: 9, in: CGSize(width: 700, height: 700), maxColumns: app.settings.maxColumns,
            minTileHeight: grid.minTileHeight)
        #expect(layout.scrolls)
        #expect(screen.contentHeight == layout.bottom(ofTile: 8))

        for index in [8, 0, 4] {
            workspace.gridPosition = panes[index]
            try await screen.rests()
            let top = layout.bottom(ofTile: index) - layout.tileSize.height
            #expect(abs(screen.offset - min(top, screen.contentHeight - 700)) < 1, "\(index)")
        }
        try await screen.scrollToTop()
        #expect(workspace.gridPosition.map(panes.prefix(layout.columns).contains) == true, "a drag is noticed")

        let cutOff = try #require(panes.indices.first { layout.bottom(ofTile: $0) > 700 })
        workspace.activate(panes[cutOff])
        lift.height = 300
        try await screen.rests()
        #expect(screen.offset >= layout.bottom(ofTile: cutOff) - 700)
    }

    @Test(arguments: [11.0, 15, 24]) func aTileHasRoomForEightLines(size: Double) async throws {
        app.settings.conversationFontSize = size
        screen.resize(height: ConversationView.minHeight(fontSize: size))
        try await show([lines])
        #expect((0..<10).contains(screen.height - screen.contentHeight), "\(screen.contentHeight) in \(screen.height)")
    }

    @Test func aGridIsAsHighAsTheTallerKindNeeds() {
        func height(_ open: [PaneRef]) -> CGFloat {
            for ref in [talk, shell] where !open.contains(ref) { workspace.close(ref) }
            for ref in open { workspace.openSession(ref) }
            return GridView(app: app, workspace: workspace, lift: 0).minTileHeight
        }
        for (terminal, conversation) in [(8.0, 24.0), (24.0, 11.0)] {
            app.settings.fontSize = terminal
            app.settings.conversationFontSize = conversation
            let both = height([talk, shell]), shells = height([shell])
            #expect(both == max(shells, SessionTile.headerHeight + ConversationView.minHeight(fontSize: conversation)))
            #expect((both > shells) == (conversation == 24))
            app.settings.conversationPanes = [talk]
        }
    }

    #if os(macOS)
        @Test(arguments: [0.0, 90]) func latestShowsAwayFromTheEndAndGoesThere(bar: Double) async throws {
            try await show((0..<100).map { Item(id: "m\($0)", kind: .text, text: "Message \($0).") }, bar: bar)
            #expect(screen.button("Latest") == nil)
            try await screen.scroll(up: 1200)
            try await eventually { self.screen.button("Latest") != nil }
            screen.press("Latest")
            try await eventually { self.screen.button("Latest") == nil }
            try await screen.rests()
            #expect(ListScreen.end.contains(screen.endsAbove))
        }

        /// Heights that differ make SwiftUI round where the list is, by itself.
        @Test func latestStaysAwayWhileTheListFollowsAText() async throws {
            let items = (0..<200).map { number in
                Item(
                    id: "m\(number)", kind: number % 3 == 0 ? .user : .text,
                    text: number % 3 == 1 ? "```\nlet a = \(number)\n```\n\n- one\n- two" : String(repeating: "words go on ", count: number % 50))
            }
            try await show(items)
            state(.working, items + [Item(id: "long", kind: .text)])
            var timesShown = 0
            for number in 0..<200 {
                connection.onEvent?(.message(.text(id: "long", "Line \(number) of a long reply.\n")))
                for _ in 0..<5 {
                    try await Task.sleep(for: .milliseconds(4))
                    if screen.button("Latest") != nil { timesShown += 1 }
                }
            }
            #expect(timesShown == 0)
        }

        @Test func anEndedAgentCanBeStartedAgain() async throws {
            try await show([lines])
            #expect(screen.button("Start again") == nil)
            state(.ended, [lines])
            try await eventually { self.screen.works("Start again") }
            screen.press("Start again")
            #expect(connection.sent == [OutgoingMessage(.restart, stop: false)])
            connection.onEvent?(.dropped)
            try await eventually { self.screen.button("Start again")?.isAccessibilityEnabled?() == false }
            #expect(connection.sent.count == 1)
        }

        @Test(arguments: [(ConversationEvent.dropped, "Reconnecting…"), (.tooMany, "Too many open terminals")])
        func aConversationWithoutConnectionSaysSoOverItsMessages(event: ConversationEvent, text: String) async throws {
            try await show([lines])
            #expect(!screen.says(text))
            connection.onEvent?(event)
            try await eventually { self.screen.says(text) }
            #expect(screen.place("Line 1") != nil)
            state(.idle, [lines])
            try await eventually { !self.screen.says(text) }
        }
    #endif
}

@MainActor @Observable private final class Box { var height: CGFloat = 0 }

private struct LiftedGrid: View {
    let app: AppModel
    let workspace: Workspace
    let lift: Box

    var body: some View { GridView(app: app, workspace: workspace, lift: lift.height) }
}

private struct AboveABox: View {
    let box: Box
    let session: ConversationSession

    var body: some View {
        VStack(spacing: 0) {
            MessageList(session: session, fontSize: 15)
            Color.clear.frame(height: box.height)
        }
    }
}

// MARK: Both platforms' scroll views

#if os(macOS)
    @MainActor final class ListScreen {
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [], backing: .buffered, defer: false)
        /// The first tile's list is looked at then, not the grid around it.
        var isInGrid = false

        init() {
            window.isReleasedWhenClosed = false
            // SwiftUI makes accessibility elements only once something like VoiceOver asks.
            NSApplication.shared.perform(
                Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
        }

        func show(_ view: some View) {
            window.contentView = NSHostingView(rootView: view)
            window.contentView!.layoutSubtreeIfNeeded()
        }

        /// A popover needs a window that is on screen.
        func orderBack() {
            // With room for one above and below.
            if let screen = NSScreen.main?.visibleFrame { window.setFrameOrigin(NSPoint(x: screen.minX, y: screen.midY)) }
            window.orderBack(nil)
        }
        func close() { window.close() }
        /// On the screen, as an element's `accessibilityFrame` is.
        var popover: NSRect? { window.childWindows?.first?.frame }

        func resize(width: CGFloat = 500, height: CGFloat) { window.setContentSize(NSSize(width: width, height: height)) }

        func layOut() { window.contentView!.layoutSubtreeIfNeeded() }

        /// The list keeps hidden ones for later.
        private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
            view.isHidden ? [] : [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        func view(of count: Int) -> NSView? { all(NSView.self, in: window.contentView!).first { $0.subviews.count == count } }

        /// SwiftUI's own elements have the methods of `NSAccessibilityProtocol`, but not the protocol.
        private var elements: [AnyObject] { elements(in: window) }
        private func elements(in window: NSWindow) -> [AnyObject] {
            func all(_ element: AnyObject) -> [AnyObject] {
                [element] + ((element.accessibilityChildren?() ?? []) ?? []).flatMap { all($0 as AnyObject) }
            }
            return all(window.contentView!)
        }

        var alert: NSWindow? { window.attachedSheet }
        func pressInAlert(_ label: String) -> Bool {
            guard let alert, let button = button(label, in: alert) else { return false }
            // Its answer is false though it worked.
            _ = button.accessibilityPerformPress?()
            return true
        }

        func button(_ label: String, in other: NSWindow? = nil) -> AnyObject? {
            elements(in: other ?? window).first { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label }
        }

        var menuCount: Int { elements.count { $0.accessibilityRole?() == .menuButton } }

        func works(_ button: String) -> Bool { self.button(button)?.isAccessibilityEnabled?() == true }
        func press(_ button: String) { _ = self.button(button)?.accessibilityPerformPress?() }

        func hasField(_ identifier: String) -> Bool {
            elements.contains { $0.accessibilityRole?() == .textField && $0.accessibilityIdentifier?() == identifier }
        }

        /// Whether something took it.
        func pressCommandReturn() -> Bool {
            window.performKeyEquivalent(
                with: NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        }

        var toggles: [AnyObject] { elements.filter { $0.accessibilityRole?() == .checkBox } }

        /// All that is read out, in its order.
        var spoken: [String] {
            // Typed, this fails for the elements that SwiftUI makes.
            let inOrder = Selector(("accessibilityChildrenInNavigationOrder"))
            func all(_ element: AnyObject) -> [AnyObject] {
                guard element.responds(to: inOrder) else { return [element] }
                let children = element.perform(inOrder)?.takeUnretainedValue() as? [AnyObject]
                return [element] + (children ?? []).flatMap(all)
            }
            return all(window.contentView!).flatMap { element in
                let value: (() -> Any?)? = element.accessibilityValue
                return [element.accessibilityLabel?(), value?() as? String].compactMap(\.self).filter { !$0.isEmpty }
            }
        }

        func element(saying text: String) -> AnyObject? {
            elements.first {
                let value: (() -> Any?)? = $0.accessibilityValue
                return $0.accessibilityLabel?() == text || value?() as? String == text
            }
        }

        func says(_ text: String) -> Bool { element(saying: text) != nil }

        /// Those within the list, such as the one around a long command.
        func scrollBoxes(to offset: CGFloat) {
            for box in all(NSScrollView.self, in: scrollView.documentView!) {
                box.contentView.scroll(to: NSPoint(x: 0, y: offset))
                box.reflectScrolledClipView(box.contentView)
            }
        }

        private var scrollView: NSScrollView { all(NSScrollView.self, in: window.contentView!)[isInGrid ? 1 : 0] }
        fileprivate var offset: CGFloat { scrollView.documentVisibleRect.minY }
        fileprivate var top: CGFloat { -scrollView.contentInsets.top }
        fileprivate var sideways: CGFloat { scrollView.documentVisibleRect.minX }
        var height: CGFloat { scrollView.frame.height }
        var contentHeight: CGFloat { scrollView.documentView!.frame.height }

        var allTexts: [Shown] {
            all(SelectableTextView.self, in: scrollView).map {
                let frame = $0.convert($0.bounds, to: scrollView)
                return Shown(text: $0.string, top: frame.minY, bottom: frame.maxY, right: frame.maxX)
            }
        }

        func textView(_ start: String) -> SelectableTextView? {
            all(SelectableTextView.self, in: scrollView).first { $0.string.hasPrefix(start) }
        }

        fileprivate func beginHold() {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        }

        fileprivate func endHold() {
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        }

        func move(up distance: CGFloat) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset - distance))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
        }
    }
#else
    @MainActor final class ListScreen {
        private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 500, height: 600))
        /// The first tile's list is looked at then, not the grid around it.
        var isInGrid = false

        func show(_ view: some View) {
            window.rootViewController = UIHostingController(rootView: view.ignoresSafeArea())
            window.isHidden = false
            window.layoutIfNeeded()
        }

        func follow(_ link: String) { all(SelectableTextView.self, in: window).first?.onLink?(link) }
        var hasAlert: Bool { window.rootViewController?.presentedViewController is UIAlertController }

        func resize(width: CGFloat = 500, height: CGFloat) { window.frame.size = CGSize(width: width, height: height) }

        func layOut() { window.layoutIfNeeded() }

        private func all<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> [Kind] {
            view.isHidden ? [] : [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        func view(of count: Int) -> UIView? { all(UIView.self, in: window).first { $0.subviews.count == count } }

        private var scrollView: UIScrollView { all(UIScrollView.self, in: window).filter { !($0 is UITextView) }[isInGrid ? 1 : 0] }
        fileprivate var offset: CGFloat { scrollView.contentOffset.y }
        fileprivate var top: CGFloat { -scrollView.adjustedContentInset.top }
        fileprivate var sideways: CGFloat { scrollView.contentOffset.x }
        var height: CGFloat { scrollView.frame.height }
        var contentHeight: CGFloat { scrollView.contentSize.height }

        var allTexts: [Shown] {
            all(SelectableTextView.self, in: scrollView).map {
                let frame = $0.convert($0.bounds, to: window)
                let top = frame.minY - scrollView.convert(scrollView.bounds, to: window).minY
                return Shown(text: $0.text, top: top, bottom: top + frame.height, right: frame.maxX)
            }
        }

        func textView(_ start: String) -> SelectableTextView? {
            all(SelectableTextView.self, in: scrollView).first { $0.text.hasPrefix(start) }
        }

        fileprivate func beginHold() { scrollView.delegate?.scrollViewWillBeginDragging?(scrollView) }

        fileprivate func endHold() { scrollView.delegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: false) }

        func move(up distance: CGFloat) { scrollView.contentOffset.y -= distance }
    }
#endif

struct Shown {
    let text: String
    /// From the top of the list's window.
    let top, bottom: CGFloat
    let right: CGFloat
}

extension ListScreen {
    /// What can be seen of the list.
    var texts: [Shown] { allTexts.filter { $0.bottom > 0 && $0.top < height } }

    /// Where a text that starts so is, if it is laid out.
    func place(_ start: String) -> CGFloat? { allTexts.first { $0.text.hasPrefix(start) }?.top }

    /// How far above the window's lower edge the last text ends. The height SwiftUI gives
    /// for the content is a guess, and can have an empty stretch at its end.
    var endsAbove: CGFloat { height - (allTexts.map(\.bottom).max() ?? -.infinity) }

    static let end = MessageList.margins.bottom - 1..<MessageList.margins.bottom + 6
    /// Also with the working line or a closed activity below the last text.
    static let endOrLine = end.lowerBound..<end.upperBound + 60

    /// How far the end is below what can be seen.
    var space: CGFloat { contentHeight - height - offset }

    /// - Parameter moves: What happens before the finger is lifted.
    func hold(_ moves: () async throws -> Void) async throws {
        beginHold()
        // SwiftUI hears of it only with the first movement, and a moment later.
        move(up: 0)
        try await rests()
        try await moves()
        endHold()
        try await rests()
    }

    func moveToEnd() { move(up: -space) }

    /// As a finger or a trackpad does.
    func scroll(up distance: CGFloat) async throws {
        try await hold {
            for _ in 0..<Int(distance / 60) where offset > top {
                move(up: min(60, offset - top))
                try await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    func scrollToTop() async throws {
        while offset > top { try await scroll(up: 6000) }
    }

    /// Once nothing has moved for a while.
    func rests() async throws {
        var last: [CGFloat] = [], quiet = 0
        // All lists share one main thread, which is slow in a simulator that just started.
        try await eventually(.seconds(20)) {
            let now = [self.offset, self.contentHeight, self.height]
            quiet = now == last ? quiet + 1 : 0
            last = now
            return quiet == 20
        }
        #expect(sideways == 0)
    }
}
