# Conversations app: where it stands

State on 26 Dec 2026. The plan (`plans/2026-12-23-conversations-app.md`) is finished, and so are
the changes asked for in the first days of use. The design is in
`specs/2026-12-23-conversations-design.md`.

## Open

- **A Mac as a host.** On hold until asked for; section 7 of the design. The agent already builds
  and runs on a Mac. Missing:
  - An installer. The one the hub serves (`hubd/internal/api/install.sh.tmpl`) is for Linux with
    systemd, and only Linux agents are built. Wanted: no sudo, everything in `~/.agentmon`, started
    at login inside the login session (Claude's sign-in is in the keychain), sessions survive an
    update, and the hub also serves an Apple silicon build.
  - A way for the hub to reach it, as the hub connects to the agent. When last tried, from another
    network over a VPN, the Mac did not answer the hub; the cause was not looked for. Try to let
    the hub through first. The agent connecting to the hub instead would work anywhere, but is more
    to build.
- **iPhone 18 Pro.** The app has not been installed on it yet.
- **Usage ring.** It shows the last number of the active conversation. It could show the newest of
  all open ones, but only if all hosts use the same accounts. Offered, not answered.
- **Tables on iPad and iPhone** are still a grid of separate texts, so a selection ends at them. On
  a Mac they are part of the text (`AgentMonUI/Platform/TextTable.swift`).

## Not checked

- By hand on real devices: hardware keyboard, dictation and autocorrect, VoiceOver, four busy
  conversations at once, the terminal's size with two devices, selecting across a table on the Mac.
- The small changes after 42a8f37 had tests, but no multi-review.
- The licence texts of paseo and t3code were not compared with ours.

## Known limits

Decided or accepted. Raise one again only if it gets in the way.

Messages:
- A message in flight when the connection drops is lost if the host never got it and the box holds
  another text by then.
- A message that was read can come back after a replaced host process and a `/clear`.
- One refused while the next is on its way leaves both texts in the box.
- After a failed switch the text is in the box, and may still be with the host.
- A message that is steered but unread, then `/clear` and Stop within one turn, goes to the new
  conversation, after those sent later.
- The iPad once showed three read messages as pending. The likely cause is an old screen from
  before it reconnected, which now says so in yellow. Not proven: if it happens without that line,
  look again.

Conversations:
- One that can't connect can't be restarted or switched.
- Requests over 5,000 lines, 400 KB or about 120 files can only be refused.
- Changes in the last 3 seconds or so before an agent restart can be lost.
- `/model` and `/effort` typed in a Codex conversation go as plain text; the menu works.
- An open conversation keeps the old program after an agent update until "Restart conversation".
- "Needs you" counts from when the device saw it.

List and text:
- A fling stops where older messages are loaded.
- Dragging the keyboard down stops following the latest message.
- With the keyboard up, the very first messages of a long conversation that is open alone are only
  reached once it is closed.
- Code, quotes and tables over 300 cells end a selection. A copied quote keeps its Markdown marks.

Terminals:
- Keys typed while one says "Reconnecting…", or in the moment of a switch, are lost.
- A device within one row or five columns is not taken over from.
- The web UI wraps wrongly while the app holds the size.
- A program that hides its cursor at the top keeps text at the bottom behind the on-screen keyboard.
