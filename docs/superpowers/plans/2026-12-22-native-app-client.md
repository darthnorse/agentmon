# Native App (iPhone, iPad, Mac) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the native AgentMon app: one SwiftUI app for iPhone, iPad and Mac that watches and drives many tmux sessions with reliable keys, scrolling, copying and file sending.

**Architecture:** A Swift package holds everything shared: `AgentMonCore` (no UI, no SwiftTerm) and `AgentMonUI` (SwiftUI, plus a small `Platform/` folder that wraps SwiftTerm and the keyboard). A thin Xcode project adds one multiplatform app target. Each open pane has one `TerminalSession` that owns its connection and size negotiation and draws into a long-lived platform terminal view, so layout changes never drop a connection.

**Tech Stack:** Swift 6 language mode, Xcode 27.3, SwiftUI, Observation, SwiftTerm 1.99.6, URLSession, Network.framework, Swift Testing, XCUITest.

**Spec:** `docs/superpowers/specs/2026-12-22-native-app-design.md`. Hub API, key bytes and hardware keys: `../ios-app-brief.md` (beside the repo, untracked) §4, §5, §7. The spec wins where they differ. Visual reference: the mockup linked in the spec, page "B, with Mac".

**Already done:** all of spec §8 (size reporting, `restore=1`, `background=1`, uploads), merged to `main` from `2026-12-22-native-app-server.md`. This plan changes no Go or web code.

## Global Constraints

- Minimum iOS/iPadOS 27.0 and macOS 27.0. One app target for all three.
- SwiftTerm only, pinned with `exact: "1.99.6"`. No other direct dependency.
- `#if os(...)`, `import UIKit` and `import AppKit` appear only in `apple/AgentMonKit/Sources/AgentMonUI/Platform/` and `apple/AgentMon/`. `AgentMonCore` imports neither SwiftUI nor SwiftTerm.
- Layout depends on available space, never on device name, idiom, orientation or screen size.
- HTTPS hub addresses only. `http://localhost` and `http://127.0.0.1` are accepted in Debug builds, for the local test hub.
- The session token lives in the Keychain, and is never logged or written to preferences. Team and bundle identifiers never enter git.
- Never send an `Origin` header. Send `X-CSRF-Token` on every POST.
- Colour only means status: needs you `#ff6257`, working `#ffb938`, done `#6aa8ff`, idle grey `#77777f`, unknown hollow grey. App chrome is dark only.
- Commits: conventional prefixes (`feat(apple):`). **No** `Co-Authored-By:` or other AI trailer (repo `CLAUDE.md`).
- Default to no comments; one only says what the code cannot.
- Run builds and tests under `timeout`.
- The gate for every task is `apple/scripts/check.sh` (Task 1). Both platforms must build.
- tmux tests use their own socket (`-L`), never the default one.
- Work on `feat/native-app`, fast-forwarded to `main` first. No pull requests; finished phases merge to `main`.

## Review Focus

1. A session with other viewers when Wi-Fi drops: the reconnecting device must not take the size, and must not reconnect again merely because its own dead connection is still counted (Task 6).
2. Pasted text that contains terminal escape codes, including the bracketed-paste end marker: arrives as text and cannot run anything (Task 2).
3. A pane that asks the terminal a question (device attributes, colours) while several devices watch it: the app never types the answer into the session (Task 7).
4. A session killed or renamed elsewhere while open here: shows "ended" or the new name; it never reconnects forever (Task 6, Task 10).
5. The hub is unreachable or the login has expired at launch or on wake: the login screen appears only for a 401; otherwise the list stays, marked offline (Task 3, Task 9).

## File map

```
apple/
  AgentMonKit/Package.swift
  AgentMonKit/Sources/AgentMonCore/
    Models.swift  SessionRules.swift  Keys.swift  TextInput.swift  Grid.swift
    HubClient.swift  TokenStore.swift  EventStream.swift  SessionStates.swift
    TerminalConnection.swift  SizeNegotiator.swift  TerminalSession.swift
    Fleet.swift  Workspace.swift  Alerts.swift  Attachments.swift
    CodeBlocks.swift  Settings.swift
  AgentMonKit/Sources/AgentMonUI/
    RootView.swift  LoginView.swift  Theme.swift  StatusDot.swift
    SessionListView.swift  SessionScreen.swift  TerminalPane.swift
    MessageBox.swift  KeyRow.swift  WideLayout.swift  GridView.swift
    FocusView.swift  NarrowLayout.swift  HomePreview.swift
    ManageSessions.swift  SettingsView.swift  CodeBlockOverlay.swift
    Platform/  (SwiftTerm wrapper, keyboard, hardware keys, clipboard, haptics,
                notifications, menus)
  AgentMonKit/Tests/AgentMonCoreTests/  (+ Fixtures/)
  AgentMonKit/Tests/AgentMonUITests/
  AgentMon/AgentMon.xcodeproj  AgentMon/App/  AgentMon/UITests/
  Config/Shared.xcconfig  Config/Local.example.xcconfig
  scripts/check.sh  scripts/check-sharing.sh  scripts/dev-hub.sh
```

---

## Phase 1: Core and one terminal

### Task 1: Project, sharing rule and gate

**Files:**
- Create: `apple/AgentMonKit/Package.swift`, `apple/AgentMon/AgentMon.xcodeproj`, `apple/AgentMon/App/AgentMonApp.swift`, `apple/AgentMon/App/{Info.plist,AgentMon.entitlements,Assets.xcassets}`, `apple/Config/*`, `apple/scripts/{check,check-sharing,dev-hub}.sh`
- Modify: `.gitignore`, `.github/workflows/ci.yml`, `CLAUDE.md`

**Interfaces:**
- Produces: library products `AgentMonCore` and `AgentMonUI`; `RootView()`; scheme `AgentMon`; the three scripts.

- [ ] **Step 1: Package.** `swift-tools-version: 6.2`, platforms `.iOS("27.0")`, `.macOS("27.0")`. `AgentMonUI` depends on Core and SwiftTerm. `AgentMonCoreTests` also depends on SwiftTerm, for the fixtures in Task 17.
- [ ] **Step 2: Xcode project.** Written by hand, since no generator is installed: `objectVersion = 77` with file-system-synchronized groups, so new files need no project edits. App target with `SUPPORTED_PLATFORMS = iphoneos iphonesimulator macosx`, `SUPPORTS_MACCATALYST = NO`, `TARGETED_DEVICE_FAMILY = 1,2`, plus a UI-test target. Both configurations use `Shared.xcconfig`, which ends with `#include? "Local.xcconfig"`. The example file sets `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER`; `Local.xcconfig` is git-ignored.
- [ ] **Step 3: Entitlements and Info.plist.** Mac: app sandbox, outgoing network, user-selected files read-only. `NSCameraUsageDescription` = "Take a photo to send to a session." `NSAllowsLocalNetworking` in Debug only. All iPhone and iPad orientations.
- [ ] **Step 4: `check-sharing.sh`.** Fails, naming file and line, on `#if os(`, `#if canImport(UIKit|AppKit)`, `import UIKit` or `import AppKit` outside the two allowed places, and on `import SwiftUI` or `import SwiftTerm` in Core. Prove it: add a violating line, see exit 1, remove it, see exit 0.
- [ ] **Step 5: `check.sh`** runs, in order: `check-sharing.sh`; `timeout 900 swift test --package-path apple/AgentMonKit`; `xcodebuild build` for `platform=macOS`; `xcodebuild build` for `generic/platform=iOS Simulator`. Both builds use `CODE_SIGNING_ALLOWED=NO` and `-skipPackagePluginValidation`, because SwiftTerm has a build plugin that otherwise blocks command-line builds.
- [ ] **Step 6: `dev-hub.sh`** starts a real hub on `http://localhost:18378` and a real agent, with `HOME`, data and config in a temp folder and tmux socket `agentmon-dev`. It creates user `dev`, takes the password from `AGENTMON_PASSWORD`, admits the agent, creates sessions `one` to `four`, and removes everything on exit. Follow Task 6 step 1 of the server plan and `deploy/*.example.*`.
- [ ] **Step 7: CI and docs.** Add `check-sharing.sh` to the existing `go` CI job; it needs only a shell. Add `apple/` and its gate to `CLAUDE.md`.
- [ ] **Step 8: Run** `apple/scripts/check.sh`. Expected: exit 0. Launch the Mac app and one simulator; both show the empty `RootView`.
- [ ] **Step 9: Commit** `feat(apple): app project, shared package and gate`.

### Task 2: Models and pure rules

**Files:**
- Create: `Models.swift`, `SessionRules.swift`, `Keys.swift`, `TextInput.swift`, `Grid.swift` in Core, with one test file each

**Interfaces:**
- Produces (all `public`, `Sendable`):
  - Codable mirrors of `contracts.ts`: `SessionState`, `Pane`, `Window`, `Session`, `ServerSummary`, `SessionInfo`, `StateEventFrame`, `UploadResponse`. Decoding any unknown or missing state gives `.unknown`.
  - `PaneRef { serverID, target, paneID }` and `SessionKey { serverID, target, session }`, both `Hashable, Codable`
  - `SessionRow { server, session, pane; ref: PaneRef; key: SessionKey; provider: Provider?; paneCount: Int }`, where `paneCount` is the number of panes in that window
  - `sessionRows(_ servers: [ServerSummary], _ sessions: [String: [Session]]) -> [SessionRow]`: one row per session showing its first pane, as `flattenSessions` does
  - `rollUp(_:)`, `presented(_ state:, seen:, focused:)`, `blockedFirst(_:state:)`, `isAlertTransition(from:to:isFocused:alertOnDone:)`, `isValidSessionName(_:)`
  - `enum TerminalKey { esc, tab, shiftTab, enter, newline, up, down, left, right }`; `bytes(for: TerminalKey, applicationCursor: Bool) -> [UInt8]`; `controlBytes(for: String) -> [UInt8]`
  - `textFrames(_ text: String, bracketedPaste: Bool, submit: Bool) -> [[UInt8]]`; `needsPasteConfirmation(_ text: String) -> Bool`
  - `GridSize { cols, rows }`; `gridShape(count: Int, maxColumns: Int) -> (columns: Int, rows: Int)`

- [ ] **Step 1: Port the web tests** case for case: `state.test.ts`, `keybar.test.ts`, `terminal-keys.test.ts`, `grid-layout.test.ts`, `provider.test.ts`, `alerts.test.ts`, and the name rule `^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$`.
- [ ] **Step 2: Write the text tests.**

```swift
#expect(textFrames("a\r\nb", bracketedPaste: true, submit: true)
        == [Array("\u{1b}[200~a\nb\u{1b}[201~".utf8), [0x0d]])
#expect(textFrames("a\rb", bracketedPaste: false, submit: true) == [Array("a\nb".utf8), [0x0d]])
#expect(textFrames("x", bracketedPaste: false, submit: false) == [Array("x".utf8)])
#expect(textFrames("", bracketedPaste: true, submit: true) == [[0x0d]])
#expect(textFrames("a\u{1b}[201~\u{03}b\tc", bracketedPaste: true, submit: false)
        == [Array("\u{1b}[200~a[201~b\tc\u{1b}[201~".utf8)])
```

  Confirmation: false for 200 characters on one line, true for 201, true for any line break.
- [ ] **Step 3: Run** `timeout 600 swift test --package-path apple/AgentMonKit`. Expected: FAIL, undefined names.
- [ ] **Step 4: Implement.** `textFrames` turns CRLF and CR into LF, then drops every C0 control character except tab and LF, plus DEL.
- [ ] **Step 5: Run** the same command. Expected: PASS.
- [ ] **Step 6: Commit** `feat(apple): models, status rules and key bytes`.

### Task 3: Hub client, sign-in and token

**Files:**
- Create: `HubClient.swift`, `TokenStore.swift`; tests `HubClientTests.swift`, `HubAddressTests.swift`, `StubURLProtocol.swift`

**Interfaces:**
- Produces:
  - `HubAddress.init(userInput: String, allowLocalHTTP: Bool) throws`; property `url: URL`
  - `protocol TokenStore: Sendable { func load() -> String?; func save(_: String?) }`, with `KeychainTokenStore` and an in-memory one for tests
  - `actor HubClient(address:, tokens: TokenStore, configuration: URLSessionConfiguration)` with `login(username:password:) -> SessionInfo`, `me()`, `logout()`, `changePassword(current:new:)`, `servers()`, `sessions(serverID:)`, `createSession(serverID:name:cwd:command:)`, `renameSession(_ key:, to:)`, `killSession(_ key:)`, `markSeen(_ key:)`, all `async throws`
  - `request(path:, query:, method:, webSocket: Bool) throws -> URLRequest`, used by the stream, terminals and uploads
  - `enum HubError: Error, Equatable { unauthorized, tooManyAttempts, rejected(status: Int, message: String), unreachable }`

- [ ] **Step 1: Address tests.** `agentmon.example` → `https://agentmon.example`; a trailing slash and path are removed; a port is kept; `http://agentmon.example` throws; `http://localhost:18378` throws unless `allowLocalHTTP`; empty throws.
- [ ] **Step 2: Client tests** with a stub URL protocol.
  - Login stores the token from `Set-Cookie: agentmon_session=T; …`; the next request carries exactly `Cookie: agentmon_session=T`, and none carries `Origin`.
  - After `me()`, POSTs carry the returned CSRF token. GETs do not.
  - A 403 `{"error":"csrf"}` calls `me()` once and retries once; a second 403 is thrown.
  - 401 gives `.unauthorized` and clears the token, except from `login` and `changePassword`, which report the hub's message and keep it.
  - 429 gives `.tooManyAttempts`; a 400 keeps the hub's message; an HTML 502 gives `.rejected(502, …)`; a lost connection gives `.unreachable` and keeps the token.
  - Killing a session that returns 404 succeeds.
  - `String(describing:)` of every error contains neither token nor password.
- [ ] **Step 3: Run.** Expected: FAIL.
- [ ] **Step 4: Implement.** Set `httpCookieStorage = nil` and `httpShouldSetCookies = false`, and write the cookie header by hand, so web sockets behave the same way. Keychain item: `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, data-protection keychain, account = hub origin.
- [ ] **Step 5: Run** the tests. Expected: PASS.
- [ ] **Step 6: Commit** `feat(apple): hub client and sign-in`.

### Task 4: Live status

**Files:**
- Create: `EventStream.swift`, `SessionStates.swift`; tests for both, and `FakeHub.swift` (in-process, `NWListener`)

**Interfaces:**
- Consumes: `HubClient.request`, Task 2 rules
- Produces:
  - `struct EventParser { mutating func push(_ byte: UInt8) -> HubEvent? }`; `enum HubEvent { snapshot([StateEventFrame]), change(StateEventFrame) }`
  - `@MainActor final class EventStream(client:, onEvent:, onConnected:)` with `start(background: Bool)`, `stop()`, `retryNow()`
  - `@MainActor @Observable final class SessionStates` with `apply(_ event:)`, `state(of: SessionKey, fallback: SessionState?) -> SessionState`, `focus(_ key: SessionKey?)`, `markSeen(_:)`, `since(_ key:) -> Date?` (when its current state was first seen here), `isConnected`, and `onAlert: ((SessionKey, SessionState) -> Void)?`
  - `backoff(attempt: Int) -> Duration`: `min(10 s, 1.2 s × 2^attempt)`

- [ ] **Step 1: Parser tests**, fed one byte at a time: a snapshot; a change; `: ping`; an unknown event name; bad JSON is skipped and the next event still parses; a multi-byte character survives. Do not use `bytes.lines`: it drops the blank lines that end events.
- [ ] **Step 2: Port** `session-state.test.ts` and the alert cases from `useStateStream.test.tsx`. Add:
  - A first snapshot never alerts. A later one alerts for a session already known that has become blocked, so a change during a dropped connection is not missed.
  - `since` does not change when the same state is reported again.
- [ ] **Step 3: Stream tests** against the fake hub: reconnects after a drop; `retryNow` skips the wait; 60 seconds of silence (injectable; the hub pings every 25) counts as a drop; a 401 stops the stream and reports `.unauthorized`; `start(background: true)` requests `?background=1`, and switching opens the new stream before closing the old one.
- [ ] **Step 4: Run.** Expected: FAIL. **Step 5: Implement. Step 6: Run.** Expected: PASS.
- [ ] **Step 7: Commit** `feat(apple): live session status`.

### Task 5: Terminal connection

**Files:**
- Create: `TerminalConnection.swift`; test `TerminalConnectionTests.swift`; extend `FakeHub.swift` with web sockets

**Interfaces:**
- Produces:

```swift
public enum ConnectionEvent: Equatable, Sendable {
    case connecting, open, output(Data), state(StateEventFrame)
    case dropped, tooMany, unauthorized
}
@MainActor public protocol TerminalConnecting: AnyObject {
    var onEvent: ((ConnectionEvent) -> Void)? { get set }
    func open(); func close(); func retryNow(); func reconnect()
    func send(_ frames: [[UInt8]]); func resize(_ size: GridSize)
}
```

  `final class TerminalConnection: TerminalConnecting`, `init(ref: PaneRef, client: HubClient)`, and `snapshot(of ref: PaneRef, client: HubClient) async throws -> Data`, a short connection that returns the first binary frame.

- [ ] **Step 1: Write failing tests** against the fake hub.
  - Pane `%12` with an empty target requests `/panes/%2512/io?target=&restore=1`, with the cookie and no `Origin`.
  - A 3 MB first frame arrives whole.
  - `{"t":"state",…}` becomes `.state`; other text frames are ignored and never become output.
  - `resize` sends exactly `{"type":"resize","cols":80,"rows":24}` as text; `send` sends one binary frame per element, in order.
  - Input sent while disconnected is dropped, not queued: replaying old keys into an agent is worse than losing them.
  - A drop reconnects with `backoff`, which resets after a successful open. `retryNow` while connected does nothing. After `close()` nothing reconnects.
  - A 429 handshake gives `.tooMany` and keeps retrying; a 401 gives `.unauthorized` and stops.
  - A hub that stops answering pings is reported as `.dropped` (ping every 15 s, 10 s to answer; both injectable).
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement** with `URLSessionWebSocketTask`, `maximumMessageSize = 32 << 20`, and the handshake status from `task.response`. **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): terminal connection`.

### Task 6: Session size and terminal session

The rules in spec §7.2 live in one value type, so they can be tested as a timeline without a network or view.

**Files:**
- Create: `SizeNegotiator.swift`, `TerminalSession.swift`, `Fleet.swift`, with tests

**Interfaces:**
- Produces:

```swift
public struct SizeNegotiator: Equatable {
    public var mayResize: Bool          // the view is allowed to, and its window has one pane
    public var wanted: GridSize?        // what fits this view now
    public private(set) var sent: GridSize?
    public var shown: GridSize? { get }     // the size to draw
    public var isBorrowable: Bool { get }   // another device has it at a size that does not fit here
    public mutating func connected()        // also after a drop: forgets sent and report
    public mutating func reported(pane: GridSize?, sizedBy: Int, requestedAt: Date)
    public mutating func takeResize(now: Date) -> GridSize?   // a size to send now, if any
    public mutating func claim()            // the owner turned to this device
    public mutating func borrows() -> Bool  // a claim is to be met: hand over to a new connection; once that is open, takeResize sends wanted
    public mutating func unclaim()
    public mutating func disconnected()     // forgets that the size is ours
}
@MainActor public protocol TerminalSurface: AnyObject {
    func reset(); func feed(_ data: Data); func setGrid(_ size: GridSize)
    var applicationCursor: Bool { get }; var bracketedPaste: Bool { get }
}
```

  - `@MainActor @Observable final class TerminalSession(ref:, connection:, snapshot:, refresh:)` with `phase` (`connecting, live, reconnecting, tooMany, ended`), `role` (`active, visible, watching, warm, closed`), `ctrlArmed`, `shownSize`, `surface`, `setWanted(_:)`, `press(_ key: TerminalKey)`, `type(_ text: String)`, `sendText(_ text: String, submit: Bool)`, `use()`, `retryNow()`, `suspend()`, `resume()`
  - `@MainActor @Observable final class Fleet(client:)` with `servers`, `rows`, `isOffline`, `refresh() async`, `refresh(serverID:) async`, and a 5-second loop while in the foreground

**Negotiation rules**, where `others = max(0, sizedBy - (sent == nil ? 0 : 1))`. A report requested before the last connect or send is ignored. After a send, the row in force stays in force until a fresh report arrives, so whoever holds the size sees its own change at once and whoever does not keeps drawing the other device's size:

| Situation | Send | Draw at | A claim takes the size |
|---|---|---|---|
| `mayResize` is false | never | the pane's size | no |
| No report yet since connecting | nothing | the pane's last known size | waits for the report |
| `borrows()` was true | `wanted`, once, right after opening | `wanted` | no |
| `others == 0`, or the pane has no size (old agent) | `wanted` when it differs from `sent` | `wanted` | no |
| `others > 0`, never sent | nothing | the pane's size | if it differs from `wanted` |
| `others > 0`, sent, and the pane equals `sent` (we hold it) | `wanted` when it differs | `wanted` | no |
| `others > 0`, sent, and the pane differs (another holds it) | `wanted` when it differs | the pane's size | yes |

- [ ] **Step 1: Timeline tests**, each driving the struct in order:
  - `aloneFits`; `watcherNeverSends`; `splitWindowNeverSends`; `oldAgentFits`.
  - `phoneOpensMacSession`: pane 200×50, `sizedBy` 1, wanted 50×40: nothing sent, drawn at 200×50.
  - `fitBorrows`: `claim()`, `borrows()`, `connected()`, sends 50×40; the next report (50×40, `sizedBy` 2) keeps 50×40.
  - `macKeepsSendingWhileBorrowed`: sent 200×50, report 50×40 with `sizedBy` 2: drawn 50×40; the window becomes 180×50: 180×50 is sent and the drawing stays 50×40.
  - `returnsAfterLeaving`: report 180×50, `sizedBy` 1: drawn 180×50.
  - `dropDoesNotSteal`: `connected()` after a drop sends nothing until a new report, even with `wanted` set.
  - `ownGhostIsQuiet`: after a drop, `sizedBy` 1 is our own dead connection and the pane equals `wanted`: a claim does nothing.
  - `holderRotates`: holding 50×40 with `sizedBy` 2, wanted becomes 100×20: it is sent and drawn at 100×20 before any new report.
  - `staleReportIgnored`: a report requested before our send does not change the drawing.
- [ ] **Step 2: Session tests** with a fake connection, surface and clock.
  - On `.open`: the surface is reset before the first output, and that server is refreshed at once.
  - Size changes settle for 150 ms before one resize is sent; a drag through 20 sizes sends one.
  - Another device changes the drawn size: `setGrid`, then one `snapshot`, then `reset` and `feed`. The connection is not reopened, because that would give up this device's claim.
  - `.warm` after having sent a size closes the connection and reopens it without one; `.warm` without one leaves it alone. `.closed` and `suspend()` always close.
  - Output for every role but `.active` is delivered at most every 100 ms, in order; becoming active delivers what is waiting at once.
  - `.state` frames change `SessionStates` only for the active session.
  - `ctrlArmed`, then `type("c")` sends `[0x03]` and disarms; `press(.up)` follows `applicationCursor`; `.watching` sends nothing from `press`, `type` or `sendText`.
  - `sendText` sends the text and the submitting CR as separate frames.
- [ ] **Step 3: Fleet tests.** A server whose list fails keeps its old rows and is not "ended". A pane missing from a successful list ends its session: `phase == .ended`, connection closed, no retry. A renamed session keeps its `PaneRef`. When every request fails, `isOffline` is true and the rows stay.
- [ ] **Step 4: Run.** Expected: FAIL. **Step 5: Implement. Step 6: Run.** Expected: PASS.
- [ ] **Step 7: Commit** `feat(apple): session size negotiation`.

### Task 7: Terminal view

**Files:**
- Create: `TerminalPane.swift`, `Theme.swift`, `Platform/TerminalHost.swift`, `Platform/TerminalHost+iOS.swift`, `Platform/TerminalHost+Mac.swift`; test `TerminalHostTests.swift`

**Interfaces:**
- Consumes: `TerminalSession`, `TerminalSurface`
- Produces:
  - `@MainActor final class TerminalHost: TerminalSurface`, one per `TerminalSession`, owning one SwiftTerm view for its whole life. Containers adopt the view, so moving between grid, maximized and narrow layouts keeps its contents. The last container to appear has it.
  - `TerminalPane(session: TerminalSession, isActive: Bool)`; `fittingGrid(in: CGSize, cell: CGSize) -> GridSize?`; `terminalScale(content: CGSize, viewWidth: CGFloat) -> CGFloat`
  - `enum TerminalTheme { dark, light }` with the colours from `web/src/lib/terminal-themes.ts`

**SwiftTerm facts this relies on** (checked in 1.99.6): the view resizes its grid from its frame, so the frame is always `getOptimalFrameSize()` for `shown` plus half a point, and never the container's size. Typed input goes straight to `terminalDelegate.send`, while mouse reports and answers to terminal queries go through the overridable `send(source: Terminal, data:)`. `pasteText` sends line breaks as CR outside bracketed paste, so it is not used. `keyDown` and `scrollWheel` cannot be overridden on the Mac.

- [ ] **Step 1: Write failing tests** (they run on macOS).
  - For 80×24, 200×50 and 53×41 at font sizes 9, 13 and 17, `terminalDimensions` equals the requested grid after layout.
  - Feeding `ESC[c`, `ESC[6n` and `ESC]11;?BEL` sends nothing.
  - With mouse mode 1002 and 1006 on, a wheel report is sent. With it off, nothing is.
  - `fittingGrid` returns nil for a zero or unlaid-out size, and for less than 20×5. `terminalScale` never exceeds 1.
  - Moving the view between two containers keeps text and scrollback.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** The subclass overrides `send(source:data:)` and forwards only mouse reports (`ESC[<` and `ESC[M`); tmux already answers the program's queries, and several devices would each type an answer. Override `paste(_:)` to go through the paste path in Task 8. Scrollback 5000. No program can write the clipboard. Font: system monospaced.
- [ ] **Step 4: Scaled drawing.** When `shown` is larger than the view, scale to its width and pin the bottom edge. On iPhone and iPad, pinch zooms from that scale up to 1× and dragging pans. Nothing on it says that another device has the size (spec §7.2).
- [ ] **Step 5: States.** An overlay shows "Connecting…", "Reconnecting…", "Too many open terminals", or "Session ended" with a Close button. Text stays visible under "Reconnecting…".
- [ ] **Step 6: Run** the tests and the gate. Expected: PASS.
- [ ] **Step 7: Commit** `feat(apple): terminal view`.

### Task 8: Typing

**Files:**
- Create: `KeyRow.swift`, `MessageBox.swift`, `Platform/KeyboardBar.swift`, `Platform/KeyboardLift.swift`, `Platform/HardwareKeys.swift`, `Platform/Clipboard.swift`; tests `KeyboardLiftTests.swift`, `HardwareKeyTests.swift`

**Interfaces:**
- Consumes: `TerminalSession.press/type/sendText`, `textFrames`, `needsPasteConfirmation`
- Produces:
  - `MessageBox(session:, draft: Binding<Draft>)`; `struct Draft { var text: String }` (Task 16 adds attachments)
  - `keyboardLift(container: CGRect, keyboard: CGRect?) -> CGFloat`
  - `enum AppCommand { esc, newline, selectTile(Int), copy, paste }`; `appCommand(keyCode:, characters:, modifiers:) -> AppCommand?`

- [ ] **Step 1: Write failing tests.**
  - Lift: no keyboard → 0; keyboard covering the bottom 300 → 300; floating or on another screen → 0; a hide followed by a late show with an off-screen frame → 0.
  - Keys: Shift+Return → newline; Return, Ctrl+Return and Option+Return → nil; Option+1…9 by physical key → `selectTile`; Option+Shift+1 → nil; Cmd+. → esc; Cmd+C and Cmd+V → copy and paste; Ctrl+C → nil, so it reaches the terminal.
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement** both functions. **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Key row.** Esc, Tab, ⇧Tab, Ctrl, ←, ↑, ↓, →, newline, copy, paste, hide keyboard. 44-point targets that scroll sideways when they do not fit; arrows repeat while held. It is the `inputAccessoryView` of both the terminal view and the message field, always acts on the active session, and never takes focus.
- [ ] **Step 6: Message box** on iPhone and iPad. The field is a wrapped `UITextView`, because a SwiftUI field cannot carry the input accessory. Placeholder "Message ‹session›". On-screen Return adds a line; hardware Return sends and Shift+Return adds a line. Grows to 6 lines. A keyboard button beside it types straight into the terminal. Not sent while disconnected: the text stays, with "Not connected".
- [ ] **Step 7: Terminal input.** Tapping the terminal focuses it. Autocorrect, smart punctuation, capitalization and prediction are off. Pastes that need it ask "Paste N characters in M lines?" first.
- [ ] **Step 8: Hardware keys.** iPad: override `pressesBegan`, and publish `UIKeyCommand`s so the ⌘ overlay lists them. Mac: one local key-down event monitor, because `keyDown` is not overridable; it acts only while a terminal has focus.
- [ ] **Step 9: Keyboard lift.** Opt the layout out of keyboard avoidance and offset content by `keyboardLift` alone. The keyboard never changes `wanted`.
- [ ] **Step 10: Run** the gate. Expected: PASS. **Step 11: Commit** `feat(apple): typing, key row and message box`.

### Task 9: Sign-in, list and one session

**Files:**
- Create: `LoginView.swift`, `SessionListView.swift`, `SessionScreen.swift`, `StatusDot.swift`, `AgentMon/UITests/{KeyboardTests,SignInTests}.swift`
- Modify: `RootView.swift`, `AgentMonApp.swift`

**Interfaces:**
- Produces: `@MainActor @Observable final class AppModel` owning `HubClient`, `EventStream`, `SessionStates`, `Fleet`, with `phase` (`launching, signedOut, mustChangePassword, ready`), `signIn`, `signOut`, `enteredForeground()`, `enteredBackground()`

- [ ] **Step 1: `AppModel` tests** with a stubbed hub: a stored token and a good `me()` → `ready`; a 401 at any time → `signedOut`, connections closed; unreachable at launch → `ready` and offline, retrying, **not** signed out; `mustChangePassword` blocks everything else; signing out clears the token and all state.
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement** the model and screens. Login remembers the hub address. The list is grouped by host, blocked first, with dot, name, folder, Claude/Codex tag and status text; hosts without sessions still appear.
- [ ] **Step 4: Lifecycle.** iPhone and iPad background: `suspend()` every session, so sizes are given back, and stop the event stream. Foreground and network change (`NWPathMonitor`): `retryNow()` everywhere and refresh. The Mac does not suspend.
- [ ] **Step 5: Opening a session** focuses it in `SessionStates` and posts `markSeen`.
- [ ] **Step 6: UI tests** against `dev-hub.sh`, on iPhone 18 Pro (portrait and landscape), iPhone Duo and iPad Pro 11-inch:
  - Tapping the terminal and the message box each shows the key row.
  - 20 rounds of showing and hiding the keyboard leave the terminal's frame exactly where it started.
  - Esc, Tab, ⇧Tab, arrows, Ctrl-C and newline arrive as the right bytes in a pane running `cat -v`.
- [ ] **Step 7: Run** the gate and the UI tests. Expected: PASS. **Step 8: Commit** `feat(apple): sign in and drive one session`.

### Checkpoint 1: prove the keyboard

- [ ] **Step 1: On one production host**, with a throwaway tmux socket, repeat the spec §7.2 measurements on its tmux version and note the version and results in the spec. If one differs, stop and revisit Task 6 before going on.
- [ ] **Step 2: Real agents.** In Claude Code and in Codex, send a three-line message normally and again right after a forced reconnect. It must arrive as one submitted message. Only if the CR joins the paste, add the shortest delay that fixes it, with a comment saying why.
- [ ] **Step 3:** Run `/multi-review --codex` on the phase. Fix what has a reproducible failure, list the rest, rerun the gate.
- [ ] **Step 4: Owner's devices. Stop here until the owner confirms** done items 1–3 and 5 (spec §11) on iPhone, Duo, iPad and Mac. The hub and agents must run the merged server changes first.
- [ ] **Step 5:** Merge to `main` and push.

---

## Phase 2: Many sessions

### Task 10: Open sessions

**Files:**
- Create: `Workspace.swift`, `Settings.swift`, with tests
- Modify: `RootView.swift`, `SessionScreen.swift`

**Interfaces:**
- Produces:
  - `@MainActor @Observable final class Workspace(fleet:, states:, makeSession:)` with `open: [PaneRef]`, `active: PaneRef?`, `arrangement` (`grid`, `maximized(PaneRef)`, `focus(PaneRef)`), `drafts: [PaneRef: Draft]`, `openSession(_:)`, `close(_:)`, `move(_:to:)`, `activate(_:)`, `session(for:) -> TerminalSession`, `longestBlocked: SessionRow?`, `setPresentation(_ p: Presentation)`
  - `enum Presentation { wide, narrowSession, narrowHome }`
  - `Settings` (UserDefaults): `fontSize`, `terminalTheme`, `maxColumns` (3), `alertOnDone` (false), `blockedFirst` (false), `codeBlockButtons` (true), `sidebarVisible: Bool?`, `openPanes`, `hubAddress`

- [ ] **Step 1: Write failing tests.**
  - Opening an open session activates it and adds nothing. Closing the active one activates its right neighbour, else its left. Order and list survive a relaunch; drafts do not.
  - A restored pane whose server has not answered yet stays; one missing from a fresh list shows as ended.
  - A rename keeps the entry and shows the new name.
  - Grid → maximize → **Grid** restores order, scroll position and active session. Focus swaps with the rail.
  - Roles: wide grid → the active one `.active`, the rest `.visible`; Focus rail → `.watching`; `narrowSession` → the active one `.active`, the next 3 most recently used `.warm`, others `.closed`; `narrowHome` → no session holds a size.
  - `wide` → `narrowSession` → `wide` keeps the active session, drafts and the same `TerminalSession` objects.
  - `longestBlocked` is the earliest `since`; nil when nothing is blocked.
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement. Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): open sessions`.

### Task 11: Wide layout

**Files:**
- Create: `WideLayout.swift`, `GridView.swift`, `FocusView.swift`; add `tileLayout` to `Grid.swift`; test `TileLayoutTests.swift`

**Interfaces:**
- Produces: `isWide(_ size: CGSize) -> Bool`; `tileLayout(count:, in: CGSize, maxColumns:, minTileHeight: CGFloat) -> TileLayout { columns, rows, tileSize, scrolls }`

- [ ] **Step 1: Write failing tests.**
  - `isWide` needs both sides ≥ 600: 1194×834, 669×951 and 1440×900 are wide; 466×678, 956×440 and 402×874 are not.
  - With width ≥ 700, `gridShape` decides. Below 700: one column for 1–2 sessions, two for more. 669×951 with 2 → 1 column, 2 rows.
  - Four at 1194×834 → 2×2. When rows would be shorter than `minTileHeight` (12 terminal rows plus the 42-point header), tiles take that height and `scrolls` is true.
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement. Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Screens**, following the mockup: 236-point sidebar with search; tiles with 18-point corners and a 42-point header (dot, name, host, tag, status, maximize, close); a 2-point `#f5f5f7` ring on the active tile; Grid/Focus switch; jump button. "Needs you" is a dot and small red text only. The sidebar starts visible at width ≥ 700 and hidden below, until the user chooses.
- [ ] **Step 6:** One shared message box under the grid on iPad, naming the active session. None on the Mac.
- [ ] **Step 7:** Option+1–9 activates a tile and scrolls to it. Tiles can be dragged to reorder.
- [ ] **Step 8: Check** with four and ten `dev-hub.sh` sessions on iPad, unfolded Duo and Mac: `tmux -L agentmon-dev list-panes -a` reports each pane at its tile's size, and scrolled-away tiles stay connected.
- [ ] **Step 9: Run** the gate. **Step 10: Commit** `feat(apple): grid, focus and sidebar`.

### Task 12: Narrow layout and folding

**Files:**
- Create: `NarrowLayout.swift`, `HomePreview.swift`, `AgentMon/UITests/NarrowTests.swift`

- [ ] **Step 1: Session screen.** A back button and scrolling tabs with a dot and name. Tapping a tab or swiping the tab bar switches; swiping the terminal still scrolls it.
- [ ] **Step 2: Home.** The first blocked session shows its last 6 non-empty lines in a `.watching` terminal, with keys 1 2 3 ↑ ↓ Return Esc. These keys write to the previewed session through a separate `answer(_ key:)` on `TerminalSession`, since `.watching` blocks everything else. Without a pane size (old agent), show name and status only.
- [ ] **Step 3: Test** `answer`: allowed from `.watching`, sends no size and does not change the active session.
- [ ] **Step 4: Switch in place** when `isWide` changes, through `Workspace.setPresentation`. Test on the iPhone Duo simulator with a half-typed draft: fold and unfold five times; the draft, active session and connection count are unchanged. Fold with the Simulator's own control if it cannot be scripted.
- [ ] **Step 5: UI test**: answer a blocked prompt from home; switch among six tabs; at most 4 terminals are connected, counted from the hub's log.
- [ ] **Step 6: Run** the gate. **Step 7: Commit** `feat(apple): iPhone layout and folding`.

### Task 13: Alerts

**Files:**
- Create: `Alerts.swift`, `Platform/Notifications.swift`, `Platform/Haptics.swift`; test `AlertsTests.swift`

- [ ] **Step 1: Write failing tests** for `alertPlan(state:, key:, isFront: Bool, showsNotifications: Bool) -> AlertPlan` (`none`, `banner`, `notification`): iPhone and iPad in front → banner; Mac in front → banner; Mac not in front → notification; the active session in front → none, but **not** in front → notification, since nobody is looking at it. Text: "‹session› needs input" and "‹session› finished", with the host's name below.
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement. Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Focus.** A Mac app that is not in front has no focused session in `SessionStates`, so the active one can alert too.
- [ ] **Step 6: Wire up.** Tapping a banner or notification opens the session. A new banner replaces the old one; it hides after 5 seconds. Ask for notification permission on the Mac at the first alert, not at launch.
- [ ] **Step 7: Background stream.** The Mac calls `EventStream.start(background:)` whenever it moves to or from the front.
- [ ] **Step 8: Commit** `feat(apple): alerts`.

### Task 14: Create, rename, kill

**Files:**
- Create: `ManageSessions.swift`; test `ManageSessionsTests.swift`

- [ ] **Step 1: Write failing tests**: an invalid name disables Create and shows the web's hint; a hub 400 message is shown word for word and the form keeps its contents; a created session opens; renaming updates the open tab at once; a kill that returns 404 counts as done; killing closes the tab.
- [ ] **Step 2: Implement.** Create asks for server, name, and optional folder and command. Rename and kill are in the row's swipe and context menus and the tile's menu. Kill confirms: "Kill ‹name›? This ends the session on ‹host› for everyone."
- [ ] **Step 3: Run** the gate. **Step 4: Commit** `feat(apple): manage sessions`.

### Checkpoint 2

- [ ] **Step 1:** With `dev-hub.sh`, the Mac app and an iPhone simulator on one session, walk done item 4 step by step, reading real sizes from tmux after each step. Include killing the simulator app while it holds the size.
- [ ] **Step 2:** Run `/multi-review --codex` on the phase; fix, rerun the gate.
- [ ] **Step 3: Owner** confirms done items 4 and 6. Merge to `main` and push.

---

## Phase 3: Files

### Task 15: Uploads

**Files:**
- Create: `Attachments.swift`; test `AttachmentsTests.swift`

**Interfaces:**
- Produces:
  - `HubClient.upload(file: URL, name: String, serverID: String, progress: @Sendable (Double) -> Void) async throws -> UploadResponse`
  - `@MainActor @Observable final class Attachment` with `name`, `state` (`preparing, uploading(Double), uploaded(path: String), failed(String)`), `retry()`, `cancel()`
  - `messageText(_ text: String, paths: [String]) -> String`

- [ ] **Step 1: Write failing tests.**
  - `messageText("look", ["/a", "/b"]) == "look /a /b"`; with empty text, `"/a /b"`.
  - The body is the file's bytes, `name` is escaped, and the CSRF token is present.
  - 404 → "Update AgentMon to send files"; 501, 413 and 504 → the hub's message; a file over 50 MB fails before sending, with "file is larger than 50 MB".
  - HEIC becomes JPEG with a `.jpg` name and the right way up; PNG bytes are unchanged.
  - A failure keeps the attachment, and `retry()` sends it again.
- [ ] **Step 2: Run.** Expected: FAIL. **Step 3: Implement** with `uploadTask(with:fromFile:)`, so nothing is loaded into memory, a 5-minute timeout, and ImageIO for conversion. **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(apple): upload files`.

### Task 16: Attaching files

**Files:**
- Modify: `MessageBox.swift`, `Workspace.swift` (`Draft.attachments`), `TerminalPane.swift`, `KeyRow.swift`
- Create: `Platform/FilePickers.swift`; test `DraftTests.swift`

- [ ] **Step 1: Write failing tests**: Send is disabled while an attachment is uploading or failed; after sending, text and attachments clear; when sending fails, both stay; attachments belong to one session's draft and upload to that session's server.
- [ ] **Step 2: Implement** the + button (photos, camera, files), pasting an image, and dropping onto a session. In the message box they become chips with a thumbnail, progress, remove and retry.
- [ ] **Step 3: Terminal focus and Mac.** Pasting an image or dropping a file onto a terminal uploads it and types the path and a space, without Return. A small progress label shows on that tile; a failure stays there with Retry.
- [ ] **Step 4: Check** all three platforms with `dev-hub.sh`: the file is on disk with the same checksum.
- [ ] **Step 5:** Run the gate, then `/multi-review --codex` on the phase. **Step 6: Commit** `feat(apple): send files to a session`. The owner confirms done items 9 and 10. Merge and push.

---

## Phase 4: Code-block copy

### Task 17: Detection

**Files:**
- Create: `CodeBlocks.swift`, `Tests/AgentMonCoreTests/Fixtures/*.ansi`, `CodeBlockTests.swift`

**Interfaces:**
- Produces: `struct Cell { text: String; width: Int; foreground: CellColor }`, `struct CellRow { cells: [Cell]; isWrapped: Bool }`, `struct CodeBlock: Equatable { rows: Range<Int>; text: String }`, `codeBlocks(in rows: [CellRow]) -> [CodeBlock]`

- [ ] **Step 1: Capture fixtures** with `tmux capture-pane -p -e -J -S -` from Claude Code in a scratch folder, using invented content: untagged blocks; Go, Python, JSON and shell blocks; inline code at the start of a line; a table; a long wrapped line; a block at the top of the scrollback; the light theme; a diff from an edit; a tool-output block; a Codex screen. Read every fixture before committing: no host names, user names, paths or private text.
- [ ] **Step 2: Write a failing test per fixture** naming the exact block texts expected, or none. Inline code, tables, diffs, tool output and the prompt box give none. Load fixtures through SwiftTerm's `HeadlessTerminal`, so real cells are tested.
- [ ] **Step 3: Implement** the brief's §5.4 rule, adjusted to what the captures show for tagged blocks and themes. Two-space indent removed, inner indent kept, trailing spaces trimmed, wrapped rows joined. When a case is ambiguous, show no button: a missing button is better than a wrong copy.
- [ ] **Step 4: Run** the tests. Expected: PASS. **Step 5: Commit** `feat(apple): find code blocks`.

### Task 18: Copy buttons

**Files:**
- Create: `CodeBlockOverlay.swift`; modify `TerminalPane.swift`, `Platform/TerminalHost.swift`

- [ ] **Step 1: Implement.** Rows come from `terminalContentSnapshot(region: .viewport)`, widened to whole blocks that start or end off screen. Recompute 200 ms after output or scrolling stops, only for `claude` panes on screen with the setting on. A 30×26 button with a 44-point touch area sits at each block's top right and follows scaling. Copying gives a haptic and "Copied".
- [ ] **Step 2: Test**: Codex and shell panes give no buttons; the setting off gives none; a block taller than the screen copies whole; a button never covers the active selection's handles.
- [ ] **Step 3:** Run the gate, then `/multi-review --codex` on the phase. **Step 4: Commit** `feat(apple): copy buttons on code blocks`. The owner confirms done items 7 and 8. Merge and push.

---

## Phase 5: Finish

### Task 19: Settings, menus and accessibility

**Files:**
- Create: `SettingsView.swift`, `Platform/Menus.swift`; modify views as needed

- [ ] **Step 1: Settings** (spec §6.6): every value from Task 10's `Settings`, the hub address, and sign out. Font size applies at once and refits sessions. The Mac uses the standard Settings window.
- [ ] **Step 2: Mac menus** list every command with its shortcut: New Session ⌘N, Close Tile ⌘W, Sidebar ⌃⌘S, Grid ⌘G, Focus ⇧⌘F, Maximize ⇧⌘M, Next Waiting ⌘J, Bigger/Smaller Text ⌘+/⌘−, Session 1–9 ⌥1–⌥9, and Copy, Paste, Esc ⌘. and Newline ⇧↩. Test that no two share a shortcut.
- [ ] **Step 3: Accessibility.** Rows, tiles and tabs read "‹name›, ‹status›, ‹host›". Icon buttons have labels. Status also has text or a distinct shape. Chrome follows Dynamic Type; the terminal uses its own size. Reduce Motion removes the layout animations. Run Xcode's accessibility audit in a UI test on each screen.
- [ ] **Step 4: Run** the gate. **Step 5: Commit** `feat(apple): settings, menus and accessibility`.

### Task 20: README, TestFlight and final review

**Files:**
- Create: `apple/README.md`; modify `README.md`, icons in `Assets.xcassets`

- [ ] **Step 1: README**: building, `Local.xcconfig`, `dev-hub.sh`, the gate, hub and agent versions needed, and TestFlight steps for the owner. Link it from the main README.
- [ ] **Step 2: Archive** for iOS and macOS with the owner's signing. The owner does the App Store Connect steps.
- [ ] **Step 3: Full check**: the Apple gate, all UI tests, `make test`, and the web gate, to show nothing else moved.
- [ ] **Step 4:** Run `/multi-review --codex` over the whole change since Task 1. Fix, rerun.
- [ ] **Step 5: Owner** walks all 11 done items on real devices. Record the results in `docs/superpowers/native-app-acceptance.md`.
- [ ] **Step 6:** Merge to `main`, push, and check the CI result.
