# AgentMon

Self-hosted fleet monitor + browser terminal for tmux-based agent sessions, plus a hub-native orchestrator that runs GitHub epics (plan → implement → review → PR → gate-merge). Go hub + agents, React/TS web UI.

Read [`docs/PRINCIPLES.md`](docs/PRINCIPLES.md) before designing, building or reviewing anything: what AgentMon is for, what must never happen, and how it is built.

## Layout
- `hubd/` — hub server: API, registry, embedded web UI, orchestrator. Go.
- `agent/` — per-host agent: tmux bridge, lifecycle hooks, epic runner. Go.
- `shared/` — types shared by hub + agent. Go.
- `agent/internal/conversation/` — runs Claude Code or Codex in a session's tmux pane and serves the conversation on a private socket; `claude/` and `codex/` are the adapters.
- `web/` — the SPA (React 18, TS, Vite, Tailwind, TanStack Query/Router, xterm).
- `apple/` — the native iPhone, iPad and Mac app. `AgentMonKit` is the shared Swift package (`AgentMonCore` has no UI; `AgentMonUI` is SwiftUI); `AgentMon` is the Xcode project. Platform-specific code goes only in `AgentMonUI/Platform/` and the app target.
- `go.work` ties the three Go modules. `spike-0.5/` is a scratch spike — ignore it.

## Build & test (the gate)
- **Go:** `make test` (all 3 modules) — or `go test ./shared/... ./agent/... ./hubd/...`.
  If `GOCACHE` is read-only, prefix `GOCACHE=/tmp/agentmon-go-cache`.
- **Conversations:** `make check-conversations` checks them against the installed `claude` and `codex`, on your own plan; not part of `make test`.
- **Web:** `cd web && npm run typecheck && npm run test:run`.
  Add `npm run build` when you touch the service worker (`web/src/sw.ts`) or code it bundles.
- **Apple:** `apple/scripts/check.sh` (sharing rule, package tests, Mac and iOS builds). `AGENTMON_PASSWORD=… apple/scripts/dev-hub.sh` starts a throwaway hub, agent and tmux server to run the app against. `apple/scripts/ui-test.sh` runs the UI tests on several simulators at once. The full run takes about ten minutes and needs the owner's yes; the affected tests alone (`ONLY=AgentMonUITests/<Class>`) do not.
- **Conversation stand-in:** `agent/cmd/agentmon-standin` plays recordings as `claude` or `codex` in the tests; `AGENTMON_CONVERSATIONS="talk:claude other:codex"` has `dev-hub.sh` create conversations with it.
- **Full artifact:** `make build` (embeds the SPA + cross-compiled agents into the hub binary).

## Review
Run `/multi-review --codex` at every logical checkpoint (a finished phase or self-contained feature, with the gate passing) and once more over the whole change at the end, before calling it done.

## Conventions
- **Commits:** conventional prefixes (`feat(web):`, `fix(review):`, …). **Never** add a `Co-Authored-By:` / AI-attribution trailer.
- **`web/src/lib/contracts.ts` hand-mirrors the Go `shared` types** — change one, change the other; a new field must traverse DB → API → contract → UI. `apple/AgentMonKit/Sources/AgentMonCore/Models.swift` mirrors the fields the Apple app reads, `ConversationFormat.swift` the format in `agent/internal/conversation/format.go` and what counts as a `/clear` (`clears` in `codex/messages.go`), `HubClient.swift` the limits in `shared/upload.go` and `shared/conversation.go`, and `SessionRules.swift` (like `web/src/lib/session-name.ts`) the name rule in `shared/session.go`.
- **Verdict JSON keys are CAPITALIZED:** the Go `Verdict` struct carries only yaml tags, so `json.Marshal` emits `Findings`/`Unresolved`/… — `parseVerdict` reads those, not lowercase.
- **Platform requirements fail the gate closed:** `Decide` iterates
  `Project.Requirements` and escalates unless each id is reported `met` in the
  verdict's `Requirements` block (`json.Marshal` emits the CAPITALIZED
  `Requirements` key). `ParseVerdict` rejects out-of-domain `status`/`via`,
  empty ids, duplicate ids, and **multi-document blocks** (fail-closed, like a
  bad schema — it decodes exactly one YAML document and requires EOF, because
  `yaml.Unmarshal` silently drops everything after a `---` and a second document
  could smuggle a contradictory requirement past validation). A requirement
  added *after* an epic was imported — so the runner never reported it — fails
  **closed** as `(missing)`; that is the intended safe drift direction, not a bug.
- **Project `requirements` are the platform-invariant source of truth (epic #1):** each is `{id,text,check_cmd?}` stored as JSON in `projects.requirements` (TEXT, `NOT NULL DEFAULT '[]'`, mirrors `required_reviews`/`marshalStrings`). The `id` is a **server-derived, stable lowercase-kebab slug** (`normalizeRequirements`/`slugify`, `hubd/internal/api/requirements.go`): derived from `text` when absent, slugified (never re-derived from *edited* text) when supplied, and it is the **join key** the epic-02 gate/verdict match on — duplicate resolved ids are rejected (400). Snake_case DTO json tags (`id`/`text`/`check_cmd`), distinct from the CAPITALIZED Verdict caveat. The field is **inert**: epic-02 (gate reads it) and epic-03 (runner injects it + runs `check_cmd`) are the consumers.
- **Runner requirement carrier trust boundary (v1):** `plan-epics` copies exact
  platform requirement records into each private-repository epic issue body, and
  `epic-pipeline` executes a carried `check_cmd` verbatim. This is a conscious v1
  trust decision: issue editors are limited to the owner/runners and can already
  edit repository code the runner executes, matching `gate.go`'s owner/runner
  provenance assumption for PR verdict bodies. Hardening by executing commands
  from authoritative `Project.Requirements` or using signed delivery is deferred
  to v2; until then, never rewrite a carried command and always fail closed from
  its real exit status.
- **Terminals are shared tmux sessions:** an attached browser client's resize frame resizes the REAL pane. Watch-only views (e.g. the board preview) must pass `readOnly` to `TerminalView`, which suppresses input, resize, and focus.

## Deploy
`docker compose up -d --build` from the repo root (prod is behind Caddy). When rolling out orchestrator/agent changes, **rebuild the hub first, then update agents** — a mixed fleet degrades gracefully but isn't wire-compatible mid-migration.
