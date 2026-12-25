# Conversations: native Claude and Codex in the grid

Status: approved by the owner on 2026-12-23.

Sources: the conversation with the owner on 2026-12-23, the mockups (https://claude.ai/artifact/N5i1bxBAbUfCzRqeuGRA8R; private to the owner; version B was chosen), and a throwaway test described in §4. This builds on `2026-12-22-native-app-design.md` ("the app design"). **Where the two differ, this document wins.**

Marks: **[Owner]** was decided by the owner. **[Call]** was decided while writing this and is open to correction.

## 1. Why

The app shows each session as a terminal with a message box under it, so there are two places to type, and it is never obvious which one to use. The owner works in at least two sessions side by side every day, often three or four, frequently on one host, and AgentMon is the only way they use their agents.

They want a native way to read, answer and write to Claude Code and Codex, in the grid they already rely on.

## 2. Goals, non-goals, anti-goals

**Goals**

1. A **conversation**: messages, what the agent is doing, approvals and questions, drawn natively and answered in place.
2. Several conversations side by side from any host, **including several on the same host**, with a single-window focus. **[Owner]**
3. A message box in every conversation window, so reading and writing happen in the same place. **One click changes session and starts typing. [Owner]**
4. Exactly one place to type in any window.
5. A session can switch between conversation and terminal, as long as it stays simple. **[Owner]** This also opens sessions that already run in a terminal.
6. Updating the agent never interrupts a conversation.
7. **A Mac can be a host. [Owner]**

**Non-goals for this version**

- Conversations in the web app. It shows the plain record described in §6.5.
- Epic runs. They keep running in terminal sessions, unchanged.
- Agents other than Claude Code and Codex.
- A browser of old conversations. An old one can be opened by resuming it in a terminal session and switching (§5.6).
- Reviewing or editing files and diffs beyond seeing what an agent changed.
- Alerts while the iPhone or iPad app is closed (as in the app design).
- Waking a sleeping Mac, or Intel Macs. **[Call]**

**Anti-goals: any of these is a failure even if everything else works**

- Text reaches a different session from the one it was written in.
- Something is approved that the owner did not press Allow for.
- A message is lost, or silently sent twice.
- A conversation claims to be working or waiting when it is not.
- Existing terminal sessions, the web app or epic runs change behaviour.

## 3. Constraints

- The simplest design that meets the goals. No protection against failures nobody has shown.
- The app will never be published, but **this repo is public**: no private content in code, tests or recordings.
- Code may be borrowed from paseo (Apache-2.0) and t3code (MIT). Copied code keeps its licence notice beside it. **[Owner: borrowing is wanted]**
- The programs are the ones already installed and signed in on each host. AgentMon never handles their credentials.
- Claude's documented way to answer approvals from another program is its official toolkit, which has no Go version. The messages underneath are undocumented and may change (§4, §9).
- The app design's sharing rule, minimum versions and look still apply. So do the repo rules: `contracts.ts` and `Models.swift` mirror Go types, the hub deploys before the agents.

## 4. Approaches considered

| | What it is | Trade-off |
|---|---|---|
| **1. The AgentMon agent runs Claude and Codex itself. Chosen. [Owner]** | Our Go code speaks to both programs directly and the app draws the result | We follow changes in two programs ourselves |
| 2. Switch to paseo | A finished product with conversations | One window at a time on iPad, no grid across hosts. The owner uses the grid daily |
| 3. Run paseo's or t3code's server beside AgentMon | Less code of ours | A second server with its own login and frequent, incompatible releases on every host |
| 4. Read the conversation files and keep typing into the terminal | Least work | Approvals and questions would be guesses about a screen |

**Where a conversation runs.** Each one is a small AgentMon program inside its own tmux session. tmux is hidden plumbing here; the owner never sees it and has no wish to keep it for its own sake. It is kept because it already provides, for every session: independent processes, names, rename, kill, status, alerts, folders and environment, and surviving an agent update. Running conversations inside the agent itself would end them all on every update. Running them as separate background programs without tmux would need a second copy of all of that.

**What the throwaway test showed**, with Claude Code 2.1.355 and 2.1.357 and Codex 0.178.0 and 0.179.0, in plain Go with no helper program:

- On a Mac and on one of the owner's Linux hosts, both programs: replies while being written, allow and refuse a command, a multiple-choice question, stop and carry on, a message sent while working, and resuming after being killed mid-reply.
- On the Mac: four Claude conversations at once, two of them in the same folder, kept working and finished correctly while the connection to them was killed and replaced.
- On the Mac: a Claude and a Codex conversation each switched to the program's own terminal and back, keeping messages written on both sides. Claude's switch happened inside one tmux pane.
- On the Mac: Claude's model and permission mode changed mid-conversation, and it reported its slash commands and models.
- Each Claude uses about 250 MB, the same program as in a terminal. AgentMon's own part uses about 6 MB.

The test code is thrown away. What it taught about the messages is in Appendix A.

## 5. What the user sees

The mockups show the look. The rules that matter:

### 5.1 A conversation window

From top to bottom:

- **Header**: as today's tile header. A window that fills the space has none: no border or margin either, and the bar at the top names the conversation instead. **[Owner]**
- **Messages**, newest at the bottom, at most about 720 points wide:
  - the owner's messages, set apart on the right;
  - the agent's text, formatted: headings, lists, tables, links, inline code, and code blocks with a copy button;
  - **activity**: consecutive steps fold into one quiet line, such as "Read 3 files, edited brief.md". Tapping it opens the steps, with commands, output and changed lines, in a drawer on the right, over the windows; on a narrow screen in a sheet. The messages stay as they are. **[Owner]**
  - helpers the agent starts are one activity line with a count, not a stream of their messages; **[Call]**
  - an **approval** or **question** card, when one is waiting;
  - "Working", with what it is doing now, and how many background tasks run. Pressing it lists them: commands and helpers, how long each has run, a stop button for each, and details with the command and its latest output. Finished ones are listed below. The list and the details use the same drawer. Added at the owner's request on 2026-12-23. Terminal sessions have no such list, as nothing reports their tasks.
- **Message box**: +, the text, the permission mode, model and effort, a ring with how much of the week's usage is gone, and one button that sends, or stops when the agent is working and the box is empty.

Opening a window shows the latest messages. A message sent from here closes the on-screen keyboard, and so does a tap on the messages. **[Owner]** New text keeps the view at the bottom only if it was already there; otherwise a small "Latest" button appears. Scrolling up loads older messages.

Text in messages can be selected and copied. Text size follows its own setting. Every device lays out text to its own width, so none of the size sharing in the app design's §7.2 applies to conversations.

### 5.2 One place to type

| Window | Where typing goes |
|---|---|
| Conversation | Its message box |
| Terminal: plain shells, epic runs, and any session switched to terminal | Straight into the terminal, with no message box |

This removes the message box from terminal windows on every device, iPhone included. **[Call]** The key row and dictation still work there. Sending a file to a terminal moves to the window's menu, and pasting and dropping stay as they are.

### 5.3 Changing session

- **Mac, or iPad with a hardware keyboard**: clicking anywhere in a window selects it and puts the cursor in its message box, or in its terminal. The session shortcuts and the jump button do the same. Dragging to select text, and pressing a button or link, do what they normally do. **[Owner]**
- **On-screen keyboard**: tapping a window selects it. Tapping its message box, or a terminal, also opens the keyboard. Tapping a conversation's messages does not. **[Call]**
- **Shortcuts**: Cmd+1–9 picks a window, everywhere. Option+1–9 keeps working in a terminal, but in a message box it types characters, as Option+2 is @ on some keyboards. **[Call]**
- Each window keeps its own draft and attachments, as now.
- The white ring still marks the selected window.

### 5.4 Grid, focus and narrow screens

The app design's §6.2–6.4 stay: grid, maximize, focus with a rail, tabs on iPhone and the folded Duo, and conversations and terminals mixed freely. Changes:

- Rail items and the home preview show the last message, or the waiting approval or question. The home preview's buttons are the card's own buttons.
- A conversation tile has a minimum height, below which the grid scrolls: header, message box and about eight lines of text. **[Call]**
- When the on-screen keyboard opens, only the window being typed in needs to stay fully visible.

### 5.5 Writing, approving, answering

**Sending**

- Return sends and Shift+Return adds a line on a hardware keyboard. On the on-screen keyboard Return adds a line and the button sends. As now.
- A message sent while the agent works is passed on at once, and the agent reads it after its current step. It appears right away, marked "Read after the current step" until then. There is no queue of our own. **[Call]**
- The text leaves the box only when the host confirms it has the message. If the connection drops first, the text stays, and the app sends nothing again by itself.
- Typing `/` at the start lists the commands and skills that this conversation offers, filtered while typing. **[Call]**
- Files work as now: uploaded first, paths added to the message.
- Esc, or the button, stops the agent. What it had written stays.

**Approvals**

- The card says what the agent wants and shows the exact command, or the file and changed lines. Its buttons are **Allow**, a wider Allow when the program offers one, and **Don't allow**.
- The wider button does exactly what the program's own terminal offers, and says how far it reaches: for example **Always allow in this project** for Claude, which saves the rule where Claude's terminal does, and **Allow for this conversation** for Codex. With several rules on offer, it uses the first. **[Call]**
- Sending a message while an approval waits refuses it and passes on the message as the reason.
- Return never presses a card's button. With a hardware keyboard, Cmd+Return presses Allow in the selected window. **[Call]**

**Questions**

- Options are buttons with their explanations. Several questions, or questions with several answers, get a Send button. An answer can always be written instead.
- A plan waiting for approval is a card with the plan's text and the choices the program offers.

**Any device can answer.** The first answer counts, and the card disappears everywhere.

### 5.6 Conversation or terminal

The window's menu has **Open in terminal**, or **Open as conversation** when it runs Claude or Codex in a terminal. The same session, name and history continue in the other view, for every device.

- Switching stops one program and starts the other, so it is offered while the agent is not working and nothing is waiting. The only exception is the safety net below.
- **Mode and model carry over both ways.** If the terminal's mode is unknown, the conversation starts in the mode that asks first. Switching never loosens what the agent may do by itself.
- **Terminal view ends in a shell**: quitting Claude or Codex there leaves a shell in the same folder, as when they are started by hand.
- "Open as conversation" needs the host's hooks, which tell AgentMon which conversation the terminal is running. Without that the menu item is absent.
- Text typed but not sent in a terminal's own prompt is lost, and so are commands and helpers still running in the background. Switching from a terminal therefore asks first, and says so. **[Call]**
- If Claude or Codex sends something this version of AgentMon does not understand and cannot safely skip, the conversation says so and offers **Open in terminal**. This is the safety net for changes in those programs. It works in every state: after a confirmation it stops the agent's current step first, and starts a new conversation if there is none to resume yet.
- **Restart conversation** is in the same menu, under the same rule. It moves a long-running conversation to the newest AgentMon and Claude or Codex after an update.

### 5.7 Starting one

The new-session form gets a kind: **Claude**, **Codex** or **Terminal**. It offers only programs found on that host. Claude is the default, then whatever was used last. **[Call]** Conversations take a server, a name and a folder; Terminal also keeps the optional command.

The form has a **Permissions** choice for Claude and Codex: **Skips all checks**, which is the default, or **As set on the host**. Each device remembers the last choice for each program. **[Owner, 2026-12-23]** The model starts as the host's own settings say. Both are changed from the message box, for that conversation only. The modes offered are the program's own, including skipping all permission checks, since sessions can run that way today. That one is named plainly, and turning it on from the message box asks first. **[Call]** Whatever the program still asks about in that mode, such as a dangerous command, is shown with the program's own warning and answered by the owner. AgentMon never answers by itself. **[Owner, 2026-12-23]**

Claude asks in a terminal whether a new folder is trusted, but not when another program runs it. The form therefore says that starting an agent in a folder lets the folder's own settings run.

### 5.8 When something goes wrong

- **Lost connection**: messages stay on screen with "Reconnecting". Buttons and sending wait.
- **Claude or Codex ended or crashed**: the conversation stays, says so with the reason, and offers **Start again**, which resumes it.
- **Not signed in, or out of usage**: the program's own message is shown, with Open in terminal, where signing in works.
- **Agent too old**: conversations are not offered on that host. **Hub too old**: the form offers only Terminal.

## 6. How it works

```
app ── hub ── agent ── conversation program (in tmux) ── claude or codex
```

### 6.1 The conversation program

`agentmon-agent` gets a subcommand that runs in the session's only pane. It:

- starts Claude or Codex with pipes, new or resumed by id, in a given mode and model;
- keeps the conversation as a list of items and its status: working, waiting for an answer, done, idle or ended;
- accepts any number of connections on a private socket in the agent user's home folder (folder 0700, socket 0600);
- on every connection sends the current state first, then changes;
- stays when Claude or Codex exits, so the conversation can say why. The session ends only by Kill, like any other.

The agent finds conversations from tmux itself: which panes are conversations, which program they run and where the socket is. There is no separate list that can disagree with reality.

Claude and Codex start without tmux's variables in their environment, so installed hooks cannot also report status for a conversation.

**History** comes from the programs: Claude's own conversation file and Codex's resume answer. AgentMon keeps no copy. That is why switching views and resuming lose nothing.

### 6.2 What travels between program and app

One format for both programs, as JSON messages on a WebSocket:

| To the app | |
|---|---|
| state | program, conversation id, status, model, mode, what can be chosen, commands, waiting requests, and the latest 100 items |
| item | one item, new or replaced, found by its id |
| text | more text for the item being written |
| older | the items before a given one |

| From the app | |
|---|---|
| send | text and an id made by the app |
| answer | the request's id and the choice |
| stop, set model, set mode, older, start again | |

- **Reconnecting is the same as connecting**: the app replaces what it has with the new state. There is no replay and no sequence to keep. A sent message counts as received when an item with its id appears.
- A repeated send id is ignored.
- An answer to a request that is no longer waiting is refused.
- Long outputs are cut in the list, to about 4 KB each, and fetched whole when opened. **[Call]**
- Text is passed on at most about 20 times a second per conversation. The app evens out Claude's larger pieces. **[Call]**

Item kinds are few: the owner's message, agent text, activity, request, notice. Details that only one program has belong in the part that talks to that program, not in the format.

### 6.3 Agent and hub

- `GET /panes/{paneId}/conversation` on the agent and `GET /api/v1/servers/{id}/panes/{paneId}/conversation` on the hub, relayed like the terminal's address with the same login, permission (`terminal.write`), signed directive and audit entry.
- Creating: `CreateSessionRequest` gets an optional `agent` (`claude` or `codex`), exclusive with `command`.
- Switching: `POST …/sessions/view` with the session's name and the wanted view. The agent restarts the session's pane with the other program and the same conversation id. It answers 409 while the agent is working or waiting, unless the request says to stop it first. With no conversation id, a conversation becomes a fresh terminal, and a terminal cannot become a conversation. For a terminal, the id and the mode come from the hooks; confirm in phase 1 that they carry the mode, and otherwise ask first.
- `shared.Pane` gets an optional `conversation` (`claude` or `codex`). `shared.Session` gets an optional `canConverse`, meaning a terminal that can be opened as a conversation.
- The agent's health and state answers list which programs the host has, and that it supports conversations. The hub passes this on per server.
- A conversation keeps running its old version after the agent is updated, so the agent and app must accept older conversations: fields are only ever added, unknown ones are ignored, and the state says which version it is.
- All fields are additive. Old agents, hubs and apps keep working; an old app shows a conversation as the terminal in §6.5.

### 6.4 Status and alerts

The agent keeps a connection to each conversation and feeds its status into the same per-pane state the hooks use, including the count of finished turns. The hub, web app, dots, banners and push notifications then work unchanged. After an agent restart it learns the status again by connecting.

Status follows what the program reports, not what was sent, because an agent can start working again by itself when a background task ends.

### 6.5 In the web app and old apps

The pane prints the conversation as plain text, headed by a line saying to open it in the AgentMon app. Typing there does nothing. Status, rename and kill work.

### 6.6 In the app

- **Core** gets the conversation: its connection, items, sending and answering, with no UI and the same reconnect timing as terminals. `Workspace` keeps its list of open sessions, each with a terminal or a conversation behind it.
- **UI** gets the conversation view, its cards and a message box per window. The message box is rebuilt around one conversation instead of "the active session".
- Every visible conversation stays connected and up to date. The app design's rule for tabs that stay connected applies unchanged. Conversations count toward the hub's limit of open terminals per user.
- **Dependency**: Apple's `swift-markdown` for reading the agents' text. Nothing else. **[Call]**

## 7. A Mac as a host

A separate piece of work after conversations, with its own plan. Conversations do not depend on it, but nothing in them may be Linux-only.

- **Works already**: the agent builds and runs on a Mac, and the app's own tests use it that way with terminals.
- **Installing**: the hub also serves an Apple-silicon Mac build, and the same install command works on a Mac. It runs as a normal user, without `sudo`, with everything in `~/.agentmon`.
- **Staying up**: it starts at login and restarts if it stops. It must run inside the user's login session, because Claude keeps its Mac sign-in in the keychain. Stopping or updating the agent must leave sessions running, as on Linux.
- **Needs**: tmux, from Homebrew. The installer checks and says how to install it.
- **Finding programs**: the user's own login shell path, including Homebrew's.
- **Address**: the hub calls the agent at the address it enrolled from, so the Mac needs a fixed address in the router. The installer says so, and that macOS may ask to allow incoming connections.
- **Sleep**: a sleeping Mac shows as offline and its agents pause. The installer changes no power settings.
- **Linux-only parts**: token usage for epic runs reads Linux process files. On a Mac it reports nothing, without errors. Epic runs on a Mac are not a goal.

## 8. Build order

Each phase ends usable, with tests passing.

1. **Host and hub.** The conversation program for Claude and Codex, status, creating, and the relay. Includes confirming on a Linux host that conversations survive an agent update. That uses a separate throwaway agent, with its own port, folder and tmux socket, on the host the owner offered for tests. The live hub and agents are updated only with the owner's yes.
2. **Conversations in the app.** The window with its message box, cards, grid, focus and narrow screens. From here the owner can use it daily.
3. **The rest.** Switching view, existing sessions as conversations, commands after `/`, changing model and mode, and removing the message box from terminals.
4. **Finish.** The owner's checks on real devices, README, licence notices.
5. **Mac as a host**, with its own plan.

The hub is updated before the agents, as always.

**Reviews. [Owner]** Run `/multi-review --codex` at the end of every phase and once over the whole change at the end.

## 9. Testing

- **Both programs, without using them**: recordings of real exchanges, with no private content, drive a stand-in program. They cover every item kind, several questions at once, a refusal with a message, stop, a crash mid-reply, a turn that starts by itself, helpers, and an unknown request.
- **Both programs, for real**: one command repeats the throwaway test against the installed versions. It runs by hand before a release and whenever Claude or Codex behaves oddly, since it uses the owner's plan.
- **Several at once**: four conversations on one host, two in one folder, with the connection and the agent restarted mid-work.
- **Hub and agent**: Go tests for permissions, a wrong or missing directive, an old agent, and switching while working.
- **App core**: a fake conversation covering reconnecting mid-reply, an unconfirmed send, a repeated id, and an answer given on another device.
- **App UI**: typing in each of four windows reaches the right one; one click then typing; Return never approves; Option+digits still type characters in a message box; drafts survive switching, folding and focus.

## 10. Done means

1. Four conversations, at least three on one Linux host, are readable and usable side by side on the iPad and the Mac.
2. With a hardware keyboard, one click in another window and typing writes in that window's box. No text ever lands in another session.
3. Commands can be allowed and refused, and questions answered, from the grid, focus, the home preview and the phone, for both Claude and Codex.
4. A session that needs an answer shows it within a few seconds on every device, with the same alerts as today.
5. Updating the agent while an agent works does not interrupt it.
6. Losing the network mid-reply and returning shows the complete conversation, with nothing missing or doubled.
7. A Claude or Codex session started in a terminal opens as a conversation with its history, and back, with the same mode.
8. No window has two places to type.
9. The web app, existing sessions and epic runs work as before.
10. A Mac installed with the hub's command shows up as a host, runs several conversations, and still has them after an agent update. (Phase 5.)

## 11. Left to the builder

Names and layout of packages and types, the socket's exact location, how tmux marks a conversation, how consecutive steps are worded, animation, exact spacing where the mockups are silent, and the form of the recordings.

## Appendix A: what the programs actually do

Seen in the test. Everything about Claude here is undocumented unless marked.

**Claude**: `claude -p --input-format stream-json --output-format stream-json --verbose --include-partial-messages --permission-prompt-tool stdio`, plus `--resume <id>` (the flags are documented except the `stdio` value).

- Approvals and questions both arrive as `control_request` with subtype `can_use_tool`. The answer is a `control_response` carrying the same `request_id` and either `{"behavior":"allow","updatedInput":…}` or `{"behavior":"deny","message":…}`.
- A question is the tool `AskUserQuestion`. Its answer is `allow` with an `answers` object added to the input, keyed by the question's text.
- `permission_suggestions` in the request holds the lasting rules that "Always allow" can offer. Sending one back was not tried, so phase 1 confirms it.
- Requests we send: `initialize` (its answer lists models, commands and the current mode), `interrupt`, `set_permission_mode`, `set_model`. Switching to skipping all checks may need the program started with a flag that allows it.
- An `init` message arrives at the start of every turn, not once. The conversation id is only known after the first message.
- An interrupted turn ends with a `result` of `error_during_execution`. That is a stop, not an error.
- A message sent while working is read in the same turn, with no extra turn after it.
- Two programs must never resume the same conversation at once; both write the same file (documented).

**Codex**: `codex app-server`, with its message format available from `codex app-server generate-json-schema`.

- `thread/start`, `thread/resume` (returns earlier turns), `turn/start`, `turn/steer` for a message while working, `turn/interrupt`.
- Approvals are requests from Codex: `item/commandExecution/requestApproval` and `item/fileChange/requestApproval`, answered with `accept`, `acceptForSession` or `decline`. The same command was once asked twice in a row on Linux, so each request is answered by its own id.
- **Questions usually arrive as an ordinary agent message** with a `questions` list and `delivery: "async"`. Codex then sleeps inside the turn until it gets a normal message through `turn/steer`. So status must be "waiting for an answer", although Codex itself says it is working. `item/tool/requestUserInput` also exists in the format but was never seen.

### Confirmed since, 2026-12-23

On the Linux host, as root, with Claude Code 2.1.355 and a throwaway agent under systemd:

- **A conversation survives an agent update.** The agent's file was replaced and its service restarted while Claude was writing. Program and Claude kept their process ids, all 80 lines arrived, and the new agent listed the session.
- **Always allow works.** The entry from `permission_suggestions`, sent back unchanged as `updatedPermissions` in the allow answer, saved `Bash(npm view *)` in the folder's `.claude/settings.local.json`. The same command was not asked about again. For a file write, Claude suggests a change of mode instead of a rule.
- **Claude's hooks carry `permission_mode`**, with every event used here except `SessionStart` and `SessionEnd`. Codex answers `thread/resume` with the approval policy and sandbox last used, so its hooks are not needed for this.
- **As root, Claude needs `IS_SANDBOX=1`** to permit skipping all checks. In that mode it still asks before dangerous commands, with its warning in `decision_reason`. Codex refuses such commands itself and does not ask.

More details of both programs' messages are in the host plan, `docs/superpowers/plans/2026-12-23-conversations-host.md`, under "What we know now".
