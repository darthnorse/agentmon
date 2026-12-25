# Conversations, App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Read, answer and write to Claude and Codex natively in the iPhone, iPad and Mac app, several side by side, with one place to type in every window.

**Architecture:** `ConversationSession` in Core holds one conversation's items and sends to it, over the same reconnecting socket that terminals use. `Workspace` keeps its list of open panes, each backed by a terminal or a conversation. In the UI every conversation window has its own message box, whose platform text view lives as long as the session, like a terminal's view does now.

**Tech Stack:** Swift 6 language mode, SwiftUI, Observation, SwiftTerm 1.99.6, Apple's `swift-markdown` 0.9.0, Swift Testing, XCUITest.

**Spec:** `docs/superpowers/specs/2026-12-23-conversations-design.md` ("the design"), which wins over `2026-12-22-native-app-design.md`. Look: version B of the mockups linked there, private to the owner. The message format is "The format" in `2026-12-23-conversations-host.md` ("the host plan").

**Needs first:** the host plan, finished and merged. Its `dev-hub.sh` with `AGENTMON_CONVERSATIONS` runs everything here without a live hub.

**Scope:** the design's phases 2–4. A Mac as a host is a later plan.

## Global Constraints

- iOS/iPadOS 27.0 and macOS 27.0. The only new dependency is `https://github.com/swiftlang/swift-markdown`, `exact: "0.9.0"`, for the UI target.
- `#if os(...)`, `import UIKit` and `import AppKit` appear only in `AgentMonUI/Platform/` and the app target. Core imports neither SwiftUI nor SwiftTerm.
- Layout depends on available space, never on the device.
- Text never reaches another session than the one it was written in. Nothing is approved that the owner did not press Allow for, in any mode. No message is lost or silently sent twice.
- The app never sends a message again by itself.
- Unknown fields, item kinds and message types are ignored. An older hub or agent hides what it lacks.
- Messages are at most 720 points wide. Colour only means status. Dark only.
- Existing terminal sessions behave as before, apart from losing their message box in Task 11.
- Copied code keeps its licence notice beside it and an entry in `THIRD_PARTY_NOTICES.md`.
- Default to no comments. Commits use `feat(apple):` and similar, with **no** `Co-Authored-By` or other AI trailer.
- Work on `feat/conversations`. No pull requests; reviewed work merges to local `main`.
- The gate for every task is `apple/scripts/check.sh`. Tasks with UI tests also run `apple/scripts/ui-test.sh`.
- **Ask the owner before** pushing, and before updating the hub or any installed agent.

## Review Focus

1. A session is switched to the other view on another device while someone types here: the window changes over, the draft stays in it, and nothing typed goes to another session (Task 2).
2. Two windows are sending or uploading while the selected window changes: each message goes to its own window's session (Tasks 1, 4).
3. An approval card appears, or is replaced by another, just under a finger or cursor: the press does not approve something unread (Task 6).
4. An input method is composing (Japanese, dictation, accents) when Return is pressed: it finishes the word and does not send (Task 4).
5. The mode was changed with Shift+Tab in the terminal, and hooks have not reported it yet: the question before "Open as conversation" names the mode it will start in (Task 10).

## Decisions the design left open

- **When the kind is not known yet** (at launch, before the first listing) a window uses the kind it had last, remembered in the settings, so no conversation flashes up as a terminal.
- **Selecting text** uses the platform's own text view, as SwiftUI's `Text` on iPhone copies only whole blocks.
- **An approval's buttons** work 0.5 s after the card appears; the home preview keeps its present 1 s.
- **Until Task 11**, the shared message box at the bottom serves terminals only, and keeps its space while any terminal is open, so that selecting a conversation does not resize terminals.

## Borrowed code

| From | For |
|---|---|
| paseo ed8ff29 (Apache-2.0) `packages/app/src/agent-stream/text-reveal.ts` | evening out text as it arrives (Task 3) |
| t3code df92992 (MIT) `apps/web/src/components/chat/composerSlashCommandSearch.ts` | order of matches after `/` (Task 9) |

Read them only; run nothing from either repo.

## File map

```
AgentMonCore/
  PaneSocket.swift              the reconnecting socket, taken out of TerminalConnection
  ConversationFormat.swift      mirrors agent/internal/conversation/format.go
  ConversationConnection.swift  ConversationSession.swift
  Activity.swift                folding steps and wording them
  Commands.swift                matches after "/"
AgentMonUI/
  ConversationView.swift        the messages: scrolling, older, "Latest"
  MessageViews.swift            bubble, text, activity, notice, working
  RequestCard.swift             approvals, questions, plans
  TasksView.swift               background tasks: list and details
  Composer.swift                the message box of one conversation
  Markdown.swift                text to blocks
  SessionWindow.swift           a terminal or a conversation, for tiles and screens
AgentMonUI/Platform/
  ComposerHost.swift            the long-lived text view of a message box
  SelectableText.swift          WindowClicks.swift
```

Modified: `TerminalConnection`, `Workspace`, `AppModel`, `HubClient`, `Models`, `SessionRules`, `Settings` in Core; `RootView`, `InputRouter`, `AppCommands`, `WideLayout`, `GridView`, `SessionTile`, `SessionScreen`, `HomePreview`, `ManageSessions`, `SettingsView`, `TerminalPane` and `Platform/{HardwareKeys,KeyboardBar,Menus}` in UI; `Package.swift`; the UI tests and `ui-test.sh`. `Platform/MessageBox.swift` is deleted in Task 11.

---

## Phase 2: Conversations in the app

### Task 1: A conversation in Core

**Files:**
- Create: `PaneSocket.swift`, `ConversationFormat.swift`, `ConversationConnection.swift`, `ConversationSession.swift`; tests `ConversationSessionTests.swift`, `ConversationConnectionTests.swift`, `ConversationFormatTests.swift`
- Modify: `TerminalConnection.swift`, `Tests/TestSupport/Fakes.swift`, `Tests/AgentMonCoreTests/FakeHub.swift`

**Interfaces:**
- Produces:

```swift
public protocol ConversationConnecting: AnyObject { // @MainActor
    var onEvent: ((ConversationEvent) -> Void)? { get set }
    func open(); func close(); func retryNow()
    func send(_ message: OutgoingMessage)
}
public enum ConversationEvent { case connecting, open, message(IncomingMessage), dropped, tooMany, unauthorized }
@MainActor @Observable public final class ConversationSession {
    public enum Phase { case connecting, live, reconnecting, tooMany, ended }
    public let ref: PaneRef
    public private(set) var phase: Phase
    public private(set) var state: ConversationState?   // everything in "state" but items
    public private(set) var items: [Item]
    public private(set) var hasEarlier: Bool
    public private(set) var refusal: String?            // the last "refused", until the next action
    public var role: TerminalSession.Role
    public var waiting: [Item] { get }                  // requests without an outcome
    public func send(_ text: String, confirmed: @escaping () -> Void)
    public private(set) var isSending: Bool
    public func answer(_ request: String, choice: String?, answers: [[String]]?)  // a question: answers and no choice, or the choice "refuse"
    public func stop(); public func restart(stopping: Bool = false); public func loadEarlier()
    public func setModel(_ id: String); public func setMode(_ id: String)
    public func stopTask(_ id: String); public func output(of task: String) async -> String?
    public func whole(_ item: String) async -> Item?
    public func suspend(); public func resume(); public func retryNow()
}
```

- [ ] **Step 1: Format tests.** Decode one message of every type from the host plan, taken from what the stand-in really sends. An unknown `t`, item kind, verb or field is skipped and the rest is kept.
- [ ] **Step 2: Session tests** with a fake connection.
  - `state` replaces everything; a `state` without `items` keeps them. `item` replaces by id in place, or is added at the end. `text` is added to its item.
  - Dropped mid-reply, then a new `state` with the finished reply: the text is there once. Items loaded with `loadEarlier` stay if they still join on, by id; otherwise they go.
  - `send`: `confirmed` runs only when an item with that id arrives. Dropped first: `isSending` is false again, `confirmed` does not run and nothing is sent after reconnecting. If the new `state` has the id after all, `confirmed` runs.
  - A `refused` with the id of a message that was already confirmed: the reason shows, and the text comes back into the message box, before anything typed meanwhile.
  - Pressing send again for the same unchanged text reuses its id; changed text gets a new one.
  - Two sessions sending at once each confirm their own.
  - A request answered on another device loses its place in `waiting`. `refused` sets `refusal`.
  - `answer`, `stop` and `send` do nothing unless `live`.
  - `whole` gives the item from `full`, or nil after 10 s or a drop.
- [ ] **Step 3: Connection tests** against `FakeHub`: the path ends in `/conversation`; waiting to reconnect, pings and 401/429 behave as for terminals. Run the existing cases for both connections from one table.
- [ ] **Step 4: Run** `timeout 600 swift test --package-path apple/AgentMonKit`. Expected: FAIL.
- [ ] **Step 5: Implement.** Move the socket, retry and ping code out of `TerminalConnection` into `PaneSocket`, which both connections use; `TerminalConnection`'s own interface stays. Only sessions with role `closed` disconnect.
- [ ] **Step 6: Run** the gate. Expected: PASS, with the existing terminal tests unchanged.
- [ ] **Step 7: Commit** `feat(apple): conversations in Core`.

### Task 2: Open sessions of either kind

**Files:**
- Create: `SessionWindow.swift`. Modify: `Workspace.swift`, `AppModel.swift`, `Models.swift`, `SessionRules.swift`, `Settings.swift`, `HubClient.swift`, `RootView.swift`, `InputRouter.swift`; tests `WorkspaceTests.swift`, `SessionRulesTests.swift`, `ManageSessionsTests.swift`

**Interfaces:**
- Produces:
  - `enum OpenSession { case terminal(TerminalSession), conversation(ConversationSession) }`; `Workspace.session(for:) -> OpenSession`, `Workspace.terminal(for:) -> TerminalSession?`, `Workspace.conversation(for:) -> ConversationSession?`
  - `Pane.conversation: Provider?`, `Session.canConverse: Bool?`, `Session.mode: String?`, `ServerSummary.conversations: [Provider]?`; `SessionRow.provider` is `pane.conversation`, or else from the command
  - `Settings.conversationPanes: [PaneRef]`
  - `HubClient.createSession(serverID:name:cwd:command:agent:skipChecks:)`, `HubClient.setView(_ key: SessionKey, conversation: Bool, stop: Bool)`; `AppModel.init(… makeConversation: (PaneRef, HubClient) -> any ConversationConnecting)`
  - `Workspace.sendDraft(_ ref:)` works for both kinds
  - `InputRouter.session: OpenSession?`

- [ ] **Step 1: Tests.**
  - A listing that says `conversation: "claude"` opens a conversation connection and no terminal one. `"conversation": "other"` counts as a terminal.
  - At launch a remembered conversation pane opens as a conversation before any listing.
  - The listing changes a pane's kind: the old session is closed, one of the other kind takes its place with the same role, `active` and `open` do not change, and the draft with its files stays.
  - `sendDraft` on a conversation: the draft stays until confirmed, then goes. Text typed meanwhile stays: only what was sent is taken away. A drop before that leaves it all.
  - `sendDraft` for A while B is active reaches A.
  - Which conversations are connected follows the same `role` rules as terminals, `suspend` and `resume` too.
  - An unknown provider in `conversations` is left out; a missing field is nil.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** `SessionWindow` shows `TerminalPane` for a terminal and, until Task 5, a plain list of texts for a conversation. `TerminalPane` callers ask for `terminal(for:)`.
- [ ] **Step 4: Run** the gate. Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): a window holds a terminal or a conversation`.

### Task 3: Text and activity

**Files:**
- Create: `Activity.swift`, `Markdown.swift`, `MessageViews.swift`, `Platform/SelectableText.swift`; tests `ActivityTests.swift`, `MarkdownTests.swift`, `RevealTests.swift`. Modify: `Package.swift`, `THIRD_PARTY_NOTICES.md`, `Settings.swift`, `SettingsView.swift`

**Interfaces:**
- Produces:
  - `enum Entry: Identifiable { case message(Item), activity(id: String, [Item]) }`, `entries(_ items: [Item]) -> [Entry]`, `summary(_ steps: [Item]) -> String`
  - `enum Block: Equatable { text(AttributedString), code(language: String?, String), table([[AttributedString]]) }`, `blocks(_ markdown: String) -> [Block]`
  - `revealed(of text: String, from count: Int, elapsed: Duration) -> Int`
  - `Settings.conversationFontSize: Double` (default 15, range 11…24)

- [ ] **Step 1: Tests for activity.** Consecutive steps fold; a message or an open request ends the group. The group's id is its first step's, so it stays open while it grows. Wording:

| Steps | Line |
|---|---|
| 3 read, 1 edit of `brief.md` | `Read 3 files, edited brief.md` |
| 1 read of `a.go` | `Read a.go` |
| 2 run | `Ran 2 commands` |
| 1 run of `go test ./...` | `Ran go test ./...` |
| 1 search, 1 web | `Searched the code, searched the web` |
| helper titled `2 helpers` | `Started 2 helpers` |
| 1 run that failed | `Ran go test ./... (failed)` |
| the same file edited twice | `Edited brief.md` |

- [ ] **Step 2: Tests for text.** Headings, nested and numbered lists, quotes, links, inline code, bold in a table cell, a code block with its language. A code block or table that is still being written draws as one from its first line. HTML shows as text. Links other than `http` and `https` are not links. 200 KB takes under 100 ms.
- [ ] **Step 3: Tests for the reveal**, ported from paseo's own: a backlog is shown within 150 ms, at least one character a frame, never inside a letter with accents or an emoji. A finished item, older items and Reduce Motion show everything at once.
- [ ] **Step 4: Run.** Expected: FAIL.
- [ ] **Step 5: Implement.** `SelectableText` wraps a `UITextView` or `NSTextView` that cannot be edited or scrolled, keeps a selection while text is added below it, and sends links to `InputRouter.follow`, which asks first. Code blocks scroll sideways and have a copy button. The owner's messages: right, `#3a3a41`, radius 18, at most 82% wide, with `Read after the current step` in grey below while unread. An opened activity shows each command, output and changed lines, and `Show all` where `cut` is set, through `whole`. Only the item being written is parsed again.
- [ ] **Step 6: Run** the gate. Expected: PASS.
- [ ] **Step 7: Commit** `feat(apple): messages and activity`.

### Task 4: A message box in every conversation

**Files:**
- Create: `Composer.swift`, `Platform/ComposerHost.swift`; tests `ComposerTests.swift`. Modify: `Platform/{MessageBox,KeyboardBar}.swift`, `WideLayout.swift`

**Interfaces:**
- Produces: `Composer(app:workspace:ref:)`; `ComposerHost.host(for: ConversationSession) -> ComposerHost` with `focus()`, `isFocused` and `textView`, kept as `TerminalHost` keeps terminals.

- [ ] **Step 1: Tests**, on both platforms' text views.
  - Hardware Return sends; Shift+Return adds a line; on-screen Return adds a line. Return while text is marked (being composed) does neither.
  - Option+2 types what the keyboard layout says.
  - Two hosts: text typed in one is only in its own draft. Moving a window from grid to focus keeps the text view, its cursor and its undo.
  - The button: stop while working with an empty box, otherwise send. Disabled while sending, not `live`, or while a file is uploading. A finished upload that belongs to another window changes nothing here.
  - Esc, in the box: `stop()` while working, otherwise nothing.
  - A conversation's text view has no `inputAccessoryView`, with or without a hardware keyboard; a terminal keeps its key row.
  - Placeholder `Message <name>`, or `Or tell <name> what to do` while a request waits.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Use one field for both boxes on iPhone and iPad for now, with closures instead of the router. The box: at most 744 wide, corner radius 24, up to six lines, with +, text, mode, and the button. The mode is only a label until Task 8. Files, pasting and dropping go through `workspace.attach` for this window's `ref`. The key row does not appear above a conversation's keyboard. `WideLayout` shows the shared box only for an active terminal.
- [ ] **Step 4: Run** the gate. Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): a message box in every conversation`.

### Task 5: The conversation window

**Files:** Create: `ConversationView.swift`; tests `ConversationViewTests.swift`. Modify: `SessionWindow.swift`, `SessionTile.swift`, `SessionScreen.swift`, `GridView.swift`

**Interfaces:**
- Consumes: `entries`, `Composer`, `ConversationSession`. Produces: `ConversationView(app:workspace:ref:)`.

- [ ] **Step 1: Tests.**
  - The rule for following as a pure function `follows(wasAtBottom: Bool, isDragging: Bool) -> Bool`: new text keeps the bottom only when it was there. Otherwise `Latest` appears, and pressing it goes there.
  - Reaching the top asks for older ones once per batch, and the message being read does not move.
  - The working line says `Working` and how many tasks run in the background, `Working · 1 running task`. The step itself is in the activity line above it. With neither it is gone.
  - Phases: `Reconnecting…` after the present 400 ms delay, with messages kept and buttons off. `ended` status: the reason and `Start again`. A notice that offers `terminal`: its text, and from Task 10 the button. `tooMany`: the text that terminals show.
  - Minimum height of a conversation tile: header + message box + 8 lines at the chosen text size.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** with a `LazyVStack` in a `ScrollView`, column at most 720 wide, 13 between entries. Dragging the messages down hides the on-screen keyboard (`scrollDismissesKeyboard(.interactively)`), as there is no key row with a button for it. The grid uses the larger of the two minimum heights when both kinds are open. VoiceOver reads the owner's messages as `You: …`.
- [ ] **Step 4: Try it** on the Mac and an iPad simulator against `AGENTMON_CONVERSATIONS="a:claude b:claude c:codex" dev-hub.sh`. Send `steps`, `long` and `helpers`, and compare with the mockup. Scrolling 500 items while `long` runs must stay smooth.
- [ ] **Step 5: Run** the gate. Expected: PASS.
- [ ] **Step 6: Commit** `feat(apple): the conversation window`.

### Task 6: Approvals, questions and plans

**Files:** Create: `RequestCard.swift`; tests `RequestCardTests.swift`. Modify: `ConversationView.swift`

**Interfaces:**
- Produces: `RequestCard(session:item:armedAfter:)`; `answered(_ item: Item) -> String`; `ConversationSession.allowable: Item?`, the one request that Cmd+Return may allow.

- [ ] **Step 1: Tests.**
  - An approval shows title, exact command in full, or path and changed lines, and one button per choice in the host's order and words. A choice's `detail`, such as `npm view *`, is shown under its label.
  - A request with `warning` shows it in full above the command, with a warning sign and the title `<name> warns: this may be dangerous`. Neither button is highlighted. VoiceOver reads the warning first. It is also shown in the home preview; where a rail item has no room for it, that item has no buttons and opens the session.
  - One question with one answer: pressing an option answers. Several questions, or several answers: `Send`, enabled once each has an answer; the answers arrive as `[["Blue"], ["A", "B"]]`. Footer: `Or write your own answer in the message box.`
  - A plan: its formatted text, and the host's choices.
  - Buttons do nothing in the first 0.5 s after this request appeared, and start again when another takes its place. After a press all buttons are off until the answer comes back.
  - `answered`: `You allowed <command>`, `You always allow <detail>`, `You didn't allow <command>`, `You answered: Blue`, `You approved the plan`, `You asked for more planning`, `Stopped`. After a refusal by message only the message shows.
  - `allowable`: the oldest waiting command, edit or tool request; nil for questions, plans and anything with a `warning`, which has to be pressed.
  - A `refused` answer shows `Already answered` for a request answered elsewhere, otherwise the host's reason.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Card `#2b2b30`, radius 16, 1.5 point ring `#ff6257`; buttons 44 high, the first one light. Long commands scroll inside the card; the buttons always stay visible.
- [ ] **Step 4: Run** the gate. Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): approval, question and plan cards`.

### Task 7: Selecting windows, every layout, and starting one

**Files:**
- Create: `Platform/WindowClicks.swift`; `apple/AgentMon/UITests/ConversationTests.swift`. Modify: `InputRouter.swift`, `AppCommands.swift`, `RootView.swift`, `Platform/{HardwareKeys,Menus}.swift`, `WideLayout.swift`, `GridView.swift`, `SessionTile.swift`, `HomePreview.swift`, `SessionListView.swift`, `SidebarView.swift`, `ManageSessions.swift`, `Settings.swift`, `ui-test.sh`, `UITests/Support.swift`; tests `InputRouterTests.swift`, `CommandTests.swift`

**Interfaces:**
- Consumes: `ComposerHost.focus()`, `TerminalHost.focus()`, `ConversationSession.allowable`.
- Produces: `InputRouter.focusActive()`, `AppCommand.allow`, `Settings.lastKind: String?`, `Settings.usesHostPermissions: [String]` (the programs for which this device chose the host's own).

- [ ] **Step 1: Unit tests.**

| Input | Conversation | Terminal |
|---|---|---|
| Cmd+1…9 | selects that window and focuses it | the same |
| Option+1…9 | types a character | selects, as now |
| Cmd+Return | allows `allowable` in the active window; otherwise nothing | goes to the terminal, as now |
| Return | sends, never presses a card | as now |
| Esc, Cmd+. | stops when working | as now |
| Cmd+V with a file | attaches to this window | as now |
| Cmd+plus, Cmd+minus | `conversationFontSize` | `fontSize`, as now |

  Selecting with a hardware keyboard present, or on the Mac, focuses the window's box or terminal: by click, shortcut, sidebar, jump button, and after creating or closing one. With only the on-screen keyboard it selects without focusing.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement selecting.** `WindowClicks` notices a click or tap that did not become a drag, anywhere in a window and without taking it from what is under it: a mouse-up in the present event monitor on the Mac, a tap recogniser that cancels nothing on iPhone and iPad. Buttons and links also select their window. A drag that selects text leaves the focus with that text, so Cmd+C copies it.
- [ ] **Step 4: Implement the layouts.**
  - A rail item shows the last message, or the waiting request with the card's buttons, or `Wants to run: <command>` where they do not fit.
  - The home preview of a conversation shows the request card itself, armed after 1 s. A plan or several questions show their title and open the session.
  - With the on-screen keyboard up, only the active window has to stay visible: lift by its message box, using the present `spaceBelowActive`.
  - `SessionScreen` has the conversation in place of terminal and message box.
- [ ] **Step 5: Implement the form.** Kinds **Claude**, **Codex**, **Terminal**, limited to the server's `conversations`; nil or empty leaves only Terminal. It starts with `lastKind` if offered, else Claude, else Terminal. Command shows only for Terminal. **Permissions** shows only for Claude and Codex: `Skips all checks`, the default, or `As set on the host`, remembered for each program. It asks nothing further, as the form shows what is chosen. For an agent the form says `Starting an agent in a folder lets that folder's own settings run.` Test these rules in `ManageSessionsTests`.
- [ ] **Step 6: UI tests**, with `ui-test.sh` giving each device four stand-in conversations and `STANDIN_LOG`.
  - iPad and unfolded Duo: type a different text in each of four windows and send; each log has only its own.
  - With `-hardwareKeyboard`: one tap in another window, then typing, reaches that window. Return with a card showing sends the text and approves nothing. Option+2 stays in the box.
  - With `-hardwareKeyboard`, typing still reaches the selected window, without a tap, after the app was in the background, and after a sheet, menu or alert closed. The same for a terminal.
  - Drafts in two windows survive focus, maximize, grid and folding.
  - Allow, refuse and answer from the grid, focus, the home preview and the phone.
  - Two devices show the same request: answering on one removes it from the other.
- [ ] **Step 7: Run** the gate and `ui-test.sh`. Expected: PASS on all three simulators.
- [ ] **Step 8: Commit** `feat(apple): conversations in every layout`.
- [ ] **Step 9: Review** phase 2 with `/multi-review --codex`; fix what has a reproducible failure. Merge to local `main`. From here the owner can use it daily, once the hub and agents are updated **with their yes**.

## Phase 3: The rest

### Task 8: Mode and model

**Files:** Modify: `Composer.swift`, `ConversationSession.swift`; tests `ComposerTests.swift`, `ConversationSessionTests.swift`

- [ ] **Step 1: Tests.** The menu lists the host's `modes` and `models` in its order, with the current ones ticked. A choice shows only once the next `state` reports it; a `refused` shows the reason. A mode with `unsafe` asks first: `Skip all permission checks?`, `<name> will run every command and change any file without asking.`, buttons `Skip all checks` and `Cancel`. Leaving it does not ask. In a narrow window the label is only the mode.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** One menu in the message box, with two sections.
- [ ] **Step 4: Run** the gate. Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): change mode and model`.

### Task 9: Commands after `/`

**Files:** Create: `Commands.swift`; tests `CommandsTests.swift`. Modify: `Composer.swift`, `Platform/ComposerHost.swift`

**Interfaces:** Produces: `matches(_ text: String, in commands: [Command]) -> [Command]`.

- [ ] **Step 1: Tests.** `/` lists all; `/re` puts names starting with `re` first, then those with a word starting with it, then those containing it. Nothing for `a /re`, for ` /re`, or once there is a space after the name. Up and down choose, Return or Tab puts `/review ` in the box and sends nothing, Esc closes the list and does not stop the agent. Tapping does the same as Return.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** The list opens above the box, over the messages, at most six rows high, each with name, hint and detail.
- [ ] **Step 4: Run** the gate. Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): commands after /`.

### Task 13: Background tasks (after Task 9, before Task 10)

Added at the owner's request, after two screenshots of the Claude app.

**Files:** Create: `TasksView.swift`; tests `TasksViewTests.swift`. Modify: `ConversationView.swift`, `ConversationSession.swift`, `UITests/ConversationTests.swift`

**Interfaces:**
- Consumes: `state.tasks`, `stopTask`, `output(of:)`. Produces: `TasksView(session:)`, `lasted(_ task: Task, now: Date) -> String`.

- [ ] **Step 1: Tests.**
  - The working line ends with ` · 2 running tasks`, or `1 running task`. When the agent is not working and tasks run, the line is only that text. Without running tasks nothing is shown. Pressing it opens the list.
  - `lasted`: `30s`, `30m 32s`, `2h 5m`; never negative. It counts every second for a running task and stands still for an ended one.
  - The list, titled `Background tasks`: `Running 2`, folding, longest running first; then `Finished 64 · 4 failed`, folded at first, newest first. A row has a shell or helper sign, the title in at most four lines, `Shell · 30s` or `Helper · 30m 32s`, and, while running, a stop button labelled `Stop <title>`.
  - Stopping greys the button out until the task ends; a refusal shows the host's reason.
  - Details: title, state, start time and duration. A shell: the whole command and its output, both selectable, the output asked for every 2 s only while it is on screen and the task runs, staying at the bottom unless scrolled up. A helper: what it does now, then its report as formatted text.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** A sheet on iPhone, with half and full height; a popover from the line on iPad and Mac. Closing it gives the keyboard back to the message box.
- [ ] **Step 4: UI test** with the `background` recording: open the list, open a shell, see its output grow, stop it, and find it under Finished.
- [ ] **Step 5: Run** the gate and `ui-test.sh`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(apple): background tasks of a conversation`.

### Task 10: Conversation or terminal

**Files:** Modify: `ManageSessions.swift`, `AppModel.swift`, `ConversationView.swift`, `HubClient.swift`, `ui-test.sh`, `UITests/ConversationTests.swift`; tests `ManageSessionsTests.swift`

**Interfaces:**
- Consumes: `HubClient.setView`. Produces: `AppModel.show(_ row: SessionRow, as view: ViewKind, stop: Bool)`, `viewChoices(row:state:) -> [ViewChoice]`.

- [ ] **Step 1: Tests for `viewChoices`.**

| Session | Menu |
|---|---|
| Conversation, idle, done or ended | Open in terminal, Restart conversation |
| Terminal with `canConverse`, not working or waiting | Open as conversation |
| Either, while working or waiting | the same, greyed out |
| Terminal without `canConverse`, or an older hub | neither |

- [ ] **Step 2: Tests for asking.**
  - Open as conversation: `Open <name> as a conversation?`, `Text typed but not sent in the terminal is lost.`, `Commands and helpers still running in the background stop.`, then for Claude `It starts in the mode “<mode>”.` with the listing's `mode`, or without one `It starts in the mode that asks first.`, and for Codex `It keeps the mode it last used.`
  - Open in terminal from a notice while working or waiting: `This stops what <agent> is doing.` with `Stop and open` and `Cancel`, sent with `stop: true`. Without a conversation id: `This starts a new conversation, as there is none to continue yet.`
  - From the menu while idle: no question, unless background tasks run. Then, for Open in terminal, Restart conversation and Start again: `This also stops <n> background tasks.` with their titles, at most three and `and <n> more`; `Stop and open` or `Stop and restart`, and `Cancel`. Sent with `stop: true`.
  - 409, 501 and 502 show the hub's message; the window stays as it was.
- [ ] **Step 3: Run.** Expected: FAIL.
- [ ] **Step 4: Implement.** The server is asked for a new listing right after the switch, so the window changes over at once.
- [ ] **Step 5: UI test.** Open a stand-in conversation in the terminal, type there, open it as a conversation, and see both sides' messages.
- [ ] **Step 6: Run** the gate and `ui-test.sh`. Expected: PASS.
- [ ] **Step 7: Commit** `feat(apple): switch between conversation and terminal`.

### Task 11: Terminals without a message box

**Files:**
- Delete: `Platform/MessageBox.swift`. Modify: `WideLayout.swift`, `SessionScreen.swift`, `InputRouter.swift`, `ManageSessions.swift`, `Platform/{ComposerHost,KeyboardBar,TerminalHost+iOS}.swift`, `AttachmentViews.swift`; UI tests `KeyboardTests`, `NarrowTests`, `WideTests`, `AttachTests`

- [ ] **Step 1: Adapt the UI tests first.** Those that write through a terminal's message box type into the terminal instead, and keep their checks of what the session received. `testALongMessageLeavesTheTerminalItsSize`, `testFoldingKeepsTheDraftAndTheSession` and `testAPhotoGoesWithTheMessage` move to conversations. New: tapping a terminal brings up keyboard and key row; dictated text arrives; **Send a file** in the window's menu types its path; showing and hiding the keyboard does not resize the session.
- [ ] **Step 2: Run** `ui-test.sh`. Expected: FAIL.
- [ ] **Step 3: Implement.** Move what `ComposerHost` still shares with the old field into it, then delete the old box and the reserved space. `attach` always types paths for terminals. A draft left from a conversation that became a terminal stays with the session for when it comes back.
- [ ] **Step 4: Run** the gate and `ui-test.sh`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): type straight into terminals`.
- [ ] **Step 6: Review** phase 3 with `/multi-review --codex`; fix what has a reproducible failure. Merge to local `main`.

## Phase 4: Finish

### Task 12: Documents, the owner's checks, and the last review

**Files:** Modify: `README.md`, `CLAUDE.md`, `THIRD_PARTY_NOTICES.md`, `SettingsView.swift`

- [ ] **Step 1: README.** What conversations are, what a host needs (Claude or Codex installed and signed in, an updated agent, hooks for opening terminals as conversations), that starting an agent in a folder lets its settings run, and `make check-conversations`. **CLAUDE.md:** `ConversationFormat.swift` mirrors `format.go`.
- [ ] **Step 2: Notices.** Every borrowed file has its header, and `THIRD_PARTY_NOTICES.md` holds the full texts for paseo, t3code, `swift-markdown` and SwiftTerm. The app's settings get a **Licences** page that shows the same file. Test: it opens and names all four.
- [ ] **Step 3: Whole-change review** with `/multi-review --codex` over both plans. Fix what has a reproducible failure and list the rest.
- [ ] **Step 4: Run everything:** `make test`, the web gate with `npm run build`, `check.sh`, `ui-test.sh`, `make check-conversations`, `make build`.
- [ ] **Step 5: Ask the owner** to approve the push and updating hub, then agents, if they have not yet.
- [ ] **Step 6: The owner's checks**, on their iPad, iPhone and Mac with real Claude and Codex, following the design's §10:
  1. Four conversations, at least three on one Linux host, side by side on iPad and Mac.
  2. One click in another window, then typing, with a hardware keyboard. Typing also still works after using another app, locking the iPad, and detaching and reattaching the keyboard. The web app loses the keyboard there until it is force-closed.
  3. Allow, refuse and answer from grid, focus, home preview and phone, with both programs.
  4. A waiting session shows on every device within a few seconds, with today's alerts.
  5. An agent update during a reply does not interrupt it.
  6. Wi-Fi off and on during a reply: complete, nothing twice.
  7. A session started in a terminal opens as a conversation and goes back, with its history and mode.
  8. No window has two places to type.
  9. The web app, existing sessions and an epic run work as before.
- [ ] **Step 7: Fix what they find**, each with a test that failed first. Commit `docs: conversations`, and merge to local `main`.
