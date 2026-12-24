# Principles

How AgentMon should be built, for anyone who works on it, people and agents alike. A design document may decide the details; it should not go against this page without saying so.

## What it is for

One person runs several Claude Code and Codex sessions, on several machines, and works with them side by side every day from an iPhone, an iPad and a Mac. AgentMon shows which one needs them, and gets them there and typing at once.

## Product

- **One place to type in every window.** One click in a window, and typing works there.
- **Side by side.** Several sessions at once is the normal case, not the special one.
- **Only useful options.** A setting has to earn its place. That Claude or Codex has it is not a reason.
- **Quiet.** What needs attention is marked, not shouted. Colour means status and nothing else.
- **The same app everywhere.** Layout follows the space there is, not the device. As much code as possible is shared.
- **Native.** The platform's own controls and habits come before our own.
- **Plain words.** Short sentences, and no internal names or ids on screen.

## Never

Any of these is a failure, even if everything else works:

- Text reaches another session than the one it was written in.
- Something is approved that nobody pressed Allow for.
- A message is lost, or sent twice without anyone knowing. A message sent while the agent works still reaches it after Stop.
- A session says it works or waits when it does not.
- A window goes blank, freezes or crashes.
- An update interrupts a running conversation.

## Building

- **Simple first.** The least code that does it right. If a fix needs one special case after another, the design is wrong: change the structure.
- **No shortcuts.** Simple is about how, never about how well. What is left out is written down.
- **Show the failure first.** No guard, retry or counter for something nobody has shown to happen, with steps or a failing test.
- **Measure before deciding** when speed is the reason.
- **See it run.** Tests pass, and someone has looked at it on the screen it is for.
- **No failing tests carried along**, and none that only pass sometimes.
- **Borrow** rather than reinvent, with the licence kept beside the code.

## Security

- **One operator, private network.** Each operator runs their own hub. It is not meant for the public internet, and we do not build for hostile users of the same hub.
- **The hub decides.** It is the only thing a browser or app talks to, and the one place where access is checked. Agents only do what the hub has allowed.
- **Secrets stay where they are.** Agent secrets never reach a browser or app. AgentMon never handles the Claude or Codex sign-in on a host.
- **An agent may do much, and it is always said.** Agents can run with all permission checks off, as the operator chooses. The app shows that mode plainly and never turns it on in silence.
- **What an agent writes is not trusted by the app.** It cannot approve anything, open a link without asking, or crash the app.
- **This repository is public.** No names, addresses, accounts or real conversations in code, tests or recordings.
