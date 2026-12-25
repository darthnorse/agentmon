# AgentMon native app for iPhone, iPad and Mac

Status: waiting for the owner's approval.

Sources: the owner's brief (`ios-app-brief.md`, kept beside this repo), the approved mockup (https://claude.ai/artifact/T2nRwyHQyeqzneWqLxuuDT, page "B, with Mac"; private to the owner), and the conversation that followed. **Where this document and the brief differ, this document wins.** The brief stays the reference for the hub API (§4), key bytes (§5.1), hardware keys (§5.3), code-block detection (§5.4) and reconnecting (§7).

Marks used below: **[Owner]** was decided by the owner. **[Call]** was decided while writing this and is open to correction.

## 1. Why

The owner runs many Claude Code and Codex sessions on several Linux hosts and drives them from AgentMon. The web app fails them on Apple devices:

- the extra-keys bar does not appear on the iPhone Duo;
- on iPad the page scrolls out of view and stays there until the app is quit;
- copying text is awkward.

The Claude app showed how much better a native app feels, but it does not suit watching many sessions at once. This app should be better than both the web app and a plain terminal.

## 2. Goals, non-goals, anti-goals

**Goals**

1. Watch and drive many sessions at once, with reliable keys, scrolling and copying.
2. One product on iPhone (including the folding Duo), iPad and Mac.
3. **As much shared code as possible across the three. This is a hard requirement. [Owner]**
4. Send files and images to a session.
5. Look and feel like a modern Apple app, not a wrapped web page. The UI is a clean slate; the backend is not. **[Owner]**

**Non-goals for this version**

- Orchestrator, epics, usage and cost views, server approval, audit log, multi-user.
- A chat view built from Claude and Codex conversation files. This is the agreed next project after this version, because it is the only way to give each device its own text width on one session. **[Owner]** Keep the message box, tabs, session list and uploads independent of the terminal view so it can reuse them.
- Alerts while the iPhone or iPad app is closed. These need hub work and get their own design later.
- Tap-to-copy for links and paths, and clipboard writes from terminal programs (brief §5.4 items 4 and 5).
- Uploads in the web app, and downloading files from a host.
- Android, Windows, Linux, or an App Store release.

**Anti-goals: any of these is a failure even if everything else works**

- The layout ends up shifted or stuck after using the keyboard.
- The key bar is missing when the on-screen keyboard is up.
- The Mac app feels like an iPad app in a window.
- Platform-specific copies of logic that could be shared.
- Existing web app behaviour or existing endpoints break.

## 3. Constraints

- Raw terminal only. No agent-specific parsing, except the display-only code-block detector.
- Terminals are shared tmux sessions, so the app's size changes are visible to everyone attached.
- Minimum iOS/iPadOS 27 and macOS 27. **[Call]** The owner's devices run it, and the Duo needs 27.1.
- HTTPS hub addresses only. **[Call]** The production hub sits behind Caddy with a real certificate.
- The session token lives in the Keychain. It is never logged or written to preferences.
- Four small, additive server changes are in scope (§8). Nothing existing changes meaning, and the web app behaves as before.
- Repo rules apply: conventional commits with no AI trailer; `web/src/lib/contracts.ts` mirrors Go types; the hub deploys before the agents.

## 4. Approaches considered

| | What it is | Trade-off |
|---|---|---|
| **1. One SwiftUI app for all three. Chosen. [Owner]** | One multiplatform target using SwiftTerm, which has native iOS and Mac views over one core | A thin input layer is written twice |
| 2. iPad app on the Mac through Catalyst | Slightly more sharing | Keyboard, menus and windows feel like an iPad |
| 3. Separate Mac app on a shared core | Most native | Fails the shared-code requirement |

React Native and Flutter were ruled out: they put another layer between the user and the keyboard, which is what fails today.

## 5. Structure

Everything lives in `apple/` in this repo. **[Call]**

- **`apple/AgentMonKit`** is a Swift package with two libraries:
  - **Core** has no UI: hub client, login and token storage, event stream, terminal connections, session state, open sessions, grid arithmetic, key bytes, uploads, code-block detection, settings.
  - **UI** is SwiftUI: every screen, the grid, sidebar, tabs, message box, key row, colours and type.
- **`apple/AgentMon`** is the Xcode project with one app target for iOS, iPadOS and macOS. It holds the entry point, icons, entitlements and the platform layer.

**The sharing rule.** `#if os(...)`, UIKit and AppKit may appear only in `apple/AgentMonKit/Sources/UI/Platform/` and in the app target. That covers:

- the wrapper around SwiftTerm's view (`UIViewRepresentable` / `NSViewRepresentable`);
- the bar attached to the iOS keyboard;
- hardware key handling;
- Mac menus and window setup;
- clipboard and haptics.

A small script checks this rule, and both platforms must build at every checkpoint. Layout depends on available space, not on device names, orientation or screen size.

**Dependencies.** SwiftTerm only, pinned to an exact release. Networking uses Foundation.

**Signing.** Team and bundle identifiers live in an untracked local config file, with a tracked example, because the repo is on GitHub. **[Call]**

**Installing.** From Xcode during development, then TestFlight for all three platforms. **[Call]** The owner does the App Store Connect steps.

## 6. What the user sees

Layout and visual style follow the mockup. The rules that matter:

### 6.1 Look

- Neutral dark interface. Colour only ever means status: red needs you, amber working, blue done, grey idle, hollow grey unknown.
- "Needs you" is deliberately quiet: a dot and small red text. No red frames, tinted headers or pulsing. **[Owner]**
- A white ring marks the session receiving input.
- The app chrome is dark only in this version; the terminal has dark and light themes. **[Call]**
- VoiceOver labels state the session name and status, and status is never shown by colour alone.

### 6.2 Open sessions

The grid's tiles and the iPhone's tabs are the same thing: this device's list of **open sessions**, in the user's order, remembered between launches. Tapping a session in the sidebar or list opens it. Closing a tile or tab only closes the view; the session keeps running. An open session follows a rename.

There is one entry per tmux pane, identified by server, target and pane, as in the web app.

### 6.3 Wide layout: iPad, Mac, unfolded Duo

- **Sidebar**: sessions grouped by host, with search, status and Claude/Codex tags. One button shows or hides it. On the Mac and an iPad on its side it stands beside the windows, and the choice is remembered. On the unfolded Duo and an upright iPad it slides over them, which keep their sizes, and closes once a session is chosen. **[Owner]**
- **Bar**: the system's, on the line of the clock, with the content running up behind it. It always names the active session, and that name is its menu. One button holds Grid and Focus. On the Mac the same things stand in a bar of our own, in the title bar's place. **[Owner]**
- **Grid**: balanced, using `rows = ceil(n / maxCols)` and `cols = ceil(n / rows)`, with 3 columns at most by default. Four sessions make 2×2. The unfolded Duo uses 1 column for two sessions, so they stack.
- **Many sessions**: tiles never get shorter than 12 terminal rows. Past that the grid scrolls vertically instead of squeezing the real sessions. Tiles scrolled out of view stay connected, and Option+1–9 scrolls to its tile. **[Call]**
- **Maximize**: any tile can fill the grid area. **Grid** returns to the grid exactly as it was. **[Owner]**
- **Focus**: one large session with the others in a side rail. Tapping one in the rail swaps it in.
- **Jump button**: a neutral pill with a red dot and the name of the longest-waiting blocked session. Hidden when nothing is blocked.

### 6.4 Narrow layout: iPhone, folded Duo

- **Sessions** is the home list, grouped by host. Blocked sessions come first. The top one shows a live preview of its last lines with quick keys (1 2 3 ↑ ↓ Return Esc), so it can be answered without opening it.
- **Session** is full-screen, with tabs across the top showing a status dot and name. Tap a tab or swipe the tab bar to switch. **[Owner]** There is no separate "needs you" control because the dots show it.
- iPhone landscape uses the same layout. **[Call]** This replaces the brief's landscape grid, whose tiles would be too small to read.

Folding or unfolding the Duo switches layout in place. The active session, drafts and connections survive.

### 6.5 Managing sessions

Create (server, name, optional folder and command), rename, and kill with confirmation, following brief §4.2 and §6.3.

### 6.6 Settings

Terminal font size and theme per device, maximum grid columns, alert when done, blocked-first sorting, code-block copy buttons, hub address, sign out.

## 7. Behaviour

### 7.1 Typing

Two ways to type, both always available on iPhone and iPad:

- **Message box** (native text field). Autocorrect, dictation and normal editing work. It names the session it will send to. Drafts are kept per session until the app quits. On the on-screen keyboard Return adds a line and the button sends; on a hardware keyboard Return sends and Shift+Return adds a line. **[Call]**
- **Straight into the terminal**, by tapping the terminal or the button beside the message box. Autocorrect, smart punctuation and prediction are off.

The key row (Esc, Tab, ⇧Tab, Ctrl, arrows, newline, copy, paste, hide keyboard) is attached to the on-screen keyboard in both cases and always acts on the active session. Attaching it to the keyboard is what guarantees it appears. Ctrl is sticky, as in brief §5.2.

**Mac**: typing goes straight into the active terminal. No message box and no key row. **[Call, shown to the owner]**

Hardware keys follow brief §5.3 on iPad and Mac, including Option+1–9 to pick a tile and Cmd+. for Esc. The Mac menu bar lists every command with its shortcut.

**Sending text.** One shared function handles messages and pastes:

- If the emulator reports bracketed paste, use it.
- Otherwise send line breaks as LF, never CR.

The second case matters when the host cannot report the mode (§8.3): after a reconnect the emulator would not know that Claude turned bracketed paste on, and a CR would submit half a message. The submitting CR goes in its own frame after the text. Confirm on real Claude Code and Codex sessions that it submits rather than becoming part of the paste, and add a short delay only if that test fails.

Pastes over 200 characters or with line breaks into the terminal ask first. Messages from the message box do not.

**Scrolling.** A swipe, trackpad or wheel scrolls the terminal's history. When the program has asked for mouse input, the scroll goes to the program instead, as in other terminals. Long-press selection on iPhone and iPad, and Option-drag on the Mac, always select text locally. **[Call]**

### 7.2 Session size

**An iPhone and a Mac must be able to stay connected together without upsetting each other's sizing. [Owner]** A tmux session has one size at a time, so on a session open on both, one device sets the size and the other shows that size scaled. Different sessions never affect each other.

**The rule, the same on every device:**

1. **Nobody else is sizing the session**: a view that resizes (table below) fits the session to itself. This is how grid tiles resize real sessions. **[Owner]** It replaces brief §2, §6.2 and definition-of-done item 4.
2. **Another device is sizing it**: it is drawn at its real size, scaled to the view's width, with pinch to zoom on iPhone and iPad. Nothing on it says so.
3. **The device in use takes the size by itself**: it reconnects that terminal, then sends its size. **[Owner]** It replaces a button that did this. It happens at three moments, all acts of the owner, and only for the active session:
   - the session is opened, switched from a conversation to the terminal here, or becomes the active one;
   - its terminal is tapped, clicked or typed into;
   - the app comes to the front with that session on screen.

   No timer, listing or reconnect takes a size from another device, or two devices side by side would fight over it. An act that comes before it is known who holds the size, as just after opening, counts once, for the next listing. While this device has the size as far as it knows, an act does nothing: kept for later, it could take the size back after the owner has gone on to the other device. If another device has just taken the size, the next listing says so (within 5 seconds), and the act after that takes it. The device that lost the size shows it scaled, and takes it back with the next act there.
4. **Leaving gives it back**: closing the session, switching to another tab, or putting the iPhone or iPad app in the background ends the connection that holds the size. tmux then returns to the other device's latest size.

| View | Resizes the real session? |
|---|---|
| Grid tile, maximized, large Focus session, iPhone session on screen | Yes, by the rule above |
| iPhone tabs not on screen, home preview, Focus rail | Never |
| Any pane in a tmux window split into several panes | Never, because the panes would fight over one window size **[Call]** |

A tab that leaves the screen therefore closes its connection if it had sent a size, and may reconnect without one to stay warm.

**While the size is taken** the old connection stays, and goes on drawing, until the new one is open. What is typed meanwhile is held, as the host drops keys it has yet to pass on when a connection ends, and sent once over the new one, after the size. If the new one fails, the old one goes on and gets those keys at once; the size is then not taken before the next act. Only if both are lost are the keys dropped. A click goes out over the old connection, because it names a place in the old picture. Leaving a session ends the connection that holds its size at once.

A pane that is up to one row or five columns smaller than the size sent counts as fitting, since tmux takes those for `pane-border-status` and `pane-scrollbars`. Without that, each listing would say that another device has the size.

**Keeping it correct.** The app refreshes sizes (§8.1) every 5 seconds while in the foreground and applies rule 1 or 2 again. This also covers dropped connections: a reconnect sends no size until the refresh shows nobody else is sizing the session. While another device holds the size, this one still sends its own size changes; tmux ignores them until the size is given back, then uses the latest.

Measured on tmux 3.8 with the hub's settings: a connection that never sent a size does not affect others; a new connection that sends one wins, also while this device's old one is still open, and leaving restores the other device's latest size; an already connected device cannot win by resizing or typing, only by reconnecting; after a drop the size stays with whoever still has one. The hosts may run another version (the code notes 3.5a), so repeat this on one in phase 1.

**The keyboard.** Resizes wait until layout has settled, and the on-screen keyboard never resizes a session. Instead the content moves up so the active terminal's last lines stay visible. That offset is computed from the current keyboard height and is zero when the keyboard is gone, so it cannot get stuck.

### 7.3 Connections

- Follow brief §4.3, §4.4 and §7 for snapshots, reconnect timing, foregrounding and network changes.
- Each on-screen terminal has one connection. In the narrow layout, the 4 most recently used tabs stay connected. The hub allows 32 terminals per user across all devices; on a 429, show "Too many open terminals" on that tile.
- Raise `URLSessionWebSocketTask.maximumMessageSize` to the hub's 32 MiB. The default is 1 MiB, and a full scrollback snapshot can be larger.
- Reset the emulator before each snapshot.
- Terminals that are not active redraw at about 10 frames per second.
- A terminal always shows its condition: connecting, reconnecting, or ended.

### 7.4 Status and alerts

Port the web rules exactly (`web/src/lib/state.ts`, `web/src/store/session-state.ts`), except that idle is grey.

When a session starts needing input and is not the active one, iPhone and iPad show a banner with a haptic while the app is open. The Mac posts a normal notification whenever the app is running and not in front. **[Call]** Tapping either opens the session.

The hub holds back the web app's phone notifications while the user has any live status stream. A Mac app running in the background would therefore silence them, so it says when it is not in front (§8.4).

### 7.5 Copying

- Native selection with the system Copy command. Selection must work while the agent has mouse reporting on.
- Code-block copy buttons follow brief §5.4 item 2: a pure function over the emulator's cells, tested against real captures, Claude panes only, behind a setting that is **on** by default.
- Tables get no copy button. **[Call]**
- Captures come from Claude Code running in tmux on the owner's Mac or a host. They must contain no private content, since the repo is on GitHub.

### 7.6 Sending files

**[Owner: wanted, including the backend work]**

- **Ways in**: the + button (photos, camera, files), pasting an image, dropping onto a session on iPad or Mac.
- **Message box**: the file appears as a chip with progress. Send waits for uploads to finish. The file paths are added at the end of the message.
- **Typing straight in**: the path is typed at the cursor followed by a space, without Return.
- HEIC photos are converted to JPEG first, because agents may not read HEIC. Other files are sent unchanged.
- A failed upload stays visible with its reason and a retry button. Text is never lost.

## 8. Server changes

All four are additive. Old agents and the web app keep working.

### 8.1 Session size and who is setting it

Add optional `width` and `height` in cells to `shared.Pane`, filled from tmux's `pane_width` and `pane_height` in agent discovery, and mirrored in `contracts.ts`. Without them (an agent that has not been updated), previews and rail items show name and status without terminal content, and the app behaves as if no other device is sizing the session.

Add an optional `sizedBy` count to `shared.Session`: how many attached clients are setting its size. It counts the agent's own terminal connections that have sent a size, plus ordinary tmux clients such as an SSH terminal. The agent tracks its own connections rather than reading them from tmux, which lists a control client that never sent a size as 80 columns wide. A device subtracts itself when it has sent a size.

### 8.2 Uploads

`POST /api/v1/servers/{id}/uploads?name=<original name>`, with the raw file as the body, returns `201 {"path": "/home/…/file.png"}`.

- **Hub**: same login, CSRF and authorization checks as other changes, using `terminal.write`, since anyone who can type in a terminal can already create files. Records an audit entry with name and size. Streams the body to the agent without buffering it.
- **Agent**: `POST /uploads?name=…` behind the existing bearer check. Writes to `~/.agentmon/uploads/` (directory 0700, files 0600) and removes the file if the upload fails, so a dropped connection leaves no partial file.
- **Names**: the agent chooses the final name from a timestamp, a random part and the original name reduced to `A–Z a–z 0–9 . _ -`. The original can never select a path, and the result needs no quoting.
- **Limit**: 50 MB, enforced by both, answered with 413. **[Call]**
- **Cleanup**: each upload first removes earlier uploads in that folder older than 14 days. **[Call]**
- **Timeouts**: both servers stop reading requests after 30 seconds and the hub's agent client gives up after 20. Uploads extend the read deadline to 5 minutes for their own request and use a separate client. The global limits do not change.
- **Old software**: an old agent answers 404, which the hub reports as 501 "Update the agent on this server". An old hub answers 404, which the app reports as "Update AgentMon to send files".

No target parameter is needed: the agent runs tmux as its own user, so its home folder belongs to the same user as every session.

**Trade-off.** Files go in the home folder rather than the project, so uploads never appear in git. Claude Code may ask permission to read there; the README will show how to allow the folder once. **[Call]**

### 8.3 Restoring a terminal on connect

Today's snapshot has the screen's text but not the cursor position or modes, so output after a reconnect can land in the wrong place, and scrolling, arrows and paste can misbehave.

With `?restore=1` on the terminal address, which the hub forwards, the agent drops the snapshot's final line break and follows it with escape sequences that restore the cursor position and visibility, application-cursor keys, bracketed paste and mouse reporting. tmux exposes all of these as format variables (checked on 3.8). An older tmux returns an empty value for one it does not know, and that mode is then left unset.

The web app does not ask for it, so its behaviour is unchanged. An old agent ignores the parameter.

### 8.4 Background status stream

`GET /api/v1/events?background=1` streams the same events but does not count the user as present for web push. The Mac app uses it while it is not in front and reopens the stream when that changes. **[Call]**

## 9. Build order

Each phase ends usable, with tests passing and both platforms building.

1. **Core and one terminal.** Sign in, session list, live status, and one solid terminal with full typing on iPhone, iPad and Mac. The keyboard problems are proven fixed here, on the owner's devices, before anything is built on top. Includes session size and restore on connect (§8.1, §8.3).
2. **Many sessions.** Grid, maximize, Focus, sidebar, tabs, home previews, Duo folding, size rules, alerts (§8.4), session management.
3. **Files.** Server endpoint, then the app.
4. **Code-block copy.**
5. **Finish.** Settings, accessibility, Mac menus, README, TestFlight.

**Reviews. [Owner]** Run `/multi-review --codex` at the end of every phase and once over the whole change at the end.

## 10. Testing

- **Core**: unit tests for everything without UI, using the web tests' cases for key bytes, status rules, grid arithmetic and backoff.
- **Connections**: tests against a local fake hub, covering reconnects, large snapshots, sign-out and old-agent answers.
- **Server**: Go tests for each upload rule in §8.2, session size reporting, restore on connect and the background stream, plus `make test` and the web checks.
- **Simulators**: iPhone, Duo folded and unfolded, iPad, and the Mac app, including 20 rounds of opening and closing the keyboard.
- **By the owner on real devices**: the list below.

## 11. Done means

1. iPhone, both orientations, and the Duo folded and unfolded: tapping a terminal or the message box always shows the keyboard with the key row. Esc, Tab, ⇧Tab, arrows, Ctrl-C and newline work in Claude Code.
2. iPad: opening and closing the keyboard 20 times in grid and maximized views never leaves the layout shifted.
3. iPad and Mac with a hardware keyboard: Esc interrupts Claude, Shift+Return adds a line, Ctrl-C works, Option+1–9 picks a tile, Cmd+C and Cmd+V copy and paste.
4. With the Mac grid open, opening one of its sessions on the iPhone fits it to the iPhone, and the Mac shows it scaled. A click or a key there takes the size back, and so does leaving the session or the app on the iPhone, within a few seconds. Two devices side by side that nobody touches leave the size alone. Previews, rail items, tabs off screen and network drops never change a size another device set. With only one device connected, sessions fit it.
5. After 10 minutes in the background, visible terminals are current within about 2 seconds of returning.
6. A session that starts needing input shows it within a few seconds, with an alert if it is not active.
7. Selecting and copying text works on a Claude Code screen.
8. Code-block buttons copy exactly the block, for untagged, tagged and light-theme cases. Codex and plain shells show none.
9. A screenshot sent from iPhone, iPad and Mac can be opened by Claude on the host.
10. A multi-line message arrives as one message, including right after a reconnect.
11. The sharing rule check passes, and all three platforms build from the one target.

## 12. Left to the builder

Type and file names inside the package, state management details, animation, exact spacing where the mockup is silent, preview refresh details, the fake hub's form, and how the Xcode project is created.
