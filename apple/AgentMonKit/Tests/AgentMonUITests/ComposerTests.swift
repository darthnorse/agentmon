import Foundation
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

@MainActor @Suite final class ComposerTests {
    private let app = AppModel(settings: newSettings())
    private let panes: OpenPanes
    private var workspace: Workspace { panes.workspace }
    private let screen = Screen()
    private let router = InputRouter()
    private let one = PaneRef(serverID: "s1", target: "default", paneID: "%1")
    private let two = PaneRef(serverID: "s1", target: "default", paneID: "%2")

    init() throws {
        panes = try OpenPanes(conversations: [one, two], settings: app.settings)
        router.serve(workspace)
        for ref in [one, two] { report(.idle, ref) }
    }

    private func report(
        _ status: ConversationState.Status, _ ref: PaneRef, mode: String = "Plans only", commands: [String] = []
    ) {
        panes.conversations[ref]?.say(
            conversationState(
                status, models: [.init(id: "m", name: "Opus", detail: "")],
                modes: [.init(id: "plan", name: mode, unsafe: false)],
                commands: commands.map { .init(name: $0, detail: "", hint: "") }))
    }

    private func sent(_ ref: PaneRef) -> [String?] {
        panes.conversations[ref]!.sent.map { $0.t == .send ? $0.text : $0.t.rawValue }
    }

    /// The host has the last message sent, which it lists as unread at first.
    private func confirm(_ ref: PaneRef) throws {
        let sent = try #require(panes.conversations[ref]?.sent.last)
        let item = Item(id: try #require(sent.id), kind: .user, text: sent.text ?? "", unread: true)
        panes.conversations[ref]?.onEvent?(.message(.item(item)))
    }

    private func refuse(_ ref: PaneRef) throws {
        let id = try #require(panes.conversations[ref]?.sent.last?.id)
        panes.conversations[ref]?.onEvent?(.message(.refused(id: id, reason: "No.")))
    }

    private func host(_ ref: PaneRef) -> ComposerHost { ComposerHost.host(for: workspace.conversation(for: ref)!) }
    private func box(_ ref: PaneRef) -> MessageTextView { host(ref).textView }
    private func draft(_ ref: PaneRef) -> String { workspace.drafts[ref]?.text ?? "" }

    private func composer(_ ref: PaneRef) -> Composer { Composer(app: app, workspace: workspace, session: workspace.conversation(for: ref)!) }

    /// Both windows, one above the other.
    private func showGrid() {
        screen.show(VStack { composer(one).id(one); composer(two).id(two) }.environment(router))
    }

    // MARK: Keys

    @Test func returnSends() {
        showGrid()
        box(one).type("look")
        box(one).press("\r")
        #expect(sent(one) == ["look"])
        #expect(sent(two) == [])
        #expect(box(one).text == "look", "until the host has it")
    }

    @Test func returnAddsALineWithShiftOrOnTheScreen() {
        showGrid()
        box(one).type("a")
        #if os(macOS)
            box(one).press("\r", [.shift])
            #expect(draft(one) == "a\n")
        #else
            #expect(box(one).pass("\r", .shift), "left to the text view")
        #endif
        box(one).type("\n")
        #expect(draft(one).last == "\n")
        #expect(sent(one) == [])
    }

    @Test func commandReturnNeitherSendsNorAddsALine() {
        showGrid()
        box(one).type("a")
        #if os(macOS)
            box(one).press("\r", [.command], keyCode: 36)
        #else
            #expect(box(one).pass("\r", .command), "left to the system")
        #endif
        #expect(draft(one) == "a")
        #expect(sent(one) == [])
    }

    @Test func returnWhileAWordIsComposedOnlyFinishesIt() {
        showGrid()
        box(one).compose("かな")
        #expect(box(one).isComposing)
        box(one).press("\r")
        #expect(sent(one) == [])
        #expect(draft(one) == "かな")
        box(one).finishComposing()
        box(one).press("\r")
        #expect(sent(one) == ["かな"])
    }

    @Test func optionAndADigitTypeWhatTheKeyboardSays() {
        showGrid()
        workspace.activate(two)
        #if os(macOS)
            box(two).press("@", [.option], keyCode: 19)
            #expect(draft(two) == "@")
        #else
            #expect(box(two).pass("2", .alternate, .keyboard2), "left to the text view")
        #endif
        #expect(workspace.active == two)
    }

    @Test func escapeStopsOnlyAnAgentThatWorks() {
        showGrid()
        box(one).type("half")
        box(one).press("\u{1b}")
        report(.waiting, one)
        panes.conversations[one]?.onEvent?(.message(.item(request("r"))))
        box(one).press("\u{1b}")
        #expect(sent(one) == [])
        report(.working, one)
        box(one).press("\u{1b}")
        #expect(sent(one) == ["stop"])
        #expect(sent(two) == [])
        #expect(draft(one) == "half")
    }

    private func request(_ id: String, outcome: String? = nil) -> Item {
        Item(id: id, kind: .request, request: .init(ask: .command, title: "", outcome: outcome))
    }

    @Test func whatWaitsWithoutARequestCanBeStopped() {
        showGrid()
        report(.waiting, one)
        #expect(composer(one).stops && composer(one).canPress)
        composer(one).press(router)
        box(one).type("half")
        #expect(!composer(one).stops)
        box(one).press("\u{1b}")
        #expect(sent(one) == ["stop", "stop"])
        panes.conversations[one]?.onEvent?(.message(.item(request("r"))))
        box(one).press("\u{1b}")
        #expect(sent(one) == ["stop", "stop"])
    }

    #if os(macOS)
        @Test func commandPeriodStopsUnlessAWordIsBeingComposed() {
            showGrid()
            report(.working, one)
            let keys = HardwareKeys(router: router)
            let event = MessageTextView.event(".", [.command])
            box(one).compose("かな")
            #expect(!keys.take(event, for: box(one)))
            #expect(sent(one) == [])
            box(one).finishComposing()
            #expect(keys.take(event, for: box(one)))
            #expect(sent(one) == ["stop"])
        }
    #endif

    // MARK: Commands

    private func showCommands(_ status: ConversationState.Status = .idle) {
        for ref in [one, two] { report(status, ref, commands: ["compact", "review-pr", "review"]) }
        showGrid()
    }

    private func offered(_ ref: PaneRef) -> [String] {
        CommandChoices(workspace: workspace, ref: ref).commands.map(\.name)
    }

    @Test(arguments: ["\r", "\t"])
    func returnAndTabWriteTheSelectedCommand(key: String) {
        showCommands()
        box(one).type("/")
        #expect(offered(one) == ["compact", "review-pr", "review"])
        #expect(offered(two) == [])
        for (pressed, name) in [(up, "compact"), (down, "review-pr"), (down, "review"), (down, "review"), (up, "review-pr")] {
            box(one).press(pressed)
            #expect(CommandChoices(workspace: workspace, ref: one).selected?.name == name)
        }
        box(one).press(key)
        #expect(box(one).text == "/review-pr ")
        box(one).type("12")
        #expect(draft(one) == "/review-pr 12")
        #expect(offered(one) == [])
        #expect(sent(one) == [])
        box(one).press("\r")
        #expect(sent(one) == ["/review-pr 12"])
        #expect(draft(two) == "" && sent(two) == [])
    }

    @Test func aNameInFullIsSentUnlessAnotherWasSelected() throws {
        showCommands()
        box(one).type("/review")
        #expect(offered(one) == ["review", "review-pr"])
        box(one).press("\r")
        #expect(sent(one) == ["/review"])
        try confirm(one)
        host(one).sync()
        box(one).type("/review")
        box(one).press(down)
        box(one).press("\r")
        #expect(draft(one) == "/review-pr ")
        #expect(sent(one) == ["/review"])
        box(two).type("/compact")
        workspace.activate(two)
        box(two).press("\t")
        #expect(draft(two) == "/compact ")
        #expect(sent(two) == [])
    }

    @Test func theFirstIsSelectedAgainAfterMoreIsTyped() {
        showCommands()
        box(one).type("/")
        box(one).press(down)
        box(one).press(down)
        box(one).type("r")
        box(one).press("\r")
        #expect(draft(one) == "/review-pr ")
    }

    /// What was chosen or closed is of no account in a later message.
    @Test func eachMessageBeginsWithAFreshList() throws {
        showCommands()
        box(one).type("/review")
        box(one).press(down)
        box(one).press("\r")
        box(one).press("\r")
        #expect(sent(one) == ["/review-pr "])
        try confirm(one)
        host(one).sync()
        box(one).type("/")
        #expect(CommandChoices(workspace: workspace, ref: one).selected?.name == "compact")
        box(one).type("review")
        box(one).press("\r")
        #expect(sent(one) == ["/review-pr ", "/review"])
        try confirm(one)
        host(one).sync()

        box(one).type("/")
        box(one).press("\u{1b}")
        #expect(offered(one) == [])
        box(one).takeBack()
        #expect(draft(one) == "")
        box(one).type("/")
        #expect(offered(one).count == 3)
        box(one).press(down)
        box(one).takeBack()
        box(one).type("/")
        #expect(CommandChoices(workspace: workspace, ref: one).selected?.name == "compact")
    }

    @Test func theSelectedCommandStaysWhenOthersComeBeforeIt() {
        showCommands()
        box(one).type("/")
        box(one).press(down)
        report(.idle, one, commands: ["agents", "clear", "compact", "review-pr", "review"])
        box(one).press("\r")
        #expect(draft(one) == "/review-pr ")
    }

    @Test func noCommandsWhileTheMessageIsOnItsWay() {
        showCommands(.working)
        box(one).type("/compact")
        box(one).press("\r")
        #expect(offered(one) == [])
        box(one).press("\u{1b}")
        #expect(sent(one) == ["/compact", "stop"])
        panes.conversations[one]?.onEvent?(.dropped)
        #expect(offered(one) == ["compact"], "it was not sent")
    }

    @Test func whatReturnWritesIsInSightAfterEachLetter() async throws {
        report(.idle, one, commands: (0..<20).map { "command\($0)" })
        workspace.drafts[one] = Draft(text: "/")
        screen.show(CommandList(choices: CommandChoices(workspace: workspace, ref: one)))
        try await eventually { screen.listOffset == 0 }
        screen.listOffset = 400
        try await eventually { screen.listOffset == 400 }
        workspace.drafts[one]?.text = "/c"
        try await eventually { screen.listOffset == 0 }
    }

    @Test func escapeClosesTheListBeforeItStopsTheAgent() {
        showCommands(.working)
        box(one).type("/re")
        box(one).press("\u{1b}")
        #expect(offered(one) == [])
        #expect(sent(one) == [])
        box(one).press("\u{1b}")
        #expect(sent(one) == ["stop"])
        box(one).type("v")
        #expect(offered(one) == ["review-pr", "review"])
        box(one).press("\u{1b}")
        box(one).press("\r")
        #expect(sent(one) == ["stop", "/rev"])
    }

    @Test func theCursorIsBehindTheCommand() {
        showCommands()
        box(one).type("/co")
        box(one).selection = NSRange(location: 1, length: 0)
        box(one).press("\r")
        #expect(box(one).selection == NSRange(location: 9, length: 0))
        box(one).takeBack()
        #expect(box(one).text == "/compact ")
        #expect(draft(one) == "/compact ")
    }

    @Test func aCommandCanBeTappedWhileAWordIsComposed() throws {
        showCommands()
        box(one).type("/")
        box(one).compose("co")
        let choices = CommandChoices(workspace: workspace, ref: one)
        choices.choose(try #require(choices.commands.first))
        #expect(!box(one).isComposing)
        #expect(box(one).text == "/compact ")
        #expect(draft(one) == "/compact ")
    }

    @Test func onlyTheActiveWindowOffersCommands() {
        showCommands()
        box(one).type("/")
        workspace.activate(two)
        #expect(offered(one) == [])
        workspace.activate(one)
        #expect(offered(one).count == 3)
    }

    /// The list would cover the request, which Cmd+Return allows.
    @Test func noCommandsWhileARequestWaits() {
        showCommands(.waiting)
        box(one).type("/re")
        #expect(offered(one).count == 2)
        let request = Item.Request(ask: .command, title: "Run", choices: [.init(id: "allow", label: "Allow", detail: "")])
        var item = Item(id: "r", kind: .request, request: request)
        panes.conversations[one]?.onEvent?(.message(.item(item)))
        #expect(offered(one) == [])
        item.request?.outcome = "allow"
        panes.conversations[one]?.onEvent?(.message(.item(item)))
        #expect(offered(one).count == 2)
    }

    @Test func withoutAListTheArrowsMoveTheCursorAndTabIsTyped() {
        showCommands()
        box(one).type("/none")
        #if os(macOS)
            box(one).press(up)
            #expect(box(one).selection == NSRange(location: 0, length: 0))
            box(one).press("\t")
            #expect(draft(one) == "\t/none")
        #else
            for key in [ListKey.up, .down, .tab] { #expect(!box(one).actions.onListKey(key)) }
        #endif
    }

    // MARK: The button

    @Test func theButtonStopsWhileAnAgentWorksAndNothingIsWritten() throws {
        showGrid()
        #expect(!composer(one).stops)
        #expect(!composer(one).canPress, "nothing to send")
        report(.working, one)
        #expect(composer(one).stops)
        box(one).type("and then")
        #expect(!composer(one).stops)
        composer(one).press(router)
        #expect(sent(one) == ["and then"])
        #expect(!composer(one).canPress, "still sending")
        try confirm(one)
        #expect(composer(one).stops)
        composer(one).press(router)
        #expect(sent(one) == ["and then", "stop"])
        panes.conversations[one]?.onEvent?(.dropped)
        #expect(!composer(one).canPress, "not connected")
        #expect(sent(two) == [])
    }

    #if os(macOS)
        /// The host can have taken the message between the two clicks.
        @Test func aDoubleClickOnSendDoesNotStop() async throws {
            let screen = ListScreen(), stop = "Stop \(app.name(of: one))"
            report(.working, one)
            workspace.drafts[one] = Draft(text: "look")
            screen.show(composer(one).environment(router))
            screen.press("Send to \(app.name(of: one))")
            #expect(sent(one) == ["look"])
            try confirm(one)
            screen.layOut()
            #expect(screen.button(stop) != nil)
            screen.press(stop)
            #expect(sent(one) == ["look"])
            try await eventually { screen.works(stop) }
            screen.press(stop)
            #expect(sent(one) == ["look", "stop"])
        }
    #endif

    @Test func aBlankMessageIsNotSent() {
        showGrid()
        box(one).type(" \n ")
        #expect(!composer(one).canPress)
        box(one).press("\r")
        #expect(sent(one) == [])
        #expect(draft(one) == " \n ")
    }

    @Test func theButtonSendsAWordStillBeingComposed() throws {
        showGrid()
        box(one).compose("かな")
        composer(one).press(router)
        #expect(sent(one) == ["かな"])
        try confirm(one)
        host(one).sync()
        #expect(box(one).text == "")
        #expect(draft(one) == "")
    }

    @Test func aNoteSaysWhyNothingWasSent() throws {
        showGrid()
        box(one).type("look")
        #expect(composer(one).note == nil)
        workspace.sendDraft(one)
        try refuse(one)
        #expect(composer(one).note == "No.")
        panes.conversations[one]?.onEvent?(.dropped)
        #expect(composer(one).note == "Not connected")
        #expect(composer(two).note == nil)
    }

    // MARK: Whose text it is

    @Test func eachBoxHasItsOwnDraft() {
        showGrid()
        box(one).type("for one")
        box(two).type("for two")
        #expect(draft(one) == "for one")
        #expect(draft(two) == "for two")
        workspace.activate(two)
        box(one).type("!")
        #expect(draft(one) == "for one!")
        box(one).press("\r")
        #expect(sent(one) == ["for one!"])
        #expect(sent(two) == [])
    }

    @Test func aFileOfAnotherWindowChangesNothingHere() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let file = IncomingFile(data: Data("x".utf8), name: "a.txt")
        workspace.drafts[one] = Draft(text: "look")
        workspace.drafts[two] = Draft(text: "here")
        workspace.drafts[one]?.attachments = [
            Attachment(file) { _, _ in
                for await _ in gate.stream { break }
                return "/up/a.txt"
            }
        ]
        #expect(!workspace.canSend(one), "still uploading")
        #expect(workspace.canSend(two))
        workspace.sendDraft(two)
        #expect(!workspace.canSend(two))
        gate.continuation.yield()
        try await eventually { workspace.canSend(one) }
        #expect(!workspace.canSend(two), "still sending")
        #expect(draft(two) == "here")
        #expect(sent(one) == [])
    }

    @Test func nothingIsSentWhileTheWindowIsBeingSwitched() throws {
        let session = try #require(workspace.conversation(for: one))
        func show(isSwitching: Bool) {
            screen.show(
                Composer(app: app, workspace: workspace, session: session, isSwitching: isSwitching).environment(router))
        }
        show(isSwitching: true)
        box(one).type("look")
        box(one).press("\r")
        let composer = Composer(app: app, workspace: workspace, session: session, isSwitching: true)
        #expect(!composer.canPress)
        composer.press(router)
        #expect(sent(one) == [])
        #expect(draft(one) == "look")
        show(isSwitching: false)
        box(one).press("\r")
        #expect(sent(one) == ["look"])
    }

    @Test func sendingWaitsWhileNotConnectedAndTypingDoesNot() {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        #expect(!workspace.canSend(one), "sending")
        box(one).type(" more")
        #expect(draft(one) == "look more")
        box(one).press("\r")
        #expect(sent(one) == ["look"])
        panes.conversations[one]?.onEvent?(.dropped)
        #expect(!workspace.canSend(one), "not connected")
        report(.idle, one)
        #expect(workspace.canSend(one))
    }

    #if os(macOS)
        @Test func aBoxThatTakesTheKeyboardSelectsItsWindow() {
            showGrid()
            #expect(workspace.active == one)
            host(two).focus()
            #expect(workspace.active == two)
        }
    #endif

    // MARK: A draft that changes elsewhere

    @Test func whatWasSentLeavesWhileMoreIsTyped() throws {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        box(one).type(" and then")
        box(one).selection = NSRange(location: 8, length: 0)
        try confirm(one)
        host(one).sync()
        #expect(box(one).text == " and then")
        #expect(box(one).selection == NSRange(location: 4, length: 0))
        #expect(box(two).text == "")
        box(one).type("X")
        #expect(draft(one) == " andX then")
    }

    /// The view is only told once SwiftUI has drawn again.
    @Test(arguments: ["n", "k"])
    func aKeyBeforeTheBoxIsDrawnAgainDoesNotBringItBack(key: String) throws {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        try confirm(one)
        box(one).type(key)
        #expect(draft(one) == key)
        #expect(box(one).text == key)
        #expect(box(one).selection == NSRange(location: 1, length: 0))
    }

    @Test func aWordBeingComposedIsLeftAlone() throws {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        box(one).type(" ")
        box(one).compose("か")
        try confirm(one)
        host(one).sync()
        #expect(box(one).isComposing)
        #expect(box(one).text == "look か")
        #expect(draft(one) == " か")
        box(one).compose("かな")
        #expect(box(one).text == "look かな")
        #expect(draft(one) == " かな")
        box(one).finishComposing()
        #expect(box(one).text == " かな")
        #expect(draft(one) == " かな")
        #expect(box(one).selection == NSRange(location: 3, length: 0))
    }

    @Test func aRefusedMessageComesBackInFront() throws {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        try confirm(one)
        host(one).sync()
        #expect(box(one).text == "")
        box(one).type("next")
        box(one).selection = NSRange(location: 2, length: 1)
        try refuse(one)
        host(one).sync()
        #expect(box(one).text == "look\nnext")
        #expect(box(one).selection == NSRange(location: 7, length: 1))
        #expect(workspace.conversation(for: one)?.refusal?.reason == "No.")
        #expect(draft(two) == "")
    }

    @Test func theCursorIsBehindAMessageThatComesBackToAnEmptyBox() throws {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        try confirm(one)
        host(one).sync()
        try refuse(one)
        host(one).sync()
        #expect(box(one).text == "look")
        #expect(box(one).selection == NSRange(location: 4, length: 0))
    }

    @Test func undoDoesNotReachBackPastSuchAChange() throws {
        showGrid()
        box(one).type("look")
        workspace.sendDraft(one)
        box(one).type(" more")
        try confirm(one)
        host(one).sync()
        box(one).takeBack()
        #expect(draft(one) == " more")
        #expect(box(one).text == " more")
    }

    @Test func undoReachesOnlyItsOwnBox() {
        showGrid()
        box(one).type("for one")
        box(two).type("for two")
        box(one).takeBack()
        #expect(draft(one) == "")
        #expect(box(two).text == "for two")
        box(one).takeBack()
        #expect(draft(two) == "for two")
    }

    // MARK: Moving between layouts

    private func show(width: CGFloat) {
        screen.show(composer(one).frame(width: width).environment(router))
    }

    @Test(arguments: ["Asks first", "Works in this folder"])
    func theTextGetsItsOwnRowWhereItIsNarrow(mode: String) {
        report(.idle, one, mode: mode)
        var rows: [Bool] = []
        for width in stride(from: 220, through: 600, by: 10) as StrideThrough<CGFloat> {
            show(width: width)
            let text = box(one).bounds.width
            #expect(text >= 120, "\(width)")
            let isApart = text > width - 60
            if rows.last != isApart { rows.append(isApart) }
        }
        #expect(rows == [true, false])
    }

    /// Beside the text, which would else be a row further up.
    @Test func modelAndEffortFitBesideTheTextOnAnIPhone() {
        var state = conversationState(
            models: [.init(id: "m", name: "Opus", detail: "")], modes: [.init(id: "plan", name: "Works in this folder", unsafe: false)])
        state.effort = "xhigh"
        panes.conversations[one]?.say(state)
        show(width: 402)
        let text = box(one).bounds.width
        #expect(text < 300)
        state.effort = nil
        panes.conversations[one]?.say(state)
        show(width: 402)
        #expect(box(one).bounds.width > text + 40, "only the model")
    }

    @Test func typingDoesNotChangeTheRows() {
        for width in [235, 420] as [CGFloat] {
            show(width: width)
            let before = box(one).bounds.width
            for text in ["a", " few more words that need a second line", "\n\n\n\n\n\n\n"] {
                box(one).type(text)
                show(width: width)
                #expect(box(one).bounds.width == before)
            }
        }
    }

    @Test func theBoxStaysWhenItsRowsChange() async throws {
        let layout = Layout()
        screen.show(Resized(layout: layout, content: composer(one)).environment(router))
        let view = box(one)
        view.compose("かな")
        host(one).focus()
        let hadKeyboard = host(one).isFocused
        for width in [235, 500, 235] as [CGFloat] {
            layout.width = width
            try await eventually { (view.bounds.width > width - 60) == (width == 235) }
            #expect(box(one) === view && screen.contains(view))
            #expect(view.isComposing && host(one).isFocused == hadKeyboard)
            #expect(draft(one) == "かな")
        }
    }

    @Test func aClosedConversationIsReleasedWithItsBox() async throws {
        weak var session: ConversationSession?
        weak var kept: ComposerHost?
        weak var view: MessageTextView?
        showGrid()
        box(one).type("half")
        session = workspace.conversation(for: one)
        kept = host(one)
        view = box(one)
        workspace.close(one)
        screen.show(composer(two).environment(router))
        try await eventually { session == nil && kept == nil && view == nil }
    }

    @Test func theBoxMovesWithItsWindow() async throws {
        let layout = Layout()
        screen.show(Moving(layout: layout, app: app, workspace: workspace, refs: [one, two]).environment(router))
        let view = box(one)
        view.type("some words")
        view.selection = NSRange(location: 4, length: 0)
        host(one).focus()
        let hadKeyboard = host(one).isFocused
        #if os(macOS)
            #expect(hadKeyboard)
        #endif
        for isFocus in [true, false] {
            layout.isFocus = isFocus
            try await eventually { screen.contains(box(two)) != isFocus }
            try await eventually { host(one).isFocused == hadKeyboard }
            #expect(box(one) === view)
            #expect(screen.contains(view))
            #expect(view.text == "some words")
            #expect(view.selection == NSRange(location: 4, length: 0))
        }
        view.takeBack()
        #expect(view.text == "")
        #expect(draft(one) == "")
    }

    #if os(macOS)
        // MARK: Pasting and dropping

        @Test func aPastedFileIsAttachedHereAndTextIsTyped() {
            showGrid()
            let board = NSPasteboard(name: .init(UUID().uuidString))
            defer { board.releaseGlobally() }
            board.clearContents()
            board.setString("https://a.example “b”", forType: .string)
            #expect(box(one).readSelection(from: board))
            #expect(draft(one) == "https://a.example “b”")
            board.clearContents()
            board.writeObjects([URL(filePath: "/tmp/a.txt") as NSURL])
            #expect(box(one).readSelection(from: board))
            #expect(draft(one) == "https://a.example “b”")
            #expect(workspace.drafts[one]?.attachments.map(\.name) == ["a.txt"])
            #expect(workspace.drafts[two] == nil)
        }
    #endif

    // MARK: Look

    #if os(iOS)
        @Test func commandsAndCodeAreTypedAsTheyAre() {
            #expect(box(one).smartQuotesType == .no)
            #expect(box(one).smartDashesType == .no)
        }

        @Test func itHasNoKeyRow() {
            showGrid()
            #expect(box(one).inputAccessoryView == nil)
        }
    #endif

    @Test func itGrowsFromOneLineToSix() {
        showGrid()
        func height() -> CGFloat { box(one).size(ProposedViewSize(width: 300, height: nil))!.height }
        #expect(height() == 44)
        var heights = [height()]
        for _ in 2...7 {
            box(one).type("\n")
            heights.append(height())
        }
        #expect(heights[1] > 55 && heights[1] < 70)
        #expect(zip(heights, heights.dropFirst()).prefix(5).allSatisfy { $0 < $1 })
        #expect(heights[6] == heights[5])
        box(two).type(String(repeating: "word ", count: 20))
        let wide = box(two).size(ProposedViewSize(width: 700, height: nil))!.height
        let narrow = box(two).size(ProposedViewSize(width: 250, height: nil))!.height
        #expect(narrow > wide)
    }

    @Test func theLabelSaysWhatItIsFor() {
        showGrid()
        #expect(box(one).label == "Message session")
        report(.waiting, one)
        showGrid()
        #expect(box(one).label == "Or tell session what to do")
        #expect(box(two).label == "Message session")
        panes.conversations[one]?.onEvent?(.dropped)
        showGrid()
        #expect(box(one).label == "Message session")
    }
}

@Suite struct TextChangeTests {
    @Test(arguments: [
        ("look and more", " and more"), ("", "look"), ("next", "look\nnext"), ("a b", "a b"), ("👍🏽 ok", " ok"),
        ("👩‍👩‍👧", "👩‍👩‍👦"), ("ha ha ", "ha "), ("aaa", "a"), ("e\u{301}", "e"),
    ])
    func itLeadsFromOneToTheOther(old: String, new: String) {
        for startFirst in [false, true] {
            let change = TextChange(from: old, to: new, startFirst: startFirst)
            #expect(Array(change.applied(to: old).utf8) == Array(new.utf8))
        }
    }

    @Test func bothOfTwoChangesAreKeptUnlessTheyOverlap() {
        func both(_ base: String, _ mine: String, _ theirs: String) -> String? {
            TextChange(from: base, to: theirs).after(TextChange(from: base, to: mine, startFirst: true))?.applied(to: mine)
        }
        #expect(both("look now", "look now!", " now") == " now!")
        #expect(both("first look", "my first look", "first ") == "my first ")
        #expect(both("next", "nexte", "look\nnext") == "look\nnexte")
        #expect(both("look", "look", "") == "")
        #expect(both("look", "lookk", "") == "k")
        #expect(both("look", "lo ok", "") == nil)
    }
}

// MARK: Both platforms' views

private let up = "\u{F700}", down = "\u{F701}"

@MainActor @Observable private final class Layout {
    var isFocus = false
    var width: CGFloat = 500
}

private struct Resized<Content: View>: View {
    let layout: Layout
    let content: Content

    var body: some View { content.frame(width: layout.width) }
}

/// As the grid and the focus layout show the same windows in other places.
private struct Moving: View {
    let layout: Layout
    let app: AppModel
    let workspace: Workspace
    let refs: [PaneRef]

    private func composer(_ ref: PaneRef) -> Composer {
        Composer(app: app, workspace: workspace, session: workspace.conversation(for: ref)!)
    }

    var body: some View {
        if layout.isFocus {
            HStack { composer(refs[0]) }
        } else {
            VStack { ForEach(refs, id: \.self) { composer($0) } }
        }
    }
}

#if os(macOS)
    @MainActor private final class Screen {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [], backing: .buffered, defer: true)

        init() { window.isReleasedWhenClosed = false }

        func show(_ view: some View) {
            window.contentView = NSHostingView(rootView: view)
            window.contentView!.layoutSubtreeIfNeeded()
        }

        func contains(_ view: NSView) -> Bool { view.isDescendant(of: window.contentView!) }

        private func scrollView(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
        }

        /// Of the only list on screen.
        var listOffset: CGFloat {
            get { scrollView(in: window.contentView!)?.documentVisibleRect.minY ?? -1 }
            set {
                guard let list = scrollView(in: window.contentView!) else { return }
                list.contentView.scroll(to: NSPoint(x: 0, y: newValue))
                list.reflectScrolledClipView(list.contentView)
            }
        }
    }

    extension MessageTextView {
        fileprivate func type(_ text: String) {
            insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        fileprivate func compose(_ text: String) {
            setMarkedText(
                text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        /// As Undo in the menu does.
        fileprivate func takeBack() {
            let item = NSMenuItem(title: "Undo", action: #selector(undo), keyEquivalent: "")
            if validateUserInterfaceItem(item) { _ = tryToPerform(item.action!, with: item) }
        }

        fileprivate func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0) {
            keyDown(with: Self.event(key, modifiers, keyCode: keyCode))
        }

        fileprivate static func event(_ key: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 0) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)!
        }

        fileprivate var selection: NSRange {
            get { selectedRange() }
            set { setSelectedRange(newValue) }
        }

        fileprivate var label: String? { accessibilityLabel() }
    }
#else
    @MainActor private final class Screen {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 500))

        func show(_ view: some View) {
            window.rootViewController = UIHostingController(rootView: view)
            window.isHidden = false
            window.layoutIfNeeded()
        }

        func contains(_ view: UIView) -> Bool { view.isDescendant(of: window) }

        private func scrollView(in view: UIView) -> UIScrollView? {
            view as? UIScrollView ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
        }

        /// Of the only list on screen.
        var listOffset: CGFloat {
            get { scrollView(in: window)?.contentOffset.y ?? -1 }
            set { scrollView(in: window)?.contentOffset.y = newValue }
        }
    }

    private final class Key: UIKey {
        private let (key, modifiers, code): (String, UIKeyModifierFlags, UIKeyboardHIDUsage)

        init(_ key: String, _ modifiers: UIKeyModifierFlags, _ code: UIKeyboardHIDUsage) {
            (self.key, self.modifiers, self.code) = (key, modifiers, code)
            super.init()
        }

        required init?(coder: NSCoder) { nil }
        override var characters: String { key }
        override var charactersIgnoringModifiers: String { key }
        override var modifierFlags: UIKeyModifierFlags { modifiers }
        override var keyCode: UIKeyboardHIDUsage { code }
    }

    private final class Press: UIPress {
        private let pressed: Key
        init(_ key: Key) { pressed = key }
        override var key: UIKey? { pressed }
    }

    extension MessageTextView {
        /// Whether a key is left to the system.
        fileprivate func pass(
            _ key: String, _ modifiers: UIKeyModifierFlags, _ code: UIKeyboardHIDUsage = .keyboardReturnOrEnter
        ) -> Bool {
            var isTaken = false
            (actions.onSend, actions.onEscape) = ({ isTaken = true }, { isTaken = true })
            pressesBegan([Press(Key(key, modifiers, code))], with: nil)
            return !isTaken
        }

        fileprivate func type(_ text: String) { insertText(text) }

        fileprivate func compose(_ text: String) {
            setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        }

        fileprivate func takeBack() { undoManager?.undo() }

        fileprivate func press(_ key: String) {
            let codes: [String: UIKeyboardHIDUsage] = [
                "\r": .keyboardReturnOrEnter, "\u{1b}": .keyboardEscape, "\t": .keyboardTab,
                up: .keyboardUpArrow, down: .keyboardDownArrow,
            ]
            let code = codes[key]!
            pressesBegan([Press(Key(key, [], code))], with: nil)
        }

        fileprivate var selection: NSRange {
            get { selectedRange }
            set { selectedRange = newValue }
        }

        fileprivate var label: String? { accessibilityLabel }
    }
#endif
