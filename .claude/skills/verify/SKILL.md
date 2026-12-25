---
name: verify
description: How to see a change working in AgentMon - a throwaway hub with stand-ins for claude and codex, the app in a simulator, the web UI in a browser. Use after changing the app, the hub, the agent or the web UI, before saying that it works.
---

Run everything from the top of the repository.

## The throwaway hub

One hub runs at a time: it needs ports 18378 (hub) and 8377 (agent), and so do the app's UI tests. This says who has them, and fails if they are taken. Wait then; do not stop a process you did not start.

```bash
apple/scripts/check-ports.sh
```

Start it in the background:

```bash
AGENTMON_PASSWORD=look-password STANDIN_LOG=<folder> \
AGENTMON_SESSIONS="alpha beta notes" \
AGENTMON_CONVERSATIONS="talk:claude other:codex" \
apple/scripts/dev-hub.sh
```

It is ready when it prints `ready:`. Sign in at http://localhost:18378 as `dev`. The `status:` line gives a script that sets what a terminal session reports:

```bash
<status script> beta blocked    # or working, done
```

Conversations use a stand-in, never the real program. A message whose first word is the name of a recording in `agent/internal/conversation/testdata/{claude,codex}/` plays it: `command` asks for approval, `steps` uses tools. Any other message is answered with "You wrote: ...". `STANDIN_LOG` collects what each stand-in was sent.

## The app in a simulator

```bash
xcodebuild build -quiet -project apple/AgentMon/AgentMon.xcodeproj -scheme AgentMon \
  -derivedDataPath <build folder> -skipPackagePluginValidation \
  -destination 'generic/platform=iOS Simulator'
xcrun simctl install <device id> <build folder>/Build/Products/Debug-iphonesimulator/AgentMon.app
xcrun simctl launch <device id> local.AgentMon \
  -hubAddress http://localhost:18378 -openPanes "" -noBanners YES -steadyCursor YES
xcrun simctl io <device id> screenshot <file>.png
```

`xcrun simctl list devices booted` lists the running simulators. Others may be using them.

`simctl` cannot tap or type. For that, write a throwaway XCUITest in a copy of `apple/` with another bundle id. Look at an iPhone and an iPad, and on the iPad at several windows with the on-screen keyboard open for the lowest one, in landscape and portrait, also the first time something is opened.

To see a lost connection, stop the hub's own process with `kill -STOP <pid>` and let it go on with `kill -CONT <pid>`. `check-ports.sh` gives the pid; its path must be in the folder of your own `dev-hub.sh`. The app says "Offline" within about 45 seconds.

## The web UI

The hub serves the page that was built into it, so build before starting the hub:

```bash
make embed
```

This changes a tracked file, `hubd/internal/webui/dist/index.html`. Do not commit it.

Open http://localhost:18378 in a browser, or in headless Chrome with its own `--user-data-dir`. A conversation shows there as a plain record that cannot be answered.

## What this cannot show

- The real claude and codex: the stand-ins only replay recordings.
- Hardware keyboards, dictation, notifications and real devices.
- The Mac app while the screen is locked: windows are not drawn reliably, and UI tests cannot run.

## Afterwards

End `dev-hub.sh` by stopping the task or terminal it runs in. It then removes its folder and its tmux server; `check-ports.sh` shows that the ports are free.

The rest is for things you made yourself, one command at a time. These have not been tried yet:

- the app in your simulator: `xcrun simctl uninstall <device id> local.AgentMon`
- a simulator you booted: `xcrun simctl shutdown <device id>`
- the web build: `rm -r web/dist`
- the web build inside the hub: `rm -r hubd/internal/webui/dist`, then `git checkout -- hubd/internal/webui/dist/index.html`
