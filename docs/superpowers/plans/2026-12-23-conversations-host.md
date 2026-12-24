# Conversations, Host and Hub Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The agent runs Claude Code and Codex conversations that survive its own updates, and the hub relays them to an app in one format.

**Architecture:** `agentmon-agent conversation` runs in a session's only tmux pane, starts `claude` or `codex` with pipes, keeps the conversation as items plus a status, and serves it as JSON over WebSocket on a private unix socket. The agent finds conversations through two tmux pane options, copies their status into the existing per-pane state machine, and relays WebSocket frames unread. The hub relays them again behind the same login, permission, directive and audit as terminals.

**Tech Stack:** Go 1.26 standard library, the already used `gorilla/websocket`, tmux 3.x. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-23-conversations-design.md` ("the design"). Its Appendix A describes both programs' messages; "What we know now" below adds to it.

**Scope:** the design's phase 1, plus the host and hub half of phase 3 (switching, `canConverse`), so the hub and agents need one update rather than two. The app is `2026-12-23-conversations-app.md`. A Mac as a host has its own plan later.

## Global Constraints

- Nothing may be Linux-only: no `/proc`, systemd or GNU-only flags in product code. All tests pass on macOS and Linux.
- Fields are only ever added and unknown ones are ignored. Old agents, hubs and apps keep working.
- Existing terminal sessions, the web app and epic runs do not change behaviour.
- This repo is public: no private content in code, tests or recordings. Claude's `initialize` answer contains the account's email and organisation; it is never forwarded, logged or recorded.
- Socket folder 0700, socket 0600, in the agent user's home. macOS limits a socket path to 103 bytes.
- State holds the latest 100 items. Outputs are cut to 4 KB in the list and fetched whole when opened. Text is passed on at most 20 times a second.
- Claude and Codex start without `TMUX` and `TMUX_PANE`.
- Two programs never have the same conversation open at once.
- AgentMon never answers a request by itself, in any mode. Skipping all checks is the program's own mode: what it still asks about there, the owner answers. **[Owner]**
- `web/src/lib/contracts.ts` mirrors `shared`. The hub deploys before the agents.
- Copied code keeps its licence notice beside it: a header naming the source, commit and licence, and an entry with the full licence text in `THIRD_PARTY_NOTICES.md`. Only read the two repos; run nothing from them.
- Default to no comments. Commits use conventional prefixes and **no** `Co-Authored-By` or other AI trailer (repo `CLAUDE.md`).
- Tests run under `timeout`; tmux tests use their own `-L` socket and a temporary `HOME`.
- **On 192.168.1.51**: a separate folder, port and tmux socket. Never touch the installed agent, port 8377, the `agentmon` tmux socket or existing sessions. Remove only what the test made.
- **Ask the owner before** pushing, and before updating the hub or any installed agent.
- Work on `feat/conversations`. No pull requests; reviewed work merges to local `main`.
- The gate: `make test`. When `contracts.ts` changes, also `cd web && npm run typecheck && npm run test:run`.

## Review Focus

1. The connection drops between sending a message and seeing it, and the app sends it again: the agent gets it once, also after the conversation was restarted (Tasks 3, 4).
2. Ctrl+C, Ctrl+Z or Ctrl+\ typed in the web app's view of a conversation: nothing happens. Without care this kills the program (Task 7).
3. Claude's own exit report arrives just after a terminal became a conversation: it must not erase the conversation's status (Task 9).
4. A conversation rewound in the terminal is opened as a conversation: the abandoned messages do not come back (Task 4).
5. The host runs as root, as the test host does: Claude refuses to start with the flag that permits skipping all checks unless `IS_SANDBOX=1` is set. Conversations start there, that mode is offered, and it carries over to the terminal and back (Tasks 5, 11).

## What we know now

Tried while writing this plan, with Claude Code 2.1.357 and Codex 0.178.0 on the Mac and read-only looks at the Linux host. Task 1 finishes the Linux part.

**Always allow (Claude): works.** The allow answer takes `"updatedPermissions": [<suggestion>]` with the entry from `permission_suggestions` unchanged. For a command it was `{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm view *"}],"behavior":"allow","destination":"localSettings"}`: Claude saved it in the folder's `.claude/settings.local.json` and did not ask again. For a file write the suggestion was `{"type":"setMode","mode":"acceptEdits","destination":"session"}`, which changes the mode and saves nothing. So the button's words come from the suggestion's type and destination.

**Hooks report the mode: yes.** Claude sends `permission_mode` with `UserPromptSubmit`, `PreToolUse`, `PostToolUse` and `Stop`, not with `SessionStart`; `model` with most. Installed hooks already post the whole event, so nothing needs reinstalling. A mode changed with Shift+Tab is only reported with the next event, so the known mode can be out of date. Codex's published hook format has the same fields, but its value cannot tell read-only from workspace access. It is not needed: `thread/resume` answers with the approval policy and sandbox last used, also after a turn made by another Codex process.

**Surviving an agent update on Linux: very likely.** The installed unit has `KillMode=process`. The tmux server is in the agent service's own process group on that host and still ran after the agent was updated and restarted.

**Claude, further:**
- `"uuid"` on a user message becomes its id in Claude's history and in the echo that `--replay-user-messages` gives. The app's send id therefore survives resuming. `command_lifecycle` events carry the same id as `command_uuid`: `queued`, `started` (it has been read), `completed`.
- `--session-id <uuid>` fixes the conversation id before the first message.
- `set_permission_mode` to `bypassPermissions` works only when started with `--allow-dangerously-skip-permissions`, which leaves the starting mode alone. As root, Claude exits with code 1 when given that flag, unless `IS_SANDBOX=1` is in its environment. With it, starting in the usual mode and switching both ways work (tried on the Linux host). This is how the owner runs Claude there by hand.
- The owner usually runs `claude --dangerously-skip-permissions` and `codex --yolo`. Those are the modes `bypassPermissions` and `never/danger-full-access`. Questions and plans still wait for an answer in them.
- **Warnings about dangerous commands, while skipping all checks (tried on the Mac).** Claude still asks before `rm -rf *` and `rm -rf ..`, as an ordinary `can_use_tool` with `decision_reason_type: "safetyCheck"`, the warning in `decision_reason` ("Dangerous rm operation on working directory or its ancestor: …"), no suggestions and `suppress_always_allow_rule: true`. It also still asks for `ask` rules in the settings. Codex never asks in that mode: it refused `rm -rf *` itself, sent no item or event for it, and only its reply said so. Its format also has `warning` and `guardianWarning` messages, which were not seen. In a combined command such as `echo start; rm -rf * | cat` the type is `subcommandResults` instead, with the same kind of text; both have `classifier_approvable: false`, which ordinary requests lack (tried). So a request is dangerous when the type is `safetyCheck` or `classifier_approvable` is present, and then it never gets a wider button.
- `manual` and `default` are the same mode; it is reported as `default`, and both are accepted as `--permission-mode`.
- Plan approval is `can_use_tool` for `ExitPlanMode`, with the text in `input.plan`. Refusing it with a message keeps Claude planning.
- After `set_model` a user message starting `<local-command-stdout>` is echoed; hide it. Many other `system` subtypes and `rate_limit_event` appear and are skipped.
- History is `~/.claude/projects/*/<id>.jsonl`, or under `CLAUDE_CONFIG_DIR`. `--resume` finds a conversation only from the folder it was started in, which is the `cwd` of the file's first record that has one.

**Codex, further:**
- **Stopping and closing (tried).** `turn/interrupt` ends the turn, but the command that was running goes on. `thread/backgroundTerminals/terminate` with the `processId` of that `commandExecution` item, sent after the interrupt, ends it at once and only it; the item then completes as `failed`. `thread/backgroundTerminals/clean` would also end what the owner left running on purpose. Closing stdin, or SIGTERM, ends Codex and its commands within 0.2 s, exit code 0. SIGKILL leaves the commands behind.
- `clientUserMessageId` on `turn/start` and `turn/steer` comes back as `userMessage.clientId`, live and after resuming.
- `turn/start` takes `approvalPolicy`, `sandboxPolicy`, `model` and `collaborationMode`; `thread/settings/updated` reports them. `model/list`, `skills/list` and `collaborationMode/list` list the choices.
- A file approval has only an `itemId`; its path and diff are in the earlier `fileChange` item.
- An async question is an `agentMessage` with `delivery:"async"` and `questions:[{title,options:[…]}]`.

**Background tasks (tried with both):**
- Claude: `system`/`background_tasks_changed` carries the whole running list: `tasks:[{task_id, task_type: "local_bash"|"local_agent", description, start_time}]`, times in ms. `task_started` adds the `tool_use_id`, so the command is that Bash call's input. A helper's own foreground command has `is_backgrounded: false` and is never in the list.
- `task_progress` of a helper has in `description` what it does now. The end comes as `task_updated` with `patch:{status: "completed"|"failed"|"killed", end_time}`, then `task_notification` with `status` (`stopped` for a killed one), `summary` and `output_file`, then a new list. A helper's `summary` is its report; its `output_file` is a raw record, not for showing.
- A shell's output is a growing file, named in the Bash result's `tool_use_result.backgroundOutputPath`.
- `control_request` `{subtype: "stop_task", task_id}` ends one task at once; the others go on.
- Codex: `thread/backgroundTerminals/list` gives `[{itemId, processId, command, cwd}]` without a start time, `…/terminate` ends one, and output arrives as `item/commandExecution/outputDelta`.
- Codex gives no event when a command goes to the background. `item/started` of a command that needed approval has `processId: null`; the list has it, by `itemId`, once it runs. The list also holds commands Codex still waits for. So a command that still runs when another item starts over a second later, or when the turn ends, is a background task.
- Codex leaves out the first output of a running command; `aggregatedOutput` at the end has all of it.
- When Claude or Codex ends, its background tasks end too.

**tmux, tried on 3.5a:** `new-session … \; set-option -p …` marks a pane in one command. `respawn-pane -k` keeps the pane id, name and session.

## Decisions the design left open

- **Marks:** pane options `@agentmon_conversation` (`claude` or `codex`) and `@agentmon_socket` (full path). Sockets are `~/.agentmon/conversations/<8 hex>.sock`.
- **Finding programs:** through the user's own login shell, `"$SHELL" -lic …`, with the shell from tmux's `default-shell`. The agent service's own PATH misses installs in a home folder. Conversations start through the same shell, so they see what a hand-started one sees.
- **Refusing by message:** the message is sent as an ordinary message with the app's id, then the waiting request is refused with "The user sent a message instead." The agent reads it as the reason. One rule covers approvals, questions, plans and both programs, and the message keeps its place in the history. The same rule serves a written answer to a question.
- **Switching:** the program itself decides whether it is busy, in one step with stopping, so nothing can start in between. The new program is told which processes to wait for before it opens the same conversation.
- **Claude's Allow for this conversation / project:** worded from the suggestion (table in Task 5).
- **A stop by the user** ends as idle, without a "done" alert. **A crash while working** counts as a finished turn, so it alerts.

## The format

`agent/internal/conversation/format.go`, mirrored in Swift by the app plan. Every message has `t`.

| To the app | Fields |
|---|---|
| `state` | `version` (1), `agent`, `id`, `folder`, `status` (`working` `waiting` `done` `idle` `ended`), `since` (unix seconds), `turns`, `changes`, `endedBecause`, `endedWorking` (it ended while working), `model`, `mode`, `models[{id,name,detail}]`, `modes[{id,name,unsafe}]`, `commands[{name,detail,hint}]`, `tasks[Task]`, `items`, `earlier`. `items` and `earlier` only in the first one on a connection; later ones leave them out, which means unchanged |
| `item` | `item`: new, or replacing the one with its id |
| `text` | `id`, `text`: more text for that item |
| `older` | `items`, `earlier` |
| `full` | `item` with its whole output, only to the connection that asked |
| `output` | `id` of the task, `text`: the end of its output, only to the connection that asked |
| `refused` | `id`, `reason`, only to the connection that asked |
| `quit` | `id`, `folder`, `model`, `mode`: answer to `quit`, used by the agent only |

| From the app | Fields |
|---|---|
| `send` | `id` (UUID made by the app), `text` |
| `answer` | `id` of the request, `choice`, and for questions `answers`: one list of strings per question |
| `stop` | ends the turn, not background tasks |
| `restart` ("Start again") | `stop`: bool, needed while the agent works or waits, or background tasks run |
| `stopTask`, `output` | `id` of the task |
| `model`, `mode` | `value` |
| `older` | `before`: item id |
| `open` | `id` of the item wanted whole |
| `quit` | `stop`: bool. Agent only |

```go
type Item struct {
	ID      string   `json:"id"`
	Kind    string   `json:"kind"` // user, text, step, request, notice
	Text    string   `json:"text,omitempty"`
	Unread  bool     `json:"unread,omitempty"`  // user: not read by the agent yet
	Offer   string   `json:"offer,omitempty"`   // notice: "terminal" or "restart"
	Step    *Step    `json:"step,omitempty"`
	Request *Request `json:"request,omitempty"`
}
type Step struct {
	Verb    string   `json:"verb"` // read, edit, run, search, web, helper, other
	Title   string   `json:"title"` // the command, file name or pattern
	State   string   `json:"state"` // running, done, failed
	Output  string   `json:"output,omitempty"`
	Changes []Change `json:"changes,omitempty"`
	Cut     bool     `json:"cut,omitempty"` // ask with "open" for all of it
}
type Change struct {
	Path string `json:"path"`
	Diff string `json:"diff"` // unified hunks
}
type Request struct {
	Ask       string     `json:"ask"` // command, edit, tool, question, plan
	Title     string     `json:"title"`
	Command   string     `json:"command,omitempty"`
	Changes   []Change   `json:"changes,omitempty"`
	Text      string     `json:"text,omitempty"` // the reason, or the plan
	Warning   string     `json:"warning,omitempty"` // the program's own warning that this is dangerous
	Choices   []Choice   `json:"choices,omitempty"`
	Questions []Question `json:"questions,omitempty"`
	Outcome   string     `json:"outcome,omitempty"` // empty while waiting; else a choice id, "answered", "refused" or "cancelled"
	Answers   [][]string `json:"answers,omitempty"` // with "answered": what was picked or typed, one list per question
}
type Choice struct{ ID, Label, Detail string }         // json: id, label, detail
type Question struct {
	Title, Text string                                  // json: title, text
	Options     []Option                                // json: options
	Several     bool                                    // json: several
}
type Option struct{ Label, Detail string }             // json: label, detail
type Task struct {
	ID       string `json:"id"`
	Kind     string `json:"kind"`              // shell, helper
	Title    string `json:"title"`             // what it is for, in the program's words; else the command
	Command  string `json:"command,omitempty"` // shell
	Activity string `json:"activity,omitempty"` // helper: what it does now; its report when it has ended
	Started  int64  `json:"started"`           // unix ms
	Ended    int64  `json:"ended,omitempty"`
	State    string `json:"state"`             // running, done, failed, stopped
}
```

Consecutive `step` items are the design's "activity"; the app folds and words them. If a waiting request is older than the latest 100 items, the list reaches back to it.

## Borrowed code

Under `packages/server/src/server/agent/` of paseo (ed8ff29, Apache-2.0) and `apps/server/` of t3code (df92992, MIT). All are TypeScript, so this is porting.

| From | For |
|---|---|
| paseo `providers/claude/tool-call-detail-parser.ts`, `tool-call-mapper.ts` | Claude tools to steps (Task 4) |
| paseo `providers/claude/task-notification-tool-call.ts` | helpers and background tasks (Task 4) |
| paseo `providers/claude/transcript-history.ts` | reading Claude's history (Task 4) |
| t3code `src/orchestration-v2/Adapters/ClaudeModeAvailability.ts` | which modes to offer (Task 5) |
| paseo `providers/codex/tool-call-mapper.ts`, `thread-history.ts` | Codex items to steps, history (Task 6) |
| paseo `providers/codex/async-questions.ts`, `sleep-item.ts` | async questions (Task 6) |
| paseo `agent-stream-coalescer.ts` | 50 ms text batches (Task 2) |
| t3code `testkit/fixtures/<name>/{claude,codex}_transcript.ndjson` | recordings (Task 3) |

## File map

```
agent/internal/conversation/
  format.go  conversation.go        the format; items, status, counters, listeners
  serve.go   dial.go                socket and WebSocket; the client side
  program.go print.go               the subcommand's body; the plain record in the pane
  claude/  adapter.go requests.go steps.go history.go
  codex/   adapter.go requests.go steps.go history.go
  watch.go                          status into the state machine
  programs.go                       which programs this host has
  realtest/real_test.go             build tag "real"
  testdata/claude/*.ndjson  testdata/codex/*.ndjson
agent/cmd/agentmon-standin/main.go  plays recordings as claude or codex
agent/cmd/agentmon-agent/conversation.go
agent/internal/api/conversation.go  view.go
agent/internal/tmux/conversation.go
THIRD_PARTY_NOTICES.md
```

Modified: `shared/session.go`, `shared/agentstate.go`, `agent/internal/{tmux/discovery.go,tmux/create.go,state/state.go,hooks/hooks.go,api/sessions.go,api/health.go}`, `agent/cmd/agentmon-agent/main.go`, `hubd/internal/{api/router.go,api/ws.go,api/sessions.go,api/servers.go,registry/client.go,registry/registry.go,state/poller.go}`, `web/src/lib/contracts.ts`, `apple/scripts/dev-hub.sh`, `Makefile`.

---

## Part 1: The conversation program

### Task 1: The three unknowns, on the Linux host

No product code. This only confirms on 192.168.1.51 what is not proven there yet.

**Files:** Modify: `docs/superpowers/specs/2026-12-23-conversations-design.md` (Appendix A only)

- [ ] **Step 1: Set up.** `ssh root@192.168.1.51`, folder `mktemp -d /tmp/agentmon-plan.XXXXXX`, tmux socket `agentmon-plan`, port 18477. Record `systemctl show agentmon-agent -p MainPID,ActiveEnterTimestamp` and `tmux -L agentmon list-sessions`, to compare in step 5. Never run anything else against either.
- [ ] **Step 2: Surviving an update.** Build the current agent for linux/amd64 and copy it to the folder. Start it with `systemd-run --unit=agentmon-plan -p KillMode=process`, the folder's own config and `HOME`. Through its `POST /sessions`, create a session whose command runs a small Python script that holds a stream-json `claude` child on pipes (with the real `HOME`, so it is signed in), asks for a 40-line answer and writes the output to a file. While lines are arriving, replace the binary with `install -m 0755` as `install.sh.tmpl` does, then `systemctl restart agentmon-plan`. Expected: the same pane pid and Claude pid, all 40 lines, and the new agent lists the session.
- [ ] **Step 3: Always allow, as root.** With the same script, ask for a command that is not yet allowed, answer with `updatedPermissions`, and ask for it again. Expected: a rule in the work folder's `.claude/settings.local.json`, and no second request.
- [ ] **Step 4: The mode in hooks.** Run `claude -p --settings <file in the folder>` with a `UserPromptSubmit` hook that writes its input to a file. Not the interactive program, which would save a trust answer in the owner's settings; that one was tried on the Mac. Expected: `permission_mode` present. Codex needs no check, as its mode comes from `thread/resume`.
- [ ] **Step 5: Clean up.** Stop the unit, kill the `agentmon-plan` tmux server, remove the folder and the throwaway conversations it made. Compare with step 1: unchanged.
- [ ] **Step 6: If one fails, stop and tell the owner.** Without surviving updates, the design's §4 has to change. Without a working "always", the wider button is left out for Claude. Without a mode, "Open as conversation" starts in the mode that asks first; the design already allows that.
- [ ] **Step 7: Commit** the results and "What we know now" as additions to Appendix A: `docs: what the programs do, confirmed on Linux`.

### Task 2: Items, status and connections

**Files:**
- Create: `format.go`, `conversation.go`, `serve.go`, `dial.go` in `agent/internal/conversation/`, with `conversation_test.go`, `serve_test.go`; `THIRD_PARTY_NOTICES.md`

**Interfaces:**
- Produces: the types in "The format", and

```go
type Adapter interface { // speaks to one program; it calls Conversation as things happen
	Start(Start) error // new, or resumed when Start.ID is set
	Send(id, text string) error
	Answer(id string, a Answer) error
	Stop() error
	SetModel(value string) error
	SetMode(value string) error
	Close() // ends the program and waits until it has gone
}
type Start struct{ ID, Folder, Model, Mode string }
type Answer struct { Choice string; Answers [][]string }

func New(agent string, now func() time.Time) *Conversation
func (c *Conversation) Put(Item)                  // new, or replaces by id
func (c *Conversation) Append(id, text string)
func (c *Conversation) SetStatus(status string)   // counts changes; "done" counts a turn
func (c *Conversation) Update(func(*State))       // model, mode, choices, commands, id, folder
func (c *Conversation) Resolve(id, outcome string)
func (c *Conversation) Waiting() []Item
func Serve(ctx context.Context, path string, c *Conversation, a Adapter) error
func Dial(ctx context.Context, path string) (*websocket.Conn, error)
```

- [ ] **Step 1: Tests for the list.**
  - 150 items: a new listener's `state` has items 51–150 and `earlier: true`; `older` before item 51 gives 1–50 and `earlier: false`.
  - A waiting request at position 10 of 150: `state` starts at that request.
  - Output of 10 000 bytes: the listed item has 4096 bytes or fewer, valid UTF-8, `cut: true`. `open` gives all 10 000 to the asker and nothing to a second listener. Output is kept up to 1 MiB.
  - 100 `Append` calls within 50 ms: at most 2 `text` messages, whose joined text is complete. A `Put` or `SetStatus` first sends the text that is waiting.
  - `SetStatus("working")` twice counts one change. `done` after `working` raises `turns` by 1.
- [ ] **Step 2: Tests for connections**, over a real socket in a temp folder with a fake adapter.
  - Two connections both get `state` first, then the same changes.
  - The same `send` id twice reaches the adapter once. So does an id that is already an item from the history.
  - `send` while a request waits: the adapter gets `Send` first, then `Answer` with choice `refuse` for every waiting request.
  - `answer` from two connections: the first reaches the adapter; the second gets `refused` with the request's id. So does an answer after a `stop`.
  - A connection that stops reading is closed after 10 s and holds up nobody else.
  - `quit` while working gives `refused` and nothing stops. With `stop: true`, or when idle, `Adapter.Close` has returned before the `quit` answer is sent, and a later `send` is `refused`.
  - The folder is 0700 and the socket 0600. A path over 103 bytes is an error that names the path.
- [ ] **Step 3: Run** `timeout 120 go test ./agent/internal/conversation/`. Expected: FAIL, undefined names.
- [ ] **Step 4: Implement.** One mutex guards the conversation; each listener has a buffered channel of ready-made messages, and one that is full for 10 s is dropped. `Serve` is an `http.Server` on the unix socket that upgrades every request; the agent can then relay frames without reading them. Reading limit 1 MiB.
- [ ] **Step 5: Run** with `-race`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(agent): conversation items, status and socket`.

### Task 3: The stand-in, and Claude talking

**Files:**
- Create: `agent/cmd/agentmon-standin/main.go`, `main_test.go`; `agent/internal/conversation/claude/{adapter,steps}.go`, `adapter_test.go`; `testdata/claude/*.ndjson`; `agent/internal/conversation/recordings_test.go`

**Interfaces:**
- Produces: `claude.New(c *conversation.Conversation, command string) conversation.Adapter`.
- Produces, the stand-in: named `claude` or `codex` (a link or copy), it behaves as that program. Every message to it is appended to `$STANDIN_LOG/<folder name>` when that is set. A message whose first word is the name of a recording plays it; any other is answered `You wrote: <text>`. It keeps a history like the real program's under `HOME`, so resuming works.
- Produces, a recording: one JSON object per line. `{"out":{…}}` is written; `{"in":"control_response"}` waits for a message of that type or method; `{"wait":200}` pauses in ms; `{"exit":1}` ends the program. `$request`, `$session`, `$turn` and `$message` are filled in from what came before.

- [ ] **Step 1: Recordings for Claude**: `steps` (text, then read, edit, run and search steps), `long` (100 pieces of text over 5 s), `command`, `edit`, `questions` (two questions, one with several answers), `plan`, `danger` (a `safetyCheck` request), `crash` (exit 1 mid-reply), `wakes` (a turn that starts by itself), `helpers`, `unknown` (an unknown `control_request`), `signin`, `limit`. Start from t3code's `claude_background_task_wake`, `claude_background_subagent_lifecycle`, `claude_result_is_error` and `usage_limit`, cut to the lines that matter; make the others from the messages in Appendix A.
- [ ] **Step 2: `TestRecordingsArePublic`** fails on any `@` address, `/Users/`, `/home/`, `/root/`, `organization` or `apiKey` in `testdata`.
- [ ] **Step 3: Adapter tests**, each through the stand-in, comparing items and statuses.
  - New: started with `--session-id <uuid>`, `state.id` is known before any message, status `idle`.
  - `hello`: status `working`, then `done`, `turns` 1; items are the owner's message with the sent id, and `You wrote: hello`.
  - `long` with `second` sent during it: `second` appears at once with `unread: true`, and `unread` clears when Claude reports it `started`. Sending never waits for the turn to end.
  - `steps`: verbs `read`, `edit`, `run`, `search`; the edit's `Changes[0].Diff` has a `+` and a `-` line; a failed command has state `failed`.
  - `stop` during `long`: the text so far stays, a notice `Stopped`, status `idle`, `turns` unchanged.
  - `crash`: status `ended`, `endedBecause` holds the last line of its error output, a notice offers `restart`, `turns` is up by 1.
  - `wakes`: `working` again without any message.
  - `helpers`: one step with verb `helper` and title `2 helpers`; none of their messages.
  - `limit` and `signin`: a notice with Claude's own words, offering `terminal`.
  - An unknown event and an unknown content kind change nothing.
- [ ] **Step 4: Run.** Expected: FAIL.
- [ ] **Step 5: Implement.** Arguments: those in Appendix A plus `--replay-user-messages`, then `--session-id` or `--resume`, and `--permission-mode` and `--model` only when given. The child gets its own session (`Setsid`) and no `TMUX`, `TMUX_PANE`, `CLAUDECODE` or `CLAUDE_CODE_ENTRYPOINT`. `Close` closes stdin and sends SIGTERM, waits 5 s, then kills its process group. SIGTERM is what ends the commands Claude is running: they have process groups of their own, closing stdin does not stop them, and killing Claude leaves them behind (tried). A turn starts at `system/init` and ends at `result`; `error_during_execution` after our own `interrupt` is a stop. Skip messages with a `parent_tool_use_id`.
- [ ] **Step 6: Run** with `-race`. Expected: PASS.
- [ ] **Step 7: Commit** `feat(agent): Claude conversations, and a stand-in to test them`.

### Task 4: Claude's history

**Files:** Create: `claude/history.go`, `history_test.go`, `testdata/claude/history/*.jsonl`

**Interfaces:**
- Produces: `history(home, id string) (items []conversation.Item, folder string, err error)`, used by `Adapter.Start` when `Start.ID` is set.

- [ ] **Step 1: Tests.**
  - Text, steps with their outputs and changes, and owner's messages come back as the same items, with the same ids, as they had live. Two records sharing a `message.id` are one reply.
  - A rewound conversation, two branches from one parent, shows only the branch of the last message.
  - A compacted one keeps the messages from before (`logicalParentUuid`).
  - Records from helpers (`isSidechain`), `isMeta`, `<local-command-…>` texts, unknown types and a half-written last line are skipped.
  - `folder` is the first `cwd` in the file, even when later records have another.
  - Resuming through the stand-in starts it in that folder. Sending an id that is in the history again sends nothing.
  - No file with that id: `Start` fails with `Claude has no conversation <id> on this host`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Look in `$CLAUDE_CONFIG_DIR` or `~/.claude`. Walk back from the last user or assistant record through `parentUuid`, or `logicalParentUuid` where that is empty; then reverse.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(agent): resume Claude conversations with their history`.

### Task 5: Claude's approvals, questions, modes and models

**Files:** Create: `claude/requests.go`, `requests_test.go`

**Interfaces:**
- Produces: choice ids `allow`, `always`, `deny` for approvals; `edits`, `ask`, `keep` for plans. `refuse` is what Task 2 sends for a message.

| Suggestion (first one only) | Label of `always` | Detail |
|---|---|---|
| `addRules`, `localSettings` or `projectSettings` | Always allow in this project | the rule, `npm view *` |
| `addRules`, `userSettings` | Always allow everywhere | the rule |
| `addRules`, `session` | Allow for this conversation | the rule |
| `setMode` `acceptEdits` | Allow all edits in this conversation | |
| `addDirectories` | Allow this folder for this conversation; `in this project` if saved | the folder |
| none, or any other | no such button | |

A later `addDirectories` suggestion with destination `session` is sent together with the first one, as Claude otherwise asks again for a path outside the project. A rule then gets destination `session` too, so its label says `for this conversation`, and the detail also names the folder.

- [ ] **Step 1: Tests**, checking the exact JSON the stand-in receives.
  - `command`: status `waiting`; request with title `Claude wants to run a command`, the command, and choices Allow, the wider one, Don't allow. `allow` sends `behavior: "allow"` and the input unchanged; `always` adds `updatedPermissions` with the first suggestion unchanged; `deny` sends `behavior: "deny"`. Each ends with that outcome and status `working`.
  - Every row of the table.
  - Two requests at once: answering one leaves the other, and status stays `waiting`.
  - `danger`, in mode `bypassPermissions`: status `waiting`, `Warning` holds Claude's `decision_reason`, the choices are only Allow and Don't allow, and nothing is answered until the owner does. `suppress_always_allow_rule` removes the wider button even when there are suggestions.
  - A request from a helper is a card like any other, although the helper's messages are hidden.
  - `edit`: `Changes` holds the path and the diff.
  - `questions`: `answers` `[["Blue"],["A","B"]]` arrives keyed by question text, several joined with `, `.
  - `plan`: choices `Yes, and allow edits`, `Yes, and ask before each edit`, `Keep planning`. The first allows and sets `acceptEdits`, the second allows and sets `default`, the third refuses.
  - A message while `command` waits: Claude gets the message, then a refusal with `The user sent a message instead.`; outcome `refused`.
  - `control_cancel_request`, or a stop: outcome `cancelled`; never still waiting.
  - `unknown`: status `waiting` and a notice `Claude asked for something this version of AgentMon doesn't know.` that offers `terminal`. Nothing is answered.
  - `SetMode` and `SetModel` change `state` only once Claude confirms. A refusal goes back as `refused` with Claude's words. A mode Claude changes by itself is reported.
  - Modes offered: `default` "Asks first", `acceptEdits` "Edits freely", `plan` "Plans only", `auto` "Automatic" where available, `bypassPermissions` "Skips all checks" with `unsafe`. Claude is always started with `--allow-dangerously-skip-permissions`; as root it also gets `IS_SANDBOX=1`, and otherwise that variable is left as it is. The starting mode is `--mode`, or the host's own without it. A current mode outside the list is added under its own name.
  - The email in the stand-in's `initialize` answer appears in no message.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Take "is root" as a field, so tests can set it; the default is `os.Geteuid() == 0`.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(agent): Claude approvals, questions, modes and models`.

### Task 6: Codex

**Files:** Create: `codex/{adapter,steps,requests,history}.go` with tests; `testdata/codex/*.ndjson`

**Interfaces:**
- Produces: `codex.New(c *conversation.Conversation, command string) conversation.Adapter`. Mode ids are `<approval policy>/<sandbox>`, such as `on-request/workspace-write`, or `plan`.

- [ ] **Step 1: Recordings** with the same names as Claude's, where Codex can do it: `steps`, `long`, `command`, `edit`, `questions` (async), `input` (`item/tool/requestUserInput`), `plan`, `crash`, `wakes`, `helpers`, `unknown`, `signin`, `limit`. Start from t3code's `simple`, `plan_questions`, `proposed_plan`, `turn_interrupt`, `message_steering` and `subagent_v2`.
- [ ] **Step 2: Tests for the shared behaviour.** Move the cases of Tasks 3 and 5 that apply to both into one table in `agent/internal/conversation/adapters_test.go` that runs for each program: talking, sending while working, stop, crash, steps, allow, refuse, refusing by message, two requests, cancel, unknown request, sign-in and limit.
- [ ] **Step 3: Tests for Codex only.**
  - A message while working uses `turn/steer`; if Codex answers that the turn has just ended, it is sent with `turn/start` instead, once.
  - Stop: `turn/interrupt`, then `thread/backgroundTerminals/terminate` for each command step of this turn that still runs. A command from an earlier turn goes on.
  - Choices for approvals: Allow (`accept`), Allow for this conversation (`acceptForSession`), Don't allow (`decline`). The same command asked twice gives two requests, each answered by its own id.
  - `edit`: path and diff come from the earlier `fileChange` item.
  - `questions`: status `waiting` while Codex says it is active; the answer arrives through `turn/steer` as `Answers to your questions:` followed by each title and answer.
  - A finished turn in plan mode with a `plan` item: a plan request with `Yes, implement this plan` and `Keep planning`. The first switches to the previous mode and sends `Implement the plan.`
  - Resume: earlier turns become the items they were live, owner's messages by `clientId`. Mode and model come from the answer to `thread/resume`; none is sent unless given.
  - Modes offered: `on-request/workspace-write` "Works in this folder", `never/danger-full-access` "Skips all checks" with `unsafe`, `plan` "Plans only", and the host's own combination when it is another. A change applies from the next turn and is shown at once.
  - A message while a question waits: an async one is answered by the message alone; `item/tool/requestUserInput` first gets empty answers.
  - `warning` and `guardianWarning` each become a notice with Codex's own words. A command Codex refuses itself, when it reports one, is a failed step with its reason.
  - `skills/list` fills `commands`.
  - `account/chatgptAuthTokens/refresh` and `attestation/generate` are answered with JSON-RPC error -32601, without a notice.
- [ ] **Step 4: Run.** Expected: FAIL.
- [ ] **Step 5: Implement.** Codex has no id before `thread/start` answers, so `Start` returns after it.
- [ ] **Step 6: Run** both adapters with `-race`. Expected: PASS.
- [ ] **Step 7: Commit** `feat(agent): Codex conversations`.

### Task 14: Background tasks (after Task 6, before Task 7)

Added at the owner's request after the plan was approved; numbered last so that the other tasks keep their numbers.

**Files:** Create: `tasks.go`, `tasks_test.go` in `agent/internal/conversation/`. Modify: `format.go`, `conversation.go`, `serve.go`, both adapters, the stand-in, recordings

**Interfaces:**
- Produces: `State.Tasks []Task`; `(*Conversation).PutTask(Task)`; `Adapter.StopTask(id string) error`; `Adapter.Output(id string) (string, error)`.

- [ ] **Step 1: Recordings** for both: `background` starts two shells and, for Claude, a helper; one ends by itself, one fails, one runs until stopped. Shapes from "What we know now". The stand-in really runs the shells and answers the stop request.
- [ ] **Step 2: Tests, each through the socket with both programs.**
  - Tasks appear with kind, title, full command and start time; they end as `done`, `failed` or `stopped` with an end time. Only tasks the program itself calls background ones are listed; a command it waits for is not.
  - `stopTask` ends that one within a second; the other goes on. For a task that has ended or is unknown: `refused`.
  - `output` gives the last 64 KB, starting at a whole character; for a running shell also what came since the last time. A helper has none: `refused`.
  - The turn ends while a task runs: status `done`, the task still `running`. `stop` leaves it running.
  - `restart` and `quit` without `stop` while a task runs: `refused` with `Background tasks are still running.`, and nothing has stopped. With `stop: true` they go ahead.
  - The program ends or crashes: running tasks become `stopped`.
  - The list keeps every running task and the latest 50 ended ones. A reconnecting app gets the same list.
- [ ] **Step 3: Run.** Expected: FAIL.
- [ ] **Step 4: Implement.** The list belongs to the running program and does not come back from the history.
- [ ] **Step 5: Run** with `-race`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(agent): background tasks of a conversation`.

### Task 7: The subcommand

**Files:** Create: `program.go`, `print.go`, `print_test.go` in `agent/internal/conversation/`; `agent/cmd/agentmon-agent/conversation.go`, `conversation_test.go`. Modify: `main.go`

**Interfaces:**
- Produces: `agentmon-agent conversation --agent claude|codex --socket <path> [--id <id>] [--folder <dir>] [--model <m>] [--mode <m>] [--after <pid,pid>]`, and `conversation.Print(w io.Writer, c *Conversation)`.

- [ ] **Step 1: Tests**, running the built program with the stand-in inside a tmux server of their own.
  - The pane's first line is `Open this conversation in the AgentMon app to read and answer it. Typing here does nothing.` Then each item as plain text; an approval prints its title and command; escape codes in the agent's text are removed.
  - `send-keys` of `C-c`, `C-z`, `C-\`, `C-d` and text: the program still answers on its socket, and nothing is echoed.
  - `kill-session`: within 10 s the program, the stand-in and a `sleep` the stand-in started are gone, and so is the socket file.
  - After `crash`: the pane and the session stay; `restart` resumes the same id and shows the full history.
  - `--after` with a running process: the stand-in starts only after that process has ended. After 10 s that process is killed first.
  - Program not found: status `ended`, reason `claude was not found on this host`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Quiet the terminal with `stty -echo -icanon -isig -ixon`, which is the same on both systems; read and drop its input; ignore SIGINT, SIGQUIT and SIGTSTP; on SIGHUP or SIGTERM call `Close` and remove the socket.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(agent): run a conversation in a tmux pane`.

## Part 2: Agent and hub

### Task 8: Creating conversations, and which programs a host has

**Files:**
- Create: `agent/internal/tmux/conversation.go`, `conversation_test.go`; `agent/internal/conversation/programs.go`, `programs_test.go`
- Modify: `shared/session.go`, `agent/internal/tmux/discovery.go`, `agent/internal/api/{sessions,health}.go`, `agent/cmd/agentmon-agent/main.go`

**Interfaces:**
- Produces:
  - `shared.CreateSessionRequest.Agent string` (`agent,omitempty`) and `.SkipChecks bool` (`skipChecks,omitempty`; left out means the host's own mode); `shared.Pane.Conversation string` (`conversation,omitempty`); `shared.Session.CanConverse bool` (`canConverse,omitempty`); `shared.AgentHealth { OK bool; Version string; Conversations *[]string }` (`conversations,omitempty`; nil means too old)
  - `tmux.Mark{Agent, Socket string}`; `tmux.Discovery.Conversations map[string]Mark`, by pane id
  - `tmux.CreateConversation(ctx, run, socket, name, cwd, command string, m Mark) error`
  - `tmux.LoginShell(command string) string`, which wraps a command as `exec "$SHELL" -lic '…'`
  - `conversation.SearchPath(ctx, shell string) ([]string, error)`, the folders on the login shell's PATH, asked for once; `(*conversation.Finder).Find() ([]string, error)`, which programs are in them

- [ ] **Step 1: Tests.**
  - Real tmux: a conversation's pane has both marks the first time it is listed, and `Pane.Conversation` is `claude`; an ordinary one has none. A pane line from an old tmux without options still parses.
  - `LoginShell` with a path holding a space and a `'` runs that path under bash, and under zsh where installed.
  - `Find`: a shell whose profile adds a folder with `claude`, and prints a greeting, gives `["claude"]`. A shell that hangs gives none after 10 s.
  - `POST /sessions`: `agent: "claude"` creates a conversation in the resolved folder. With `command` as well: 400 `choose an agent or a command`. With `skipChecks: true` the program gets `--mode bypassPermissions` for Claude and `--mode never/danger-full-access` for Codex, and without it no `--mode`. `skipChecks` without `agent`: 400 `skipChecks needs an agent`. `agent: "other"`: 400 `unknown agent`. A program this host lacks: 400 `codex was not found on this host`. Without `agent`, the arguments to tmux are exactly those of today.
  - `GET /healthz` has `conversations: ["claude"]`, and `[]` when there is none; today's fields are unchanged.
- [ ] **Step 2: Run** `make test`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add the two options to `paneFmt`. Create and mark in one tmux command. Resolve the agent's own path once at startup, as an update later replaces the file. Ask tmux and the login shell for the PATH once at startup, and again only while that fails: each run of a profile can leave processes behind. Look in its folders at startup and every 5 minutes, away from any request.
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(agent): create conversations and report the host's programs`.

### Task 9: Status

**Files:**
- Create: `agent/internal/conversation/watch.go`, `watch_test.go`
- Modify: `agent/internal/state/state.go`, `agent/internal/api/sessions.go`, `main.go`

**Interfaces:**
- Consumes: `tmux.Discovery.Conversations`, `conversation.Dial`.
- Produces:
  - `(*state.Machine).Report(target, pane string, s state.Reported)`, with `Reported{State shared.State; Turns, Changes uint64; ID string; Since time.Time}`; `(*state.Machine).Forget(target, pane string)`
  - `conversation.NewWatcher(m *state.Machine) *Watcher`; `(*Watcher).Sync(target string, marks map[string]tmux.Mark)`, called by `SessionsHandler` after each successful discovery

| Conversation | Pane state |
|---|---|
| working | working |
| waiting | blocked |
| done | done |
| idle, ended | idle; `done` with `endedWorking` |

- [ ] **Step 1: Tests.**
  - Every row. `TransitionSeq` and `DoneSeq` are the program's own `changes` and `turns`.
  - A new watcher and machine, as after an agent update: the same state, counts and time as before, so the hub sees nothing new. A test in the hub's `poller_test.go` gives the poller the same pane state twice, with a poll without that pane in between: no second event and no push.
  - Hook events for a pane that is a conversation change nothing, `SessionEnd` included. After `Forget` they count again.
  - A pane that is gone, or no longer marked, is disconnected and forgotten. A dropped connection is dialled again at the next `Sync`.
  - A second `Sync` with the same marks opens no second connection.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** One goroutine per conversation, reading until its connection ends. There is no timer: the hub's listing already comes round.
- [ ] **Step 4: Run** with `-race`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(agent): conversations report their own status`.

### Task 10: The address on agent and hub

**Files:**
- Create: `agent/internal/api/conversation.go`, `conversation_test.go`
- Modify: `agent/cmd/agentmon-agent/main.go`; `hubd/internal/api/{router,ws,sessions,servers}.go`, `hubd/internal/registry/{client,registry}.go`, `hubd/internal/state/poller.go`, and their tests; `web/src/lib/contracts.ts`

**Interfaces:**
- Produces: `GET /panes/{paneId}/conversation?target=` on the agent; `GET /api/v1/servers/{id}/panes/{paneId}/conversation?target=` on the hub; `ServerSummary.Conversations *[]string` (`conversations,omitempty`); `(*registry.Client).Health(ctx, srv) (shared.AgentHealth, error)`; `(*state.Poller).Conversations(serverID string) *[]string`

- [ ] **Step 1: Agent tests.** No bearer: 401. No directive, one for another pane, one for another target, one that is not `rw`: 403. A pane that is no conversation: 404. Otherwise frames pass both ways unchanged, and closing either side closes the other. Pings every 20 s, as for terminals.
- [ ] **Step 2: Hub tests.** The cases that exist for `/io`: signed out 401, no `terminal.write` 403 and audited, wrong origin 403, unknown server 404. A 33rd connection of terminals and conversations together: 429. `terminal.open` is audited with mode `conversation`. No terminal status frames are mixed in. An agent that answers 404 to the address: 501 `Update the agent on this server to use conversations.`
- [ ] **Step 3: Tests for passing it on.** `GET /servers` has `conversations: ["claude"]` for a new agent and no such field for an old one. The poller takes the programs from the agent's `GET /state` at every poll (`shared.AgentState.Conversations`), and drops them when the server cannot be reached. `POST /servers/{id}/sessions` with `agent` for a server without conversations gives the same 501, and nothing is created: an old agent would open a plain shell instead.
- [ ] **Step 4: Run** `make test`. Expected: FAIL.
- [ ] **Step 5: Implement.** Let `PaneRelayHandler` take which address it relays, rather than copying it. Add the new optional fields to `Pane`, `Session`, `ServerSummary` and `CreateSessionRequest` in `contracts.ts`.
- [ ] **Step 6: Run** `make test`, then the web gate. Expected: PASS.
- [ ] **Step 7: Commit** `feat(hub): relay conversations`.

### Task 11: Switching between conversation and terminal

**Files:**
- Create: `agent/internal/api/view.go`, `view_test.go`
- Modify: `agent/internal/{hooks/hooks.go,state/state.go,tmux/conversation.go,api/sessions.go}`, `agent/cmd/agentmon-agent/{main,hooks_cli}.go`; `hubd/internal/api/{router,sessions}.go`, `hubd/internal/registry/client.go`; `shared/session.go`

**Interfaces:**
- Produces:
  - `shared.ViewRequest{Name, View string; Stop bool}` (`name`, `view`: `conversation` or `terminal`, `stop,omitempty`); `POST /sessions/view?target=` on the agent, `POST /api/v1/servers/{id}/sessions/view?target=` on the hub, allowed, audited and CSRF-checked as rename is. Asking a conversation for `conversation` restarts it.
  - `shared.Session.Mode string` (`mode,omitempty`): the name, as in Task 5, of the mode Claude would start in when opened as a conversation. Only set beside `canConverse`, never for Codex. Mirrored in `contracts.ts`
  - `state.Event.Mode`, `.Model`; `(*state.Machine).Known(target, pane string) (id, mode, model string)`
  - `tmux.Respawn(ctx, run, socket, pane, folder, command string, m *Mark) error`, which sets or removes the marks in the same tmux command
  - `hook-test --session-id <id> --mode <mode>`, for the tests

- [ ] **Step 1: Tests for what hooks tell.** Mode and model are kept from the last event that had them, and forgotten when the conversation id changes. `canConverse` is true only for a session with one pane, running `claude` or `codex`, whose id is known and whose program this host has. `mode` is then `Edits freely` for `acceptEdits`, and absent while unknown.
- [ ] **Step 2: Tests for switching**, with real tmux and the stand-in.

| Case | Result |
|---|---|
| Idle conversation to terminal | the pane runs `claude --resume <id> --permission-mode <mode> --model <model>` in the conversation's folder; same pane id and name; no marks |
| The same as root | `IS_SANDBOX=1` is set for Claude as well; mode `bypassPermissions` arrives as it was |
| The same for Codex | `codex resume <id> -a <policy> -s <sandbox> -m <model>`, and no `-a`/`-s` in plan mode |
| Quitting Claude there | a login shell in the same folder |
| Terminal to conversation | `--id`, `--mode`, `--model` from the hooks, and `--after` with every pid that `ps -o pid= -t <tty>` listed |
| Its mode is not known, Claude | `--mode default` |
| Any, Codex | no `--mode`: Codex reports its own |
| Conversation to conversation | same id, mode and model, a new program |
| Working or waiting, without `stop` | 409 `The agent is working or waiting for an answer.`; nothing has stopped |
| The same with `stop: true` | it switches |
| Done or idle with background tasks running, without `stop` | 409 `Background tasks are still running.`; nothing has stopped |
| A conversation that has had no message | a fresh `claude` with that mode, without `--resume` |
| A terminal without a known id, or working | 409 with the reason; the pane is untouched |
| The conversation does not answer within 15 s | 502, and the pane is untouched |

- [ ] **Step 3: Hub tests.** The status and message are passed on, an old agent gives the 501 of Task 10, no `terminal.write` gives 403.
- [ ] **Step 4: Run.** Expected: FAIL.
- [ ] **Step 5: Implement.** From a conversation: `quit`, wait for its answer, `Respawn`, and right after it `Forget`: until then the pane counts as a conversation and hook events are ignored. From a terminal: list the pids, then `Respawn`. The terminal command is `LoginShell("claude …; exec \"$SHELL\" -l")`.
- [ ] **Step 6: Run** `make test`. Expected: PASS.
- [ ] **Step 7: Commit** `feat: switch a session between conversation and terminal`.

## Part 3: Proof

### Task 12: Several at once, the real programs, and a harness for the app

**Files:**
- Create: `agent/internal/conversation/realtest/real_test.go` (build tag `real`), `agent/cmd/agentmon-agent/several_test.go`
- Modify: `Makefile`, `apple/scripts/dev-hub.sh`, `CLAUDE.md`

**Interfaces:**
- Produces: `make check-conversations`; `dev-hub.sh` with `AGENTMON_CONVERSATIONS="talk:claude other:codex"`, which puts the stand-ins on the login shell's path and creates those sessions through the hub. `$root/status` is unchanged.

- [ ] **Step 1: Four at once**, with the stand-in: a hub, an agent (both built by the test, set up as `dev-hub.sh` does) and four conversations, two in one folder, all playing `long`. Halfway, cut the app connections and restart the agent process. Expected: the program pids are unchanged, every conversation ends with its complete text once, no text of one appears in another, and the hub lists the right status within two polls. A `send` whose connection was cut before its item came back, sent again after reconnecting, reaches the stand-in once.
- [ ] **Step 2: Run** `make test`. Expected: PASS. Fix the product where it is not.
- [ ] **Step 3: The real check.** `make check-conversations` runs `go test -tags real -count=1 -v ./agent/internal/conversation/realtest/` with the installed `claude` and `codex`, in temporary folders, through the built program. For each: a reply while it is being written, allow, refuse, always allow, `rm -rf *` in a folder of dummy files while skipping all checks (Claude must ask, with a warning, and is refused; Codex must refuse; every file is still there), a question, a message while working, stop, killed and resumed, a changed mode and model, and to the program's own terminal and back, where the test posts the hook event itself with `hook-test`, so it needs no installed hooks. It prints both versions first, says that it uses the owner's plan, and removes the conversations it made. It does not run in `make test`.
- [ ] **Step 4: Run it** on this Mac. Expected: PASS for both. Correct the recordings where the real programs differ.
- [ ] **Step 5: dev-hub.** Start it with two conversations. Expected: `GET /api/v1/servers/devhost/sessions` shows `"conversation":"claude"` and `"codex"`.
- [ ] **Step 6: Document** the new command, folder and stand-in in `CLAUDE.md`, one line each.
- [ ] **Step 7: Commit** `test: several conversations at once, and a check against the real programs`.

### Task 13: The Linux host, and review

- [ ] **Step 1: On 192.168.1.51**, under the rules above and as in Task 1 steps 1 and 5: the new agent as the transient unit `agentmon-plan`, with a throwaway hub on this Mac. It needs the real `HOME`, where Claude and Codex are signed in, so its sockets go to `/root/.agentmon/conversations`. Afterwards remove that folder, and `/root/.agentmon` only if it is empty. Copy over the compiled real check (`go test -c -tags real`) and run it there. Expected: PASS as root, including skipping all checks with both programs.
- [ ] **Step 2: Update while working**, with real Claude and real Codex both mid-reply: replace the binary and restart the unit. Expected: the same program pids, both replies complete, the status back within two polls, and no second alert.
- [ ] **Step 3: Clean up and compare**, as in Task 1 step 5.
- [ ] **Step 4: Web app.** Open a conversation in the web app of the throwaway hub: the plain record, typing does nothing, rename and kill work. An ordinary terminal and the epics board look as before.
- [ ] **Step 5: Review** with `/multi-review --codex` over this plan's whole change. Fix findings with a reproducible failure; list the rest for the owner.
- [ ] **Step 6: Run the gate** and merge to local `main`.
- [ ] **Step 7: Ask the owner** whether to push, update the hub, and then update the agents, in that order. Do none of it without a yes.
