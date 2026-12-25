# Native app acceptance

Spec: [`2026-12-22-native-app-design.md`](specs/2026-12-22-native-app-design.md), section 11.

"Automated" means a test in this repository covers it, run on the iPhone Duo, iPad Pro 11-inch and iPhone 18 Pro
simulators against a throwaway hub, agent and tmux server. "Left" needs a person, a real device or a real host.

| # | Done means | Automated | Left | Owner's result |
|---|---|---|---|---|
| 1 | Keyboard and key row always appear; the keys work in Claude Code | `KeyboardTests`: the row comes with the keyboard, every key arrives as the right bytes. Folding and unfolding the Duo: `NarrowTests` | Try the keys in Claude Code on the Duo, folded and unfolded | |
| 2 | iPad: 20 keyboard rounds never shift the layout | `KeyboardTests.testTheTerminalComesBackToWhereItWas`; a long message leaves the terminal its size | Repeat on the iPad | |
| 3 | Hardware keyboard on iPad and Mac | iPad: ⌘., Ctrl+C, ⌘V, ⌥1 and the menu shortcuts. There is no key row with one connected (a simulated one), and Tab and ⇧Tab in the message box reach the session. ⌘C and the Mac: only the key mapping, in unit tests | A real keyboard on both: Return, Shift+Return, and Esc in the message box above all, since the simulator can't send them. iPad: connected and disconnected while typing, the key row goes and comes back | |
| 4 | Two devices: the one in use takes the size, and gives it back | Size rules in unit tests against recorded connections; the agent's part in Go tests | Mac grid and Duo on the same session | |
| 5 | Current within 2 seconds after 10 minutes in the background | Reconnecting in unit tests | On a device | |
| 6 | A session that needs input shows it, with an alert | `ManageTests.testABannerOpensItsSession`; alert rules in unit tests | Notifications on the Mac | |
| 7 | Selecting and copying on a Claude Code screen | Copying a selection, in unit tests | On a device | |
| 8 | Code-block buttons copy exactly the block | Captures of Claude Code in both themes, tagged and untagged; `AttachTests.testACodeBlockIsCopied` | A look at everyday output | |
| 9 | A screenshot from each device can be opened by Claude | Photo and pasted image: `AttachTests`; the file reaches the host | Ask Claude to open one; drag a file from Finder; the camera | |
| 10 | A multi-line message arrives as one, also after a reconnect | Tried with Claude Code 2.1.357 and Codex 0.178.0: one submission each time | Send one from a device | |
| 11 | The sharing rule holds and all platforms build | `apple/scripts/check.sh`; the sharing rule also in CI | | |

Also left: the tmux measurements of spec section 7.2 on a production host, whose tmux may be another version.

## Decisions made while building

Each names what it costs if it turns out wrong.

- **Setup:** work in the main checkout on feat/native-app, no worktree — the plan names this branch and nothing else is running here — cost if wrong: main checkout is busy while this runs
- **Setup:** phase merges to main and pushes wait for the owner's confirmation at each checkpoint — the plan gates them on device checks — cost if wrong: a short wait
- **Task 1:** Info.plist, Info-Debug.plist and entitlements live in apple/Config, not App/ — a synchronized folder would bundle them — cost if wrong: none
- **Task 1:** sandbox rights come from build settings; the entitlements file only adds the keychain group — cost if wrong: none
- **Task 1:** check.sh runs tests and both builds in parallel with separate build folders — same checks, 26 s — cost if wrong: more disk
- **Task 1:** dev-hub.sh also writes a `status` helper, to drive blocked/working/done — needed by Tasks 9-13 — cost if wrong: none
- **Task 2:** textFrames also drops C1 controls (U+0080-9F), not just C0+DEL — U+009B is an 8-bit CSI, same risk as ESC — cost if wrong: none, they are never real text
- **Task 2:** controlBytes leaves a non-ASCII first character as text (web masks it to garbage) — cost if wrong: none
- **Task 3:** request(path:) takes a list of segments, not a string — pane ids hold "%", names could hold "/" — cost if wrong: none
- **Task 3:** redirects are refused — the hub never sends one and URLSession would forward the hand-written cookie — cost if wrong: a hub behind a redirecting proxy shows "error 302"
- **Task 3:** HubAddress has its own file and errors (.invalid, .insecure) — cost if wrong: none
- **Task 4:** EventStream takes a third callback, onUnauthorized, and forgets the token itself — the plan names the behaviour but no way to report it — cost if wrong: none
- **Task 4:** SessionStates gains reset() and alertOnDone — sign-out and the setting need them — cost if wrong: none
- **Task 4:** the wait between attempts is one small shared type (Retry.swift) used by streams and terminals — cost if wrong: none
- **Task 6:** no listing is requested right after open when a size was just sent — it could be answered before tmux applies the size and flash the old one — the 5 s loop covers it — cost if wrong: 5 s later update
- **Task 6:** repaint from a snapshot on any size change learned from a listing, including when the other device leaves — output drawn at the old size is garbled either way — cost if wrong: one extra short connection
- **Task 6:** an older list that arrives after a newer one is ignored — reproduced by aSlowOlderListNeverReplacesANewerOne (it would end a session just opened) — cost if wrong: none
- **Task 6:** Fleet.track(session) links lists to open terminals; onUnauthorized added — cost if wrong: none
- **Task 7:** links in terminal output open only when http(s) — the program picks the address — cost if wrong: other schemes don't open
- **Task 7:** a font change repaints from a snapshot, because SwiftTerm reflows before its frame is corrected — cost if wrong: one short connection per change
- **Task 7:** "Connecting/Reconnecting" waits 0.4 s before showing, so taking the size does not flash — cost if wrong: none
- **Task 8:** MessageBox.swift lives in Platform/ — it wraps a UITextView, and the Mac has none — cost if wrong: move it
- **Task 8:** appCommand takes the digit-row position and characters instead of a raw key code, which differs per platform — cost if wrong: none
- **Task 8:** pastes and shortcuts go through one InputRouter that knows the active session — cost if wrong: none
- **Task 8:** the key row shows only with the keyboard, as spec 7.1 says, though the mockup draws it in the message box — cost if wrong: owner may want it always visible
- **Owner, 2026-12-23:** no key row while a hardware keyboard is connected, not even if the on-screen keyboard is brought up — cost if wrong: Esc, Tab and Ctrl then come only from the hardware keyboard
- **Task 8:** our own tap recognizer focuses the terminal, because SwiftTerm hands the first tap to mouse-tracking programs without showing the keyboard — cost if wrong: that tap also reaches the program
- **Task 9:** the UI tests relaunch the app after sign-in, because the system's Save Password sheet freezes when tapped mid-fade — cost if wrong: none
- **Task 9:** -steadyCursor launch argument, for UI tests only (XCTest waits for a blinking cursor for ever) — cost if wrong: none
- **Task 9:** the key row's owner resigns directly (SwiftTerm's canPerformAction makes sendAction skip it); hide key pinned at the right edge — cost if wrong: none
- **Task 10:** Arrangement has no payload; the maximized/focused session is always the active one, so the two can't disagree — cost if wrong: none
- **Task 10:** tiles hidden behind a maximized one keep their connection and size, so Grid returns exactly as it was — cost if wrong: their sizes aren't given back while maximized
- **Task 10:** on the narrow home screen three recent sessions stay connected, leaving the fourth connection for the preview — cost if wrong: none
- **Task 10:** Workspace owns which session counts as seen/focused (none on the home list or when the Mac app isn't in front) — cost if wrong: none
- **Task 10:** home always puts blocked first (spec 6.4); the blockedFirst setting only affects the sidebar — cost if wrong: owner may expect it to affect both
- **Task 10:** Settings.usesLightTerminal is a Bool rather than a theme name; there are two themes — cost if wrong: small change
- **Review 1:** no separate validator agent; each behavioural finding is reproduced with a failing test instead (owner's own bar) — cost if wrong: a false positive could be fixed needlessly
- **Task 11:** macOS uses a single Window scene (closing quits) and iOS one scene — connections would outlive a second window — cost if wrong: no two Mac windows side by side
- **Task 11:** ⌘. arrives as Escape from the system on iPad and is mapped back; Return as a hardware key can't be sent by XCTest, so it needs a real keyboard check — cost if wrong: Return on a hardware keyboard untested
- **Task 11:** terminals have an 8x6-point margin and xterm.js's 16 colours — text touched the tile's edge, and the web looks like that — cost if wrong: two columns fewer
- **Task 11:** with the keyboard up in Focus the rail moves up with the tile — cost if wrong: hide the keyboard to reach the top of the rail
- **Task 11:** MacLook/Explore are scratch tools, not committed; the Mac app was checked by rendering its window off screen (display asleep) — cost if wrong: Mac details need the owner's eye
- **Review 1:** the review of the fixes happens in Checkpoint 2, whose range includes commit dd6a065 — one pass instead of two over the same code — cost if wrong: a bad fix is found an hour later
- **Task 12:** the home preview is text (last 6 lines with words, 13 pt), read from a watched terminal — a 120-column terminal scaled to a phone is unreadable — cost if wrong: no colours in the preview
- **Task 12:** the tab bar moves by swiping to the neighbour and follows the active tab; it doesn't scroll freely — both can't own a horizontal drag — cost if wrong: a far tab takes several swipes or the list
- **Task 12:** the limit of 4 connections is tested in WorkspaceTests with recorded connections, not read from the hub's log, which doesn't list them — cost if wrong: none known
- **Task 13:** no alertPlan function or Haptics.swift — in front means banner, behind means notification, the focus rule already covers the active session, and SwiftUI has haptics built in; the listed cases are tested through AppModel — cost if wrong: none known
- **Review 2:** no separate validator — the reviewers reproduced most findings themselves and every behavioural fix has a test that failed first — cost if wrong: an unneeded fix
- **Review 2:** the home card shows the question from its top edge, up to 14 lines, instead of the last 6 — six lines could hide the command being approved — cost if wrong: a taller card
- **Review:** deslop runs once, over the whole branch, after the final review — it sweeps the same lines, and the later phases still change them — cost if wrong: none
- **Task 16:** only UI tests on the iPhone and iPad simulators and unit tests for the Mac pasteboard; dragging from Finder needs a human check on the Mac
- **Task 16:** a picked photo is named photo.<type>, since the picker does not give its name without asking for access to the library — cost if wrong: less telling names (the agent's file name keeps a timestamp)
- **Task 17:** detector fixtures and tests live with the UI package's tests — the conversion from the emulator's cells is there — cost if wrong: none
- **Task 17:** where Claude may have broken a long line to fit the width (it leaves no trace), the button offers "wrapped lines joined" and "as shown" instead of being left out — cost if wrong: one more tap on those blocks
- **Task 17:** tagged blocks with no coloured word (e.g. `git status`) are told from prose by how they read (no capitalised first word, no closing full stop, no list mark) — cost if wrong: now and then a button on a line of prose, or none on a block
- **Task 17:** no Codex fixture — buttons are for Claude panes only, which is tested instead
- **Task 18:** buttons stay at the pane's right edge as in the mockup, and move down or are left out rather than cover each other
- **Task 18:** a question from Codex starts at "Would you like to …" on the home card, because Codex 0.178.0 draws no line above it — cost if wrong: the last six lines, marked as cut
- **Task 19:** the accessibility audit in the UI tests checks contrast, hit areas, descriptions and traits, not text sizes — bars of a fixed height (tiles, tabs, keys, message box) stop growing at the largest ordinary size, so the audit always reports them; the largest sizes were checked by eye — cost if wrong: someone using the largest accessibility sizes finds small text in the grid
- **Task 19:** the terminal keeps catching Esc, New Line, Copy and Paste itself on iPhone and iPad, so the iPad's menu lists only the other commands — two owners of one shortcut would fight — cost if wrong: those four are missing from the iPad's shortcut list
- **Task 19:** Close Tile is off when no session is open, so ⌘W never closes the main window — closing it quits the app — cost if wrong: ⌘W does nothing on an empty window
- **Final review:** every link in a terminal shows its address and asks before it opens — invisible text can make an ordinary-looking link lead elsewhere — cost if wrong: one more tap per link
- **Final review:** the message box keeps the room of one line and grows over the terminal — taking room from the terminals resized every real session on screen while a message was written — cost if wrong: a long message hides the terminal's last lines
- **Final review:** drafts survive an expired sign-in, which every hub restart causes; they go when the owner signs out, or when their session is killed, or has ended and is closed — cost if wrong: text for an ended session is lost
- **Final review:** the answer keys on the home card wait until one second after the question is drawn over the current connection — cost if wrong: a short wait after a reconnect
- **Final review:** terminal text never gets closer to its background than a contrast of 1.5 — a program could otherwise hide text that a copy button copies — cost if wrong: very faint text looks slightly stronger than intended
- **Final review:** Option+1–9 keep picking tiles, as the spec asks — cost if wrong: on a keyboard layout where they type @, [ or |, a terminal can't be given those from a hardware keyboard
- **Final review:** the hub must keep the default name of its session cookie; the README says so — cost if wrong: such a hub can't be signed in to
- **Final review:** Info.plist and Info-Debug.plist stay two files — they share one key, and one preprocessed file needs more settings than it saves — cost if wrong: a new key may be added to only one
- **Final review:** a sent message leaves the box at once — the hub never confirms what is typed, and sending again by itself could answer an agent twice — cost if wrong: a message sent in the up to 25 seconds before a dead connection is noticed is lost

## Known small gaps

Found in review and left as they are.

- An offline launch with a pending mandatory password change skips that screen until the next online launch.
- Retry on a dropped or pasted file that the system could not hand over fails again; remove it and drop it again. Removing a file while the system is still handing it over leaves a temporary copy until the system clears it.
- A file that failed to upload when the sign-in expired must be removed and added again.
- A crafted HEIC image with huge dimensions can use gigabytes of memory when attached.
- On the Mac, ⌘W with the New Session form open closes the tile behind it.
- For up to a minute after a connection drops without closing, a session whose window changed size meanwhile can stay scaled until it is touched: the hub still counts this device's old connection.
- A session switched from a conversation to the terminal takes its size only with the next tap or key if the listing right after the switch is late or fails.
- Changing between front and background while the status stream is still connecting can leave a short gap in status, and a session that appears while an older listing is on its way can lack its status for up to five seconds.
- Output during a repaint (at most 10 seconds) stays in memory until the next one.
- Killing a session that another device renamed at that moment closes its tab although it runs on; it stays in the list.
- The answer keys on the home card stay ready when a new question replaces the old one in the same session, so a key pressed in that very moment answers the new one.
- Drafts kept over an expired sign-in are shown to whoever signs in next to the same hub in the same run of the app. A draft left on a closed tab can meet a new session with the same tmux id after tmux itself has restarted.
- `dev-hub.sh` ends any tmux server on the socket name `agentmon-dev`, also one started by hand.
- The camera has its own JPEG step beside the shared one, and the modifier-key mapping is written once for the Mac and once for iOS.
- Versions of SwiftTerm and the packages it brings were not checked against a list of known vulnerabilities.
