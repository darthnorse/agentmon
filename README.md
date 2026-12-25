# AgentMon

**A multi-server, mobile-first dashboard for supervising AI coding agents.**

AgentMon shows the live terminal sessions from every one of your development servers in one place, surfaces
the ones that need you (an agent waiting for input or approval) first, and lets you jump into any of them —
from your desktop or your phone — to answer, approve, or course-correct. When a session you're *not* looking
at gets blocked, AgentMon tells you: an in-app toast and sound, or a push notification when your phone is
asleep.

It's built for the common reality of running several Claude Code or Codex sessions across several boxes:
status *is* navigation, and the thing you most need is "which agent needs me, and let me get to it now."

> **Status:** v1. Single-operator by design (each operator runs their own hub). LAN / private-network use —
> not built for public internet exposure. See [Security & network posture](#security--network-posture).

---

## Contents

- [Features](#features)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Quick start](#quick-start) — stand up the hub and enrol agents
- [Configuration reference](#configuration-reference)
- [Using AgentMon](#using-agentmon) — watch and drive live sessions
- [Conversations](#conversations) — Claude Code and Codex as messages, in the native app
- [Orchestration — running epics end to end](#orchestration--running-epics-end-to-end) — let it plan / implement / PR issues for you
- [Updating](#updating)
- [Security & network posture](#security--network-posture)
- [Development](#development)
- [License](#license)

---

## Features

- **One hub, many servers.** A single browser/PWA UI aggregates `tmux` sessions from any number of servers,
  each running a lightweight agent. Agents are never browser-reachable — the hub is the only user-facing
  surface and the single authorization point.
- **Real terminals, real persistence.** Sessions are `tmux` sessions, so your agents keep running when you
  close the tab, your phone sleeps, the hub restarts, or you SSH in directly. Full scrollback, touch
  scrolling, and a mobile key bar (Esc / Ctrl / Tab / arrows / paste).
- **Live state, blocked-first.** Claude Code and Codex hooks drive per-session state — `blocked` / `done` / `working`
  / `idle` — shown as colored dots per session, with blocked sessions (and the hosts holding them) always
  floated to the top. "Next blocked" jumps you to the next one. Each session is tagged `claude` / `codex`
  so you can tell at a glance which agent runs where.
- **Cross-session attention alerts.** When a *different* session goes `blocked`, you get an in-app
  toast + sound + vibrate while AgentMon is open, and a **Web-Push** notification when it's backgrounded or
  your phone is asleep (install it as a PWA first — required on iOS).
- **Native app for iPhone, iPad and Mac** — the same sessions with a real keyboard, a grid, previews and
  file sending. See [`apple/README.md`](apple/README.md).
- **Conversations** — Claude Code and Codex as messages instead of a terminal, in the native app. Several side
  by side, with approvals and questions answered in place. See [Conversations](#conversations).
- **Installable PWA** — add it to your home screen for a full-screen mobile terminal and push notifications.
- **Create, rename + kill sessions from the UI** — spin up a new project session on any server (see
  [`session_dirs`](#agent-agenttoml)), rename one inline from its terminal header or the session list, or
  kill one from the sidebar's ⋯ menu.
- **Admit agents from the web** — newly-installed agents show up as a *pending* banner; **Approve** or
  **Reject** them from the dashboard (the trust gate, no CLI needed).
- **One-command install + upgrade** — `sudo bash -c "$(curl -fsSL <hub>/install.sh)"` enrolls a new agent,
  updates an existing one in place, and offers (Y/n) to wire up detected Claude Code and Codex state hooks.
- **Per-user preferences** — terminal theme + font size (separately tunable for desktop and mobile), and an
  optional "alert me when a session finishes" toggle.

---

## How it works

```text
        (your browser / phone)                        (internal LAN)

  You ───────────────────────▶  AgentMon HUB  ─────────────┬──▶ agentmon-agent @ server-A ──▶ tmux
 browser   HTTPS + WSS         single container            ├──▶ agentmon-agent @ server-B ──▶ tmux
 mobile/PWA                    hubd + embedded SPA          └──▶ agentmon-agent @ server-C ──▶ tmux
                               auth + relay + state
```

- **`agentmon-hubd`** — one container, anywhere on your LAN. Serves the web UI, authenticates you, relays
  terminal WebSockets to the agents, aggregates state, sends push notifications, and stores everything in a
  single embedded SQLite file. It's the only thing you expose to a browser.
- **`agentmon-agent`** — one small static Go binary per server, installed as a systemd service bound to the
  internal LAN. It drives `tmux` (via control mode), reports sessions and state to the hub, and mechanically
  enforces what the hub authorizes. Agents hold per-server secrets that never reach the browser.

The hub and agents live on the same internal network. How *you* reach the hub (on-site, or via your own VPN)
is your network's concern — AgentMon only assumes the hub is reachable by your browser and the agents are
reachable by the hub.

---

## Requirements

- **Hub:** Docker + Docker Compose (the hub ships as a single container). Put it behind a TLS reverse proxy
  (Caddy/nginx) for HTTPS, or terminate TLS however you like — cookies/CSRF want a stable origin.
- **Each server:** Linux with `systemd`, `tmux` (3.x), and `curl`. amd64 or arm64. A non-root service
  account is recommended.
- **For live agent state:** Claude Code or Codex (hooks are how AgentMon learns `blocked` / `done` / `working`).

---

## Quick start

### 1. Run the hub

```bash
git clone <this-repo> agentmon && cd agentmon
cp deploy/hub.config.example.yaml deploy/data/config.yaml   # then edit it (step 2)
docker compose up -d --build
```

The compose project name is pinned to `agentmon`, so `docker compose up -d --build` always rebuilds and
recreates the same container from the repo root. The config + SQLite DB live in `./deploy/data` (bind-mounted
to `/data`).

### 2. Configure the hub (`deploy/data/config.yaml`)

```yaml
# Where the hub binds. Direct LAN: 0.0.0.0:8378. Behind Caddy: 127.0.0.1:8080.
listen: "0.0.0.0:8378"

# The URL browsers + agents use to reach the hub (baked into the served installer,
# and enforced as the required Origin for logins / mutating requests).
external_origin: "https://agentmon.example.lan"

# true ONLY behind a trusted TLS proxy that sets X-Forwarded-Proto/For; then `listen`
# above MUST be loopback/firewalled. false for direct LAN (http).
trust_forwarded_proto: true

data_dir: "/data"
session_cookie: { name: "agentmon_session", ttl: "168h" }
login_rate_limit:  { max_attempts: 5,  window: "15m" }
enroll_rate_limit: { max_attempts: 30, window: "1m" }

# Optional. Web-Push needs a VAPID "subject" (a mailto:/URL contact); defaults to external_origin.
# vapid_subject: "mailto:you@example.com"

# Optional. The epic orchestrator stays completely DORMANT until github.token is
# set (and does nothing until a project is registered). Fine-grained PAT scoped
# to ONLY the orchestrated repos: contents + issues + pull requests read/write (metadata auto).
# github:
#   token: "github_pat_..."
#   webhook_secret: ""   # optional; polling covers everything, a webhook only lowers latency
```

Apply config-only changes with `docker compose restart agentmon-hub` (config is read at startup).

### 3. Sign in

On first run (an empty database) the hub seeds a default login — **`admin` / `changeme123`** — so it's
reachable immediately. Open `external_origin` in a browser, sign in, and **change the password** from the
Settings menu (⚙); a banner nudges you until you do.

Prefer the CLI, or need to reset a forgotten password?

```bash
docker compose exec agentmon-hub /agentmon-hubd user set-password --username you --config /data/config.yaml
# prompts for a password on stdin (or set AGENTMON_PASSWORD)
```

### 4. Install an agent on each server

The hub serves a templated installer. On each box you want to monitor:

```bash
sudo bash -c "$(curl -fsSL <external_origin>/install.sh)"
# add overrides after a -- :
#   sudo bash -c "$(curl -fsSL <external_origin>/install.sh)" -- --user=U --socket=S --hooks=claude|--hooks=codex|--hooks=all|--no-hooks --dry-run
```

(Use the `bash -c "$(curl …)"` form rather than `curl … | sudo bash` so the script's input is your
terminal — that's what lets the hooks **Y/n** prompt below actually read your answer. Piping still works, it
just can't prompt.)

It downloads the right binary (checksum-verified), enrolls with the hub, and installs + starts the
`agentmon-agent` systemd unit. `--dry-run` shows exactly what it would do without changing anything. The
installer is **idempotent**: re-running it on a host that's already installed just swaps the binary in place
and restarts (keeping its enrollment + config) — so the same command is also the [upgrade path](#updating).
(Prefer a manual install? See `deploy/agent.example.toml` and `deploy/agentmon-agent.service`.)

> **The agent watches one user's tmux — make sure it's the right user.** By default it runs as whoever runs
> the installer: **`root` if you're logged in as root**, or your login name if you install with `sudo` from a
> normal account (it uses `$SUDO_USER`). If that differs from the user whose agents/tmux you want to
> monitor, pass `--user=<that-user>` (e.g. `--user=root`) — otherwise the agent watches the wrong tmux and
> the server shows **no sessions**.
>
> **Sockets:** by default the agent watches a dedicated **`agentmon`** tmux socket — never your normal
> `tmux` sessions — so it sees only what you deliberately put there: run monitored work with
> `tmux -L agentmon …`. Pass `--socket=default` to watch your standard socket instead, or `--socket=<name>`
> for another.

### 5. Admit the agent

A freshly-installed agent is **pending** until you approve it — admitting is the trust gate (the hub only
dials + relays agents you've admitted). The easiest way is the **web UI**: a *"N agents pending approval"*
banner appears at the top of the dashboard showing each agent's hostname + dial URL + os/arch, with
**Approve** / **Reject** buttons. Or from the hub CLI:

```bash
docker compose exec agentmon-hub /agentmon-hubd server list
docker compose exec agentmon-hub /agentmon-hubd server approve <hostname>
```

The server then appears in the UI with its live sessions. (`server revoke` / `server rm` to undo.)

### 6. Enable coding-agent state (hooks)

The live `blocked` / `done` / `working` dots come from lifecycle hooks, and **the installer offers to set
them up for you**. It detects both Claude Code (the run-user's `~/.claude`, or a `claude` binary on that
user's `PATH`) and Codex (`~/.codex`, or a `codex` binary). If either client is missing AgentMon hooks, it
asks once and names every detected client it will configure. For example, when both are present:

```
Claude Code and Codex detected. Install AgentMon hooks for live agent state? [y/N]
```

For the prompt to read your answer, the script's stdin must be your terminal — which is exactly why the
install command uses **`sudo bash -c "$(curl …)"`** rather than `curl … | sudo bash`. (If you *pipe* it,
the keyboard isn't reachable through the pipe + `sudo`'s pty, so the installer detects that, skips the
prompt, and tells you which explicit `--hooks=...` mode to re-run.) Saying **yes** generates a hook token,
wires it into `agent.toml`, and merges hooks into the run-user's global `~/.claude/settings.json`,
`~/.codex/hooks.json`, or both. The merge is idempotent and preserves unrelated user hooks. If neither
client is detected, the installer skips hook setup silently.

Override automatic detection and the prompt with an explicit mode:

```bash
sudo bash -c "$(curl -fsSL <external_origin>/install.sh)" -- --hooks=claude
sudo bash -c "$(curl -fsSL <external_origin>/install.sh)" -- --hooks=codex
sudo bash -c "$(curl -fsSL <external_origin>/install.sh)" -- --hooks=all
sudo bash -c "$(curl -fsSL <external_origin>/install.sh)" -- --no-hooks
```

Bare `--hooks` remains an alias for `--hooks=claude` for compatibility with earlier AgentMon installers.

To wire hooks manually:

```bash
agentmon-agent hooks install --provider claude --settings ~/.claude/settings.json
agentmon-agent hooks install --provider codex  --settings ~/.codex/hooks.json
agentmon-agent hook-test --event PermissionRequest   # run inside the monitored tmux pane to verify
```

The one-command installer targets the run-user's standard `~/.codex/hooks.json`. If that user launches
Codex with a custom `CODEX_HOME`, install manually with `--settings "$CODEX_HOME/hooks.json"`; the root
installer cannot reliably reconstruct a user's future runtime environment.

Restart active Claude Code or Codex sessions after changing their hook configuration. Codex may show a
one-time hook-trust confirmation; review and approve the AgentMon curl command so the hooks can run. Codex maps
`SessionStart` to `idle`, prompt/tool activity to `working`, `PermissionRequest` to `blocked`, and `Stop` to
`done`. Codex does not expose Claude's `SessionEnd` hook, so AgentMon prunes state when a pane disappears from
a successful tmux discovery. If Codex exits back to a shell in the same pane, the last state can remain until
another agent emits `SessionStart`. Hook behavior is independent of the selected Codex model, including Sol.

The web UI tags each session `claude` / `codex` from the pane's foreground process
name. This expects the **native builds** — an npm-wrapped install runs as `node`
and shows no tag (the tag reappears once the session restarts under a native binary).

Without hooks, sessions still show and are fully usable — they just read `unknown` instead of live state.

---

## Configuration reference

### Hub (`config.yaml`)

| Key | Purpose |
|---|---|
| `listen` | Bind address. Loopback when behind a TLS proxy. |
| `external_origin` | The URL browsers/agents use; enforced as the required `Origin`. |
| `trust_forwarded_proto` | `true` only behind a trusted proxy that sets `X-Forwarded-*`. |
| `data_dir` | Where `agentmon.sqlite` + `config.yaml` live (bind-mounted). |
| `session_cookie` | `{ name, ttl }` for the login cookie. |
| `login_rate_limit` / `enroll_rate_limit` | `{ max_attempts, window }`. |
| `vapid_subject` | Web-Push contact (`mailto:`/URL); defaults to `external_origin`. |
| `github` | `{ token, webhook_secret }` — orchestrator credentials; unset = orchestrator dormant. |
| `orchestrator` | Optional tuning: `{ tick: 15s, planning_timeout: 2h, implementing_timeout: 8h, reviewing_timeout: 2h, max_attempts: 2 }` (defaults shown). |

### Agent (`agent.toml`)

Usually written by the installer at `/etc/agentmon/agent.toml`. Key fields:

```toml
listen        = "0.0.0.0:8377"          # LAN interface the hub dials
server_id     = "web-01"
hub_token     = "file:/etc/agentmon/hub_token"      # per-server bearer secret
directive_key = "file:/etc/agentmon/signing_key"    # HMAC key for relay directives
scrollback_lines = 5000

[[targets]]
  os_user     = "dev"     # which OS user's tmux
  socket_name = ""        # tmux -L socket (empty = that user's default socket)
  label       = "default"

# Directories in which "New session" is allowed to create a session's working dir.
# Optional; defaults to the agent user's home. See "Creating a session" below.
session_dirs = ["/home/dev/projects", "/srv/work"]
```

> **`session_dirs`** is the allow-list of root directories a UI-created session may start in. When you create
> a session and choose a working directory, the agent requires it to be an existing directory **inside** one
> of these roots (symlinks resolved, `..` traversal blocked) before it runs `tmux new-session -c <dir>`. If
> you omit a directory, the first root is used; if `session_dirs` is unset, it defaults to the agent user's
> `$HOME`. This keeps session creation confined to directories you explicitly sanction rather than anywhere
> on the filesystem. A custom start *command* is optional: when set, the agent runs it as the session's
> shell-command and the session ends when it exits (the orchestrator's kickoff path uses this; the web UI
> does not expose it). Omitted, new sessions start your default shell.

**Runner CLI (orchestrator hosts).** The installer symlinks `agentmon` →
`agentmon-agent` and installs the runner skills into the run user's
`~/.claude/commands/` (`epic-pipeline`, `plan-epics`) and
`~/.codex/skills/<name>/SKILL.md` (`epic-pipeline`, `plan-epics`). The two hosts
use different mechanisms: Claude Code loads slash commands from
`~/.claude/commands/`, while Codex loads skills from `~/.codex/skills/` and does
**not** read `~/.codex/prompts/` (verified on codex-cli 0.144.3). Inside a
monitored session:

```bash
agentmon report --epic 16 --stage implementing   # runner stage reports
agentmon doctor                                  # validate a project host (gh auth, clone, reporter, providers)
agentmon import-epics --dir docs/plan            # epic files → GitHub issues (idempotent)
```

---

## Using AgentMon

- **Desktop** — a sidebar tree (servers → sessions, with rollup dots, blocked-first) plus a tiled terminal
  grid (open tiles stay live so scrollback survives). **Next blocked** (button or the `n` key) jumps you to
  the next session needing attention.
- **Mobile** — an attention inbox sectioned into **Needs attention / Done / Working / Idle**, tap into a
  full-screen terminal with the key bar, answer, and move on. Add it to your home screen (PWA) for the full
  viewport and push notifications.
- **Creating a session** — "New session", pick the server, name it (the name becomes the `tmux` session name
  and the project label), optionally choose a directory (constrained to `session_dirs`), and it opens.
- **Attention alerts** — on by default in-app (toast + sound + vibrate) for sessions going `blocked`. Tap
  **Enable alerts** to grant notification permission and receive **Web-Push** when AgentMon is
  backgrounded/asleep. On iOS you must add AgentMon to your home screen first (Apple requires an installed
  PWA for push).
- **Settings** (gear icon) — terminal theme + font size (desktop and mobile separately), and an optional
  "alert when a session finishes (done)" toggle.

### Sending files to a session's host

`POST /api/v1/servers/{id}/uploads?name=<file name>` with the raw file as the body stores it on that host and
returns its absolute path, ready to paste into a prompt. The [native app](apple/README.md) uses it; the web UI does not yet.

- Files land in `~/.agentmon/uploads/` of the user the agent runs as, never in a project directory.
- The limit is 50 MB per file. Uploads older than 14 days are removed at the next upload.
- Both the hub and that host's agent must be up to date.

Claude Code may ask before reading outside its project. To allow just this folder, read-only, add this to
`~/.claude/settings.json` on the host:

```json
{ "permissions": { "allow": ["Read(~/.agentmon/uploads/**)"] } }
```

---

## Conversations

In the [native app](apple/README.md) a session can be a **conversation**: the agent on the host runs Claude Code
or Codex in the session's `tmux` pane, and the app shows it as messages with a message box, not as a terminal.
Conversations and terminals sit side by side in the same grid.

- **Start one** with **New session**: choose Claude or Codex, and a folder within
  [`session_dirs`](#agent-agenttoml). **Permissions** starts at **Skips all checks**. Choose **As set on the
  host** to keep the host's own settings.
- **Approvals and questions** are cards with buttons: allow or refuse a command or an edit, or pick an answer.
  You can also write one in the message box.
- **The message box** takes files, lists the program's commands when you type `/`, and has a menu for the
  permission mode and the model. Its button stops the agent while the box is empty.
- **Background tasks**, the commands and helpers that go on beside the conversation, are listed with their
  output, and can be stopped one by one.
- **Open in terminal** in the session's menu goes on with the same conversation in Claude's or Codex's own
  terminal. **Open as conversation** does the reverse, also for a session that you started in a terminal
  yourself. Neither is available while the agent works or waits for an answer.

In the web UI, a conversation is plain text that you can read but not answer.

> **Starting an agent in a folder lets that folder's own settings run**, and those can contain commands. Only
> start one in a folder you trust.

A host needs:

- **Claude Code or Codex, installed and signed in** as the user the agent runs as, and on the `PATH` of that
  user's login shell. AgentMon does not handle the sign-in. A newly installed program shows up in the app
  within about five minutes.
- **An up-to-date agent**, and a hub [updated](#updating) before it. With an older agent the app offers only
  terminals on that host.
- **[Hooks](#6-enable-coding-agent-state-hooks)**, but only for **Open as conversation**: they tell AgentMon
  which conversation a terminal is running.

A conversation goes on while its agent is updated, on the version it was started with. **Restart
conversation** in the session's menu moves it to the new one.

`make check-conversations` tries conversations with the `claude` and `codex` installed on the machine you run
it on. It sends real messages, so it uses your own plan.

---

## Orchestration — running epics end to end

Beyond watching sessions, AgentMon can **run the work for you**: it turns GitHub issues into *epics* and
drives each one through **plan → implement → review → PR → gate-merge** in a fresh `tmux` session on one of
your hosts, pinging you only at the decision points. The orchestrator stays completely **dormant** until you
give the hub a token *and* register a project — nothing below affects the interactive monitor above.

Here is the whole thing, start to finish.

### 1. Give the hub a GitHub token (once)

Add a `github.token` to the hub's config file — **`deploy/data/config.yaml`** on the hub host (the file you
created in [Quick start](#quick-start), bind-mounted to `/data` inside the container). Use a PAT scoped to
**only** the repos you'll orchestrate — **Contents**, **Issues**, and **Pull requests** = *read & write*
(**Metadata** read is added automatically). There's no "Checks" permission to grant — that's a GitHub App
permission; the hub reads CI check status with the repo read those grants already include.

```yaml
# in deploy/data/config.yaml
github:
  token: "github_pat_..."
  # webhook_secret: ""   # optional; polling already covers everything, a webhook just lowers latency
```

The config is read at startup, so apply it with `docker compose restart agentmon-hub`. The **Projects** link
appears in the header once the token is set.

### 2. Prepare a runner host (once per host)

A project runs on one of your agent hosts. That host needs:

- The **agent installed** (see [Quick start](#quick-start)) and the coding-agent CLI on its `PATH`
  (`claude` and/or `codex`).
- **`gh auth login`** as the user the sessions run as (the runner uses `gh` for PRs), and for Codex a
  one-time interactive **hook-trust** the first time you run it.
- A **clone of the repo** in a working directory the agent user can write to.

### 3. Register the project (in the UI)

Open **Projects → New project** and fill in:

| Field | What it is |
|---|---|
| **Repo** | The GitHub `owner/repo` — just those two path segments, e.g. `octocat/hello-world`. **Not** a URL and **not** just the owner (so from `https://github.com/octocat/hello-world.git` you'd enter `octocat/hello-world`). |
| **Host** | which agent runs the sessions |
| **Target** | the host's `tmux` socket — leave blank for the default |
| **Workdir** | the repo clone from step 2 |
| **Base branch** | usually `main` |
| **Provider** | `claude` or `codex` (per-epic override below) |
| **Required reviews** | e.g. `cross-model` — verdicts must include these before an auto-merge |
| **Max parallel** | how many epics run at once (start at **1**) |

The form's **doctor-verify** step spawns `agentmon doctor` in a real session on the host — green means the
host is wired correctly (auth, hooks, provider, workdir). Fix anything red before continuing.

### 4. Turn work into epics

An issue becomes an epic when it carries the **`agentmon:run`** (run it now) or **`agentmon:epic`** label.
Three ways to get there:

- **Plan a PRD into epics** — click **Plan epics…** on the project header (or run the `/plan-epics` skill in
  a session). It walks you from a PRD/phase down to per-epic markdown files, then:
  ```bash
  agentmon import-epics --dir <dir> --repo owner/repo   # add --dry-run to preview
  ```
  creates the GitHub issues with their labels and `Blocked-by:` links.
- **An existing issue** — just add the `agentmon:run` label to it.
- **One-off from the board** — **Run issue…** on the project header, paste the issue number or URL.

### 5. Watch the board, answer at the gates

Epics move across the board columns — **Queued → Working → PR open → Needs you → Done** (the fine-grained
stages *planning / implementing / reviewing* all live under **Working**). Open an epic to get its drawer:
the committed **plan**, the review **verdict**, stage history, and a **live terminal** preview of its
session. When an epic needs a human it lands in **Needs you** (and, if you've enabled Web-Push, notifies
you with a deep link straight to the drawer). Your options there:

- **Approve plan** — release a `plan-gate` epic to start implementing.
- **Approve & merge** — merge a `pr-gate` epic once you're happy.
- **Cancel** / **Retry** — stop an epic, or re-run it (a fresh attempt, or resume from where it stalled).
- **Guidance** — type a note straight into the session to unblock the runner.

### Label dials (per issue)

Labels are the knobs — set them on the issue (the `/plan-epics` skill writes them into the epic frontmatter):

| Label | Effect |
|---|---|
| `agentmon:run` / `agentmon:epic` | Enrol the issue as an epic (`:run` = start now) |
| `plan-gate` | Pause after planning so you approve the plan before any code is written |
| `pr-gate` | **You** merge the PR — no auto-merge |
| `pipeline:light` | Skip the committed plan + checkpoints (small, low-risk fixes) |
| `agent:claude` / `agent:codex` | Override the project's provider for this one epic |

### When does it merge on its own?

By default an epic **auto-merges** the moment CI is green **and** the review verdict is clean — no unresolved
findings, tests passing, the runner didn't flag uncertainty, and every required review is present. Anything
murky escalates to **Needs you** instead of guessing. The `pr-gate` label always hands you the final merge.

### Troubleshooting

- **Board says "dormant"** → no `github.token` in `deploy/data/config.yaml`, or the hub wasn't restarted
  after adding it (`docker compose restart agentmon-hub`).
- **A runner shows "session ended"** → the project's **Target** doesn't match where the session actually
  runs; re-check it and re-run doctor.

#### The `agentmon doctor` host check

Registration runs `agentmon doctor` on the host (you can also run it by hand, **from the project's workdir,
inside a monitored tmux session**). It verifies every prerequisite; here's what each failure means and how
to fix it. The checks for a provider you don't use show as `– … not detected` and can be ignored.

| Failing check | Fix |
|---|---|
| `repo derivation (cwd is a clone)` | Run doctor from inside the project's cloned workdir (it reads `owner/repo` from the `origin` remote), or pass `--repo owner/repo`. |
| `gh auth` | `gh auth login` as the user the sessions run as, on that host. |
| `gh repo access (owner/repo)` | The signed-in `gh` account can't see that repo — check the login and that the repo name matches. |
| `git fetch origin main` | The clone's `origin` can't fetch the base branch — fix its auth/remote, or the base-branch name. |
| `reporter dry-run` | Run doctor **inside a monitored tmux session** (the probe needs a live pane), and confirm `/etc/agentmon/agent.toml` exists on the host. |
| `provider binaries` | Only fails when **neither** `claude` nor `codex` is on PATH. Install one and make sure the **agent service's** PATH resolves it (e.g. add `/root/.local/bin` to the unit's `PATH`). |
| `claude epic-pipeline skill` / `codex epic-pipeline prompt` | Run `agentmon install-skills` on that host. |
| `codex sandbox config` | Edit `~/.codex/config.toml` — see below. |
| `codex hooks trust` | Run `codex` once interactively on that host and **trust its hooks** — otherwise every runner session hangs at the trust prompt. |

**Codex sandbox config** is the fiddly one. Codex runs in a *workspace-write* sandbox that, by default,
keeps `.git` read-only and blocks loopback networking — so runners can't commit or run test gates. In
`~/.codex/config.toml` **on that host** (it's per-host, so a config on one box doesn't help another):

```toml
# sandbox_mode defaults to workspace-write for interactive sessions -- only set it
# if you've pinned it read-only elsewhere. (danger-full-access skips these checks.)
[sandbox_workspace_write]
network_access = true              # test + reporter processes bind 127.0.0.1
writable_roots = [
  "/path/to/your/clone/.git",      # the workdir you registered, plus /.git
  "/home/<run-user>/worktrees",    # where every epic worktree is created
]
```

Codex keeps each writable root's *top-level* `.git` read-only, so listing the repo root isn't enough — the
`.git` path itself must be in `writable_roots`.

**Both roots are required.** Runners create each epic's worktree under `$HOME/worktrees` (deliberately
narrow: a sibling-of-the-clone worktree would need `$HOME` itself writable, and `$HOME` holds `~/.ssh`,
`~/.codex/config.toml` — the sandbox's own bounds — and `~/.claude/settings.json`, whose hooks run
*outside* the sandbox). The installer creates the directory, but creating it does not make it writable
inside the sandbox: without the explicit root, the runner's first `git worktree add` dies with
"Read-only file system" and **no codex epic can start**. Re-run doctor after editing — it checks for both.

---

## Updating

There's no auto-update — agents keep running their current binary until you update them. Update the **hub
first** (so it serves the new agent binary), then the agents.

- **Hub:** `docker compose up -d --build` — rebuilds + recreates the container, re-embeds the latest agent
  binaries, and re-bakes their checksums into the served `install.sh`.
- **Agents:** re-run the same installer on each host. It detects the existing install and swaps the binary in
  place — **no re-enroll, config + secrets preserved** — or reports "already up to date":
  ```bash
  sudo bash -c "$(curl -fsSL <external_origin>/install.sh)"
  ```
  Updating restarts the agent service, but **your monitored tmux sessions survive it** — the installer sets
  `KillMode=process` on the unit, so a restart signals only the agent process, never the tmux server it
  watches (whose sessions live in the same cgroup). (To force a clean re-enroll instead — e.g. after wiping
  the hub — `rm -rf /etc/agentmon` first, then run it.)

**Updating several hosts at once** — a shell loop over SSH (uses your existing keys). Each entry is
whatever `ssh <entry>` reaches that agent by — connect as **root** (`root@host`) or as a user with
**passwordless `sudo`**. The remote command elevates with `sudo` only when it isn't already root, so it
also works on minimal root environments (e.g. Proxmox VMs) where `sudo` isn't installed:
```bash
HOSTS=(root@host1 root@host2 alias3)
for h in "${HOSTS[@]}"; do
  echo "=== $h ==="
  ssh "$h" 'SUDO=; [ "$(id -u)" = 0 ] || SUDO=sudo; $SUDO bash -c "$(curl -fsSL <external_origin>/install.sh)"' \
    || echo "  !! $h FAILED"
done
```

Over SSH there's no terminal on the script's stdin, so the hooks Y/n prompt is **skipped** — the loop
above updates binaries but never touches hook config. To also wire up state hooks, pass the explicit
mode (idempotent, safe to repeat) by appending it to the remote command:

```bash
  ssh "$h" 'SUDO=; [ "$(id -u)" = 0 ] || SUDO=sudo; $SUDO bash -c "$(curl -fsSL <external_origin>/install.sh)" -- --hooks=all'
```

(`--hooks=claude` or `--hooks=codex` to wire just one client; hosts differ → set the flag per host.)

---

## Security & network posture

AgentMon is remote shell access — treat it like SSH.

- **LAN / private network only.** No public internet exposure in v1. Front it with a TLS proxy reachable only
  on your network (or your own VPN).
- **The hub is the only browser-facing surface.** Agents listen on the internal LAN only and are never
  exposed to browsers. Per-server agent tokens and signed relay directives never reach the client bundle.
- **One enforcement point.** Every request resolves to a principal and passes through a single
  `authorize()` chokepoint (single-operator in v1; the seam keeps multi-user/SSO additive later). Login is
  rate-limited; the local password is stored as a hash. Cookies are HttpOnly; CSRF + Origin checks guard
  mutating requests and WebSocket upgrades.
- **Run agents non-root.** Prefer a dedicated service account; constrain `session_dirs`.
- Single-operator by design: a team runs multiple AgentMon instances rather than roles inside one hub.

---

## Development

```bash
make test                 # Go unit tests across all modules
make check-conversations  # conversations with the installed claude and codex, on your own plan
make build                # build the SPA + both Go binaries (CGO_ENABLED=0)
cd web && npm test        # web (vitest)
cd web && npm run dev     # SPA dev server, proxies /api + /ws to a local hubd
```

Repo layout:

| Path | What |
|---|---|
| `shared/` | Wire contracts shared by hub + agent (`agentmon/shared`) |
| `agent/` | Per-server `agentmon-agent` (`agentmon/agent`) |
| `hubd/` | Central `agentmon-hubd` control plane (`agentmon/hubd`); embeds the SPA |
| `web/` | Vite + React + TypeScript SPA |
| `apple/` | Native iPhone, iPad and Mac app ([its README](apple/README.md)) |
| `deploy/` | Dockerfile, compose, Caddy + systemd examples |
| `docs/superpowers/` | Phase specs + carryovers |
| `agentmon-design.md` | The full design spec |

---

## License

See [`LICENSE`](LICENSE).
