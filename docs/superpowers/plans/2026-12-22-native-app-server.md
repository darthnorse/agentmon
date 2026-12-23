# Native App Server Changes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the hub and agent the four additions the native app needs: session size and who is setting it, terminal restore on connect, a background status stream, and file uploads.

**Architecture:** Each addition is a new optional field, query parameter or route, so the web app and un-updated agents keep working. The agent does all tmux and file work; the hub authorizes, audits and passes through.

**Tech Stack:** Go standard library, gorilla/websocket, tmux format variables, TypeScript contract mirror.

**Spec:** `docs/superpowers/specs/2026-12-22-native-app-design.md`, section 8 (with 7.2 for why sizing matters)

## Global Constraints

- Everything is additive: a request without the new parameters gets exactly today's response.
- `web/src/lib/contracts.ts` mirrors every change to Go `shared` types, as optional fields.
- Upload limit 50 MB (`50 << 20`), 5-minute read deadline, files removed after 14 days, directory 0700, files 0600.
- The global server and client timeouts do not change.
- Conventional commits. No `Co-Authored-By:` or other AI trailer.
- Default to no comments; one only says what the code cannot.
- Run test commands under `timeout`. Go gate: `timeout 600 make test`. Web gate: `cd web && timeout 600 npm run typecheck && timeout 600 npm run test:run`.
- tmux tests use their own socket (`-L`), never the default one.

## Review Focus

1. File names with spaces, emoji, `../` or no name at all: saved under a safe name inside the uploads folder (Task 4).
2. A slow upload that takes longer than the 30-second global read limit: succeeds (Task 4).
3. The phone loses signal mid-upload: no partial file is left (Task 4).
4. A device vanishes while holding a session's size: it stops being counted once its connection ends (Task 1).
5. A host whose agent is not updated yet: a large upload reports "update the agent", not a connection error (Task 5).

---

### Task 1: Session size and who is setting it

**Files:**
- Modify: `shared/session.go`, `agent/internal/tmux/discovery.go`, `agent/internal/api/sessions.go`, `agent/internal/api/ws.go`, `agent/cmd/agentmon-agent/main.go`, `web/src/lib/contracts.ts`
- Create: `agent/internal/api/sizers.go`
- Test: `agent/internal/tmux/discovery_test.go`, `agent/internal/tmux/discovery_integration_test.go`, `agent/internal/api/sizers_test.go`, `agent/internal/api/sessions_test.go`, `agent/internal/api/ws_test.go`

**Interfaces:**
- Produces:
  - `shared.Pane.Width, Height int` (`json:"width,omitempty"`, `"height,omitempty"`)
  - `shared.Session.SizedBy int` (`json:"sizedBy,omitempty"`)
  - `type Sizers struct`; `NewSizers() *Sizers`; `(*Sizers) Add(target, pane string)`, `Remove(target, pane string)`, `Count(target string, panes []string) int`. `Count` on a nil `*Sizers` is 0.
  - `SessionsHandler(cfg, discover, m, sizers *Sizers)`; `PaneIO.Sizers *Sizers`

- [ ] **Step 1: Write failing discovery tests.** Append width and height to every pane fixture (now 10 fields), and make `fakeRunner` answer `list-clients` from a new optional string (empty by default). Add:
  - `TestDiscoverReportsPaneSize`: a pane record ending `"120","40"` gives `Width == 120`, `Height == 40`.
  - `TestDiscoverCountsOrdinaryClients`: `list-clients` returns `$1`+`0`, `$1`+`1`, `$2`+`0` (session id, control-mode flag); session `$1` has `SizedBy == 1`, `$2` has 1.
  - `TestDiscoverSurvivesClientListFailure`: `list-clients` errors; sessions are still returned with `SizedBy == 0` and `Partial == false`.
- [ ] **Step 2: Run** `timeout 300 go test ./agent/internal/tmux/`. Expected: FAIL, unknown field `Width`.
- [ ] **Step 3: Implement.** Add the fields. Append `#{pane_width}` and `#{pane_height}` to `paneFmt`; a value that is not a number becomes 0. After listing sessions, run `list-clients -F "#{session_id}<sep>#{client_control_mode}"` once and count clients whose flag is not `1`. Log a failure and continue.
- [ ] **Step 4: Add an integration test** to `discovery_integration_test.go`, following its existing setup: a 100x30 session reports 100 and 30, and a control-mode client attached to it does not raise `SizedBy`.
- [ ] **Step 5: Write failing tracker and handler tests.**
  - `TestSizersCountsByTargetAndPane`: add (`a`,`%1`) twice and (`b`,`%1`) once; `Count("a", ["%1","%2"]) == 2`; one `Remove` makes it 1; a nil tracker counts 0.
  - `TestSessionsHandlerAddsOwnSizers`: discovery returns `SizedBy: 1` with pane `%1`, and the tracker has one for it; the response has `sizedBy` 2.
  - `TestPaneWSCountsSizerOnceUntilClosed`: dial, count is 0; send two resize frames, count is 1; close the client, count returns to 0 within 2 seconds.
  - `TestPaneWSIgnoresInvalidResizeForSizer`: a resize with `cols: 0` leaves the count at 0.
- [ ] **Step 6: Run** `timeout 300 go test ./agent/internal/api/`. Expected: FAIL, undefined `NewSizers`.
- [ ] **Step 7: Implement.** A mutex-guarded counter map. A connection adds itself on its first valid resize that the pane accepts, and removes itself when the handler returns. `SessionsHandler` adds `sizers.Count(t.Label, sessionPaneIDs(session))`. `main.go` shares one tracker between both handlers; existing test callers pass nil.
- [ ] **Step 8: Mirror in `contracts.ts`**: `Pane` gains `width?: number; height?: number;`, `Session` gains `sizedBy?: number;`.
- [ ] **Step 9: Run** the Go gate and `cd web && timeout 600 npm run typecheck`. Expected: PASS.
- [ ] **Step 10: Commit** `feat(agent): report session size and who is setting it`.

### Task 2: Restore a terminal on connect

**Files:**
- Create: `agent/internal/tmux/restore.go`
- Modify: `agent/internal/api/ws.go`, `agent/cmd/agentmon-agent/main.go`, `hubd/internal/api/ws.go`
- Test: `agent/internal/tmux/restore_test.go`, `agent/internal/api/ws_test.go`, `agent/internal/api/ws_integration_test.go`, `hubd/internal/api/ws_test.go`

**Interfaces:**
- Produces: `tmux.RestoreSequence(ctx context.Context, run Runner, socket, pane string) ([]byte, error)`; `PaneIO.Restore func(ctx context.Context, socket, pane string) ([]byte, error)`; query parameter `restore=1` on both the hub and agent terminal routes.

- [ ] **Step 1: Write failing tests** in `restore_test.go`, with a fake runner returning one record of: `pane_height, cursor_x, cursor_y, cursor_flag, keypad_cursor_flag, bracket_paste_flag, mouse_standard_flag, mouse_button_flag, mouse_all_flag, mouse_sgr_flag`.
  - `10,2,1,1,1,1,0,1,0,1` gives exactly `"\x1b[0m\x1b[?1h\x1b[?2004h\x1b[?1002h\x1b[?1006h\x1b[8A\x1b[3G"`.
  - `10,0,9,0,0,"",0,0,0,0` gives `"\x1b[0m\x1b[?25l\x1b[1G"`: the unknown flag is skipped, and there is no upward move on the last row.
  - A non-numeric height or cursor position returns an error.
- [ ] **Step 2: Run** `timeout 300 go test ./agent/internal/tmux/ -run Restore`. Expected: FAIL, undefined.
- [ ] **Step 3: Implement** with one `display-message -p`. The cursor moves are relative to the last row, where the trimmed snapshot ends, because the client's screen may have a different number of rows. The mouse modes are 1000, 1002 and 1003, in that order.
- [ ] **Step 4: Write failing handler tests.**
  - `TestPaneWSRestoreAppendsState`: capture returns `"a\r\nb\r\n"`, restore returns `"<R>"`; with `restore=1` the first frame is `"a\r\nb<R>"`.
  - `TestPaneWSWithoutRestoreIsUnchanged`: the same without the parameter gives `"a\r\nb\r\n"`, and `Restore` is never called.
  - `TestPaneWSRestoreFailureSendsPlainSnapshot`: `Restore` errors; the frame is `"a\r\nb\r\n"`.
- [ ] **Step 5: Implement in `ws.go`** and wire it in `main.go`. Trim exactly one trailing `\r\n`.
- [ ] **Step 6: Write failing hub tests**: record the agent dial's raw query; a browser request with `restore=1` reaches the agent with `restore=1`, and one without it does not contain `restore`.
- [ ] **Step 7: Implement** `agentWSURL(rawURL, paneID, target string, restore bool) (string, error)`.
- [ ] **Step 8: Add an integration test**: run a program in a real pane that prints `\x1b[?2004h\x1b[?1h` and waits; connecting with `restore=1` yields a first frame containing `\x1b[?1h`, and `\x1b[?2004h` when that tmux knows `bracket_paste_flag`.
- [ ] **Step 9: Run** the Go gate. Expected: PASS.
- [ ] **Step 10: Commit** `feat: restore cursor and modes when a terminal connects`.

### Task 3: Background status stream

**Files:**
- Modify: `hubd/internal/api/events.go`
- Test: `hubd/internal/api/events_test.go`

**Interfaces:**
- Produces: `GET /api/v1/events?background=1`

- [ ] **Step 1: Write a failing test** `TestEventsHandler_BackgroundDoesNotCountAsPresent`, using the pipe writer from `TestEventsHandler_SnapshotAndDelta`: with `?background=1`, after the snapshot arrives, `Presence.Online("u1")` is false and a published change is still delivered. Without the parameter, `Online` is true.
- [ ] **Step 2: Run** `timeout 300 go test ./hubd/internal/api/ -run Background`. Expected: FAIL, online.
- [ ] **Step 3: Implement** by skipping only the presence block, and update the comment above it.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(hubd): background status stream that does not hold back push`.

### Task 4: Agent uploads

**Files:**
- Create: `agent/internal/uploads/uploads.go`, `agent/internal/api/uploads.go`
- Modify: `shared/session.go` (or a new `shared/upload.go`), `agent/cmd/agentmon-agent/main.go`
- Test: `agent/internal/uploads/uploads_test.go`, `agent/internal/api/uploads_test.go`

**Interfaces:**
- Produces:
  - `shared.MaxUploadBytes = 50 << 20`, `shared.UploadTimeout = 5 * time.Minute`
  - `shared.UploadResponse{Path string "path"; Size int64 "size"}`
  - `uploads.Store{Dir string; Now func() time.Time}`, `(Store) Save(name string, body io.Reader) (path string, size int64, err error)`
  - `api.UploadHandler(save func(name string, body io.Reader) (string, int64, error)) http.HandlerFunc`
  - Agent route `POST /uploads?name=`

- [ ] **Step 1: Write failing store tests.**
  - `TestSaveNames`: with time `2026-12-22 15:30:12`, saved base names match `^20261222-153012-[0-9a-f]{8}-<want>$` and stay directly inside `Dir`, for: `shot.png`→`shot.png`; `My photo 📷.png`→`My-photo-.png` with every run of disallowed characters collapsed to one `-`; `../../etc/passwd`→`passwd`; `C:\x\a.txt`→`a.txt`; `.bashrc`→`bashrc`; empty→`file`; a 300-character name ending `.png` is cut to its last 80 characters and still ends `.png`.
  - `TestSavePermissions`: directory 0700, file 0600, content and size match.
  - `TestSaveFailureLeavesNothing`: a reader that fails halfway returns its error (`errors.Is`) and the directory is empty.
  - `TestSaveRemovesOldFiles`: a file 15 days old is deleted, one 13 days old stays, and a subdirectory is untouched.
- [ ] **Step 2: Run** `timeout 300 go test ./agent/internal/uploads/`. Expected: FAIL.
- [ ] **Step 3: Implement**: clean up first (best effort), stream to a temp file in `Dir`, chmod, rename. Do not use `fsatomic.WriteFile`; it needs the whole file in memory.
- [ ] **Step 4: Write failing handler tests.**
  - Success is 201 with `{"path","size"}`.
  - A body of `MaxUploadBytes + 1` is 413 `{"error":"file is larger than 50 MB"}`.
  - Any other save error is 500 `{"error":"upload failed"}`, and is logged.
  - `TestUploadOutlivesServerReadTimeout`: a real server with `ReadTimeout: 200ms` and a body that takes 600 ms to send returns 201.
- [ ] **Step 5: Implement** with `http.MaxBytesReader` and `http.NewResponseController(w).SetReadDeadline`. Recognize 413 through `*http.MaxBytesError`.
- [ ] **Step 6: Register the route** behind `RequireBearer`, with `Dir` set to `~/.agentmon/uploads` from `os.UserHomeDir()`. If there is no home folder, log it and do not register the route.
- [ ] **Step 7: Run** the Go gate. Expected: PASS.
- [ ] **Step 8: Commit** `feat(agent): accept file uploads`.

### Task 5: Hub uploads

**Files:**
- Create: `hubd/internal/registry/upload.go`, `hubd/internal/api/uploads.go`
- Modify: `hubd/internal/api/router.go`, `hubd/internal/audit/audit.go`, `web/src/lib/contracts.ts`, `README.md`
- Test: `hubd/internal/registry/upload_test.go`, `hubd/internal/api/uploads_test.go`, `hubd/internal/audit/audit_test.go`

**Interfaces:**
- Consumes: Task 4's `shared` names and agent route
- Produces:
  - `(*Client) Upload(ctx context.Context, srv db.Server, name string, size int64, body io.Reader) (shared.UploadResponse, error)`, with `ErrUploadUnsupported` and `ErrUploadTooLarge`
  - `(*Recorder) FileUpload(ctx context.Context, principalID, resource, name string, size int64, ip, ua string)`, action `file.upload`, meta `{"name":…,"size":…}`
  - `POST /api/v1/servers/{id}/uploads?name=` → 201 `UploadResponse`

- [ ] **Step 1: Write failing client tests**: the body, bearer and escaped name (`a b&c.png`) arrive; 413 maps to `ErrUploadTooLarge`; 404 maps to `ErrUploadUnsupported`, **including with a 20 MB body, run 20 times**; an upload slower than the client's own `HTTP.Timeout` still succeeds.
- [ ] **Step 2: Implement.** Use a client with `shared.UploadTimeout` and the existing transport, set `ContentLength`, and send `Expect: 100-continue`. An agent without the route then answers 404 before any data is sent, instead of cutting the connection mid-body.
- [ ] **Step 3: Write failing handler and audit tests.**

  | Case | Response |
  |---|---|
  | Success | 201, plus one `file.upload` audit row on `server:<id>` |
  | No principal | 403, and the agent is not called |
  | Unknown server | 404 `unknown server` |
  | Name over 255 bytes | 400 `file name is too long` |
  | Declared size over the limit | 413 `file is larger than 50 MB`, agent not called |
  | Undeclared size that goes over the limit | 413, same message |
  | Agent too old | 501 `Update the agent on this server to send files` |
  | Agent unreachable | 502 `agent unavailable` |

  Also through the router: without a CSRF token, 403 `csrf`.
- [ ] **Step 4: Implement** the handler (authorize `terminal.write` first, extend the read deadline as in Task 4), the audit method and the route.
- [ ] **Step 5: Mirror** `export interface UploadResponse { path: string; size: number; }` in `contracts.ts`.
- [ ] **Step 6: README**: a short "Sending files" section covering where files go, the 50 MB and 14-day limits, that agents must be updated, and how to let Claude Code read the folder. Check the exact setting in the current Claude Code docs before writing it.
- [ ] **Step 7: Run** the Go gate and the web gate. Expected: PASS.
- [ ] **Step 8: Commit** `feat(hubd): send files to a session's host`.

### Task 6: Review and push

- [ ] **Step 1: Try it end to end** on this Mac with a throwaway config and tmux socket: run the agent and hub, sign in with curl, list sessions, connect with `restore=1`, upload a file, and confirm it on disk. Point `HOME` at a scratch folder.
- [ ] **Step 2: Run both gates**, and `make build` only if its cleanup leaves `git status` clean.
- [ ] **Step 3: Commit** the pending `CLAUDE.md` review rule as `docs: require multi-review at checkpoints`.
- [ ] **Step 4: Run** `/multi-review all --codex`. Fix what survives and rerun the gates.
- [ ] **Step 5: Push** `feat/native-app` to `origin`. Do not merge or push `main`.
- [ ] **Step 6: Hand over** the install steps: check out the branch on the hub, `docker compose up -d --build`, then rerun the installer on each host.
