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

@Suite struct FollowingTests {
    @Test(arguments: [(true, false, true), (true, true, false), (false, false, false), (false, true, false)])
    func newTextKeepsTheBottomOnlyIfItWasThere(wasAtBottom: Bool, isDragging: Bool, follows: Bool) {
        #expect(AgentMonUI.follows(wasAtBottom: wasAtBottom, isDragging: isDragging) == follows)
    }
}

@MainActor @Suite final class ConversationViewTests {
    private let connection = RecordingConversation()
    private lazy var session = ConversationSession(ref: testRef, connection: connection, refresh: {})
    private let screen = Screen()

    // MARK: What the host says

    private func receive(_ message: IncomingMessage) { connection.onEvent?(.message(message)) }

    private func state(
        _ status: String = "working", items: [Item]? = nil, earlier: Bool = false, endedBecause: String = ""
    ) throws {
        let json = #"""
            {"t":"state","version":1,"agent":"claude","id":"a","folder":"/","model":"m","mode":"plan","status":"\#(status)",
            "since":0,"turns":0,"changes":0,"endedBecause":"\#(endedBecause)","models":[],"modes":[],"commands":[],"tasks":[]}
            """#
        guard case .state(let state, _, _) = try #require(IncomingMessage(json)) else { return }
        receive(.state(state, items: items, earlier: earlier))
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

    private func open(_ items: [Item], earlier: Bool = false, isPreview: Bool = false) async throws {
        session.role = .visible
        screen.show(MessageList(session: session, fontSize: 15, isPreview: isPreview).environment(InputRouter()))
        try state(items: items, earlier: earlier)
        try await screen.rests()
    }

    /// Where a text that starts so is, from the top of the window.
    private func place(_ start: String) -> CGFloat? { screen.place(start) }

    private func reading() throws -> String {
        try #require((0..<600).map { "Message \($0)." }.first { place($0).map { $0 >= 0 && $0 < 500 } ?? false })
    }

    @Test func itOpensAtTheLatest() async throws {
        try await open(messages(0..<100))
        #expect(screen.spaceBelow < 1)
        #expect(place("Message 99.") != nil)
    }

    @Test func itStaysAtTheBottomWhileTextComes() async throws {
        try await open(messages(0..<100))
        for _ in 0..<20 {
            receive(.text(id: "m99", "More words, enough of them for another line of text in here. "))
            try await screen.rests()
            #expect(screen.spaceBelow < 1)
        }
        receive(.item(Item(id: "long", kind: .text, text: String(repeating: "A line.\n", count: 200))))
        try await screen.rests()
        #expect(screen.spaceBelow < 1)
        try state("done")
        try await screen.rests()
        #expect(screen.spaceBelow < 1)
    }

    @Test func itStaysAtTheBottomWhenTheMessageBoxGrows() async throws {
        let box = Box()
        session.role = .visible
        screen.show(AboveABox(box: box, session: session).environment(InputRouter()))
        try state(items: messages(0..<100))
        for height in [100.0, 300, 0, 20, 40, 60, 0] {
            box.height = height
            try await screen.rests()
            #expect(screen.spaceBelow < 1, "\(height)")
        }
    }

    @Test func aShortConversationSitsAboveTheMessageBox() async throws {
        try await open([])
        for number in 0..<30 {
            receive(.item(message(number)))
            try await screen.rests()
            #expect(screen.spaceBelow < 1)
        }
    }

    @Test func whatIsReadStaysWhileTextComesBelow() async throws {
        try await open(messages(0..<100))
        try await screen.scroll(up: 1200)
        let reading = try reading()
        let before = place(reading)
        for number in 100..<110 {
            receive(.text(id: "m\(number - 1)", String(repeating: "More words. ", count: 30)))
            receive(.item(message(number)))
            try await screen.rests()
        }
        #expect(place(reading) == before)
        #expect(screen.spaceBelow > 1200)
    }

    @Test func reachingTheTopAsksForEachBatchOnce() async throws {
        try await open(messages(300..<400), earlier: true)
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
        try state(items: messages(300..<400), earlier: true)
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
        #expect(screen.spaceBelow < 1)
    }

    @Test func aPreviewAsksForNothing() async throws {
        try await open([message(3)], earlier: true, isPreview: true)
        #expect(asked == [])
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
        try state(items: [step("s0", "zero"), step("s1", "one"), step("s2", "two")] + messages(0..<100))
        try await screen.rests()
        try await screen.scrollToTop()
        #expect(place("zero") != nil)
        try await open([step("s0", "zero"), step("s2", "two")])
        #expect(place("zero") != nil)
    }

    // MARK: The end of the list

    @Test func theWorkingLineNamesTheRunningStep() throws {
        func line(_ status: String, _ items: [Item]) throws -> String? {
            try state(status, items: items)
            return MessageList(session: session, fontSize: 15).working
        }
        session.role = .visible
        let running = [step("a"), step("b", "go test ./...", .running)]
        #expect(try line("working", running) == "Running go test ./...")
        #expect(try line("working", running + [message(1)]) == "Running go test ./...")
        #expect(try line("working", [step("a")]) == "Working")
        #expect(try line("working", []) == "Working")
        for status in ["waiting", "done", "idle", "ended"] { #expect(try line(status, running) == nil) }
    }

    @Test func anEndSaysWhyOnceAndOffersToStartAgain() throws {
        func reason() -> String? { MessageList(session: session, fontSize: 15).reason }
        session.role = .visible
        let notice = Item(id: "n", kind: .notice, text: "Claude ended: out of memory", offer: .restart)
        try state("ended", items: [message(1), notice], endedBecause: "out of memory")
        #expect(reason() == nil)
        try state("ended", endedBecause: "claude was not found")
        #expect(reason() == "claude was not found")
        try state("idle")
        #expect(reason() == nil)
    }

    // MARK: Size

    @Test func aTileHasRoomForEightLines() async throws {
        for size in [11.0, 15, 24] {
            let lines = Item(id: "l", kind: .text, text: (1...8).map { "Line \($0)" }.joined(separator: "\n"))
            screen.resize(height: ConversationView.minHeight(fontSize: size) - Composer.minHeight)
            session.role = .visible
            screen.show(MessageList(session: session, fontSize: size).environment(InputRouter()))
            try state("done", items: [lines])
            try await screen.rests()
            #expect((0..<10).contains(screen.height - screen.contentHeight), "\(size): \(screen.contentHeight) in \(screen.height)")
        }
    }
}

@MainActor @Observable private final class Box { var height: CGFloat = 0 }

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
    @MainActor private final class Screen {
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [], backing: .buffered, defer: false)

        init() { window.isReleasedWhenClosed = false }

        func show(_ view: some View) {
            window.contentView = NSHostingView(rootView: view)
            window.contentView!.layoutSubtreeIfNeeded()
        }

        func resize(height: CGFloat) { window.setContentSize(NSSize(width: 500, height: height)) }

        private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
            [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        private var scrollView: NSScrollView { all(NSScrollView.self, in: window.contentView!)[0] }
        fileprivate var offset: CGFloat { scrollView.documentVisibleRect.minY }
        fileprivate var sideways: CGFloat { scrollView.documentVisibleRect.minX }
        var height: CGFloat { scrollView.frame.height }
        var contentHeight: CGFloat { scrollView.documentView!.frame.height }

        func place(_ start: String) -> CGFloat? {
            all(SelectableTextView.self, in: window.contentView!).first { $0.string.hasPrefix(start) }
                .map { height - $0.convert($0.bounds, to: nil).maxY }
        }

        /// As a trackpad does.
        func scroll(up distance: CGFloat) async throws {
            let center = NotificationCenter.default
            let scrollView = scrollView
            center.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
            for _ in 0..<Int(distance / 60) where offset > 0 {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, offset - 60)))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                center.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
                try await Task.sleep(for: .milliseconds(1))
            }
            center.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
            try await rests()
        }
    }
#else
    @MainActor private final class Screen {
        private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 500, height: 600))

        func show(_ view: some View) {
            window.rootViewController = UIHostingController(rootView: view.ignoresSafeArea())
            window.isHidden = false
            window.layoutIfNeeded()
        }

        func resize(height: CGFloat) { window.frame.size.height = height }

        private func all<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> [Kind] {
            [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        private var scrollView: UIScrollView { all(UIScrollView.self, in: window).first { !($0 is UITextView) }! }
        fileprivate var offset: CGFloat { scrollView.contentOffset.y }
        fileprivate var sideways: CGFloat { scrollView.contentOffset.x }
        var height: CGFloat { scrollView.frame.height }
        var contentHeight: CGFloat { scrollView.contentSize.height }

        func place(_ start: String) -> CGFloat? {
            all(SelectableTextView.self, in: window).first { $0.text.hasPrefix(start) }
                .map { $0.convert($0.bounds, to: window).minY }
        }

        /// As a finger does.
        func scroll(up distance: CGFloat) async throws {
            let scrollView = scrollView
            scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
            for _ in 0..<Int(distance / 60) where offset > 0 {
                scrollView.contentOffset.y = max(0, offset - 60)
                try await Task.sleep(for: .milliseconds(1))
            }
            scrollView.delegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: false)
            try await rests()
        }
    }
#endif

extension Screen {
    var spaceBelow: CGFloat { contentHeight - offset - height }

    func scrollToTop() async throws {
        while offset > 0 { try await scroll(up: 6000) }
    }

    /// Once nothing has moved for a while.
    func rests() async throws {
        var last: [CGFloat] = [], quiet = 0
        try await eventually {
            let now = [self.offset, self.contentHeight, self.height]
            quiet = now == last ? quiet + 1 : 0
            last = now
            return quiet == 20
        }
        #expect(sideways == 0)
    }
}
