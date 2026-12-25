# AgentMon for iPhone, iPad and Mac

One native app for all three. It talks to your existing hub and needs iOS 27 or macOS 27.

- `AgentMonKit/` is the shared Swift package. `AgentMonCore` has no UI. `AgentMonUI` is the app's views.
- `AgentMon/` is the Xcode project, one target for all platforms, and the UI tests.
- Platform-specific code goes only in `AgentMonUI/Platform/` and `AgentMon/App/`. `scripts/check-sharing.sh`
  enforces this, also in CI.

## Before you connect

The hub and the agents must be built from a version of this repository that has the `apple/` folder. Update
the hub first, then the agents, as described under [Updating](../README.md#updating).

With an older hub or agent the app still works, except:

| Older | Missing |
|---|---|
| Agent | Session sizes, so no previews; an exact screen after reconnecting; sending files; [conversations](../README.md#conversations) |
| Hub | The same, and a Mac app in the background holds back the web app's push notifications |

The hub must have an `https://` address. Only debug builds accept `http://localhost`. It must also keep the
default `session_cookie.name`, `agentmon_session`.

## Build and run

You need Xcode 27 and an Apple developer team.

```bash
cp apple/Config/Local.example.xcconfig apple/Config/Local.xcconfig   # then fill in your team and bundle ID
open apple/AgentMon/AgentMon.xcodeproj
```

`Local.xcconfig` is ignored by git, so your team and bundle ID stay out of the repository.

To install on devices paired with this Mac, sign in once under Xcode > Settings > Accounts, unlock the
devices, and run:

```bash
xcrun devicectl list devices                          # shows the identifiers
apple/scripts/install-devices.sh <identifier>...
```

## Develop

```bash
AGENTMON_PASSWORD=dev-password apple/scripts/dev-hub.sh   # a throwaway hub, agent and tmux server
apple/scripts/check.sh                                    # the gate: package tests, Mac and iOS builds
apple/scripts/ui-test.sh                                  # UI tests on three simulators at once
```

Sign in to the throwaway hub at `http://localhost:18378` as `dev`. It uses its own tmux server and removes
everything when it stops.

## TestFlight

1. In App Store Connect, create the app with the bundle ID from `Local.xcconfig`, for iOS and macOS.
2. In Xcode, raise the build number. Then choose Product > Archive, once for Any iOS Device and once for Any Mac.
3. In the Organizer, choose Distribute App > TestFlight Internal Only for each archive.
4. In App Store Connect, add yourself to an internal testing group. Internal builds need no review.
