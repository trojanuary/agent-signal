<p align="center"><img src="Resources/AppIcon.png" width="128" alt="AgentSignal icon"></p>

# AgentSignal

**A project manager for your AI coding agents, in the menu bar.** One click shows who needs you,
where each project stands, and how much of every account's limits you have left. Then act on it
right there.

- **Act, not just watch.** Allow or deny a permission prompt from the menu bar, and **Open**
  jumps to the exact terminal tab or app chat.
- **Every account's limits side by side.** 5-hour and weekly limits for personal and work
  accounts, with a warning when you're on pace to run out before the reset.
- **Your work by project**, not just a list of sessions.
- **Four agents in one place:** Claude Code, Codex, opencode and Antigravity, plus Claude Code and
  Codex cloud sessions.

Free and open source. You don't need to create an account, and we don't run any servers, so your data stays between you and your agents.

[![CI](https://github.com/trojanuary/agent-signal/actions/workflows/ci.yml/badge.svg)](https://github.com/trojanuary/agent-signal/actions/workflows/ci.yml)
[![Download](https://img.shields.io/github/v/release/trojanuary/agent-signal?label=download)](https://github.com/trojanuary/agent-signal/releases/latest/download/AgentSignal.dmg)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)

<p align="center">
  <img src="docs/images/menubar-tour.png" width="900" alt="The AgentSignal icon in the menu bar, showing two things waiting for you. Under it, the popover's three tabs side by side: Agents (sessions grouped as Needs you, Working and Finished), Projects (each project with its agents and status counts) and Usage (5-hour and weekly limits for Claude, Codex and Antigravity accounts)">
</p>

> All screenshots use made-up demo data, not a real account.

## Everything from the menu bar

The icon itself tells you what's waiting: a warning triangle with the number of alerts and
sessions that need you, and a blue dot (like unread mail) when a session changed since you last
looked. Click it for three views:

<table>
<tr>
<td width="50%"><img src="docs/images/popover-agents.png" alt="The Agents tab: an Attention item for a limit at 92%, a session waiting for permission with its Allow Bash prompt, three working sessions and finished ones"></td>
<td>

### Agents

Every session from every agent, grouped as **Needs you**, **Working**, **Finished** and
**Stopped**. Each card shows its name, your latest request, the machine and folder.

**Open** jumps to the exact terminal tab or app chat. A permission prompt can be answered right
here with **Allow** or **Deny** (optional). Not now? The **moon** snoozes an alert or a waiting
session, and it leaves the menu bar count until then.

</td>
</tr>
<tr>
<td>

### Projects

Your work by project instead of by agent. Each project shows which agents and accounts are on it
and how many sessions are waiting, working, finished or stopped. Click one to see its sessions.

Drag projects into your own order, and rename or hide them from **⋯**. A new folder an agent
works in becomes a project by itself.

</td>
<td width="50%"><img src="docs/images/popover-projects.png" alt="The Projects tab: checkout-api, docs-site, mobile-app, tokenizer-research and web-dashboard, each with its agents' icons, machine, folder and status counts"></td>
</tr>
<tr>
<td width="50%"><img src="docs/images/popover-usage.png" alt="The Usage tab: Claude Personal at 34% of 5-hour, 61% weekly and 92% Weekly Fable; Codex Business, Codex Personal and Antigravity with their bars and reset times"></td>
<td>

### Usage

Every account's **5-hour and weekly limits**, side by side for personal and work accounts, with
reset times. The tick on each bar is where you'd be at a steady pace, and **"out in 8h 31m"**
warns you when you're on track to run out before the reset.

A limit at 85% or more turns orange, shows up under Attention and sends a pop-up.

Numbers stuck because a login ran out? A [hard refresh](#hard-refresh) gets them going again.

</td>
</tr>
</table>

### Hard refresh

Claude Code's and Codex's logins need renewing now and then, and only those programs can do it. Until they
next run, live limits and cloud sessions wait.

**Hold or right-click ↻ and pick Hard refresh.** AgentSignal runs Claude Code or Codex once in the background, so
the program renews its own login, and then checks everything again. It sends no message to a model
and uses none of your limits. If the sign-in itself has ended, the card tells you which command to run.

<p align="center">
  <img src="docs/images/hard-refresh.png" width="640" alt="The Usage tab with the menu of the Claude card's refresh button open: Hard refresh. Runs Claude Code once in the background so it renews its login, then checks again. Sends no message and uses none of your limits. The card says limits and cloud sessions update again the next time Claude Code runs, with a Hard refresh button">
</p>

| | ↻ | Hard refresh |
| --- | --- | --- |
| **Claude** | Asks Anthropic for your limits | Runs `claude auth status` first, which renews the login |
| **Codex** | Asks Codex's own program for your limits | Has that program renew the login first |
| **Antigravity** | Runs agy itself (`agy -p /usage`) | Same as ↻ |

It only runs when you click it, at most once a minute. [More in the guide](docs/guide.md#hard-refresh).

### The main window

When you want the full picture: every session in one table grouped by project, filters by status,
machine and account in the sidebar, and the usage cards underneath.

<p align="center">
  <img src="docs/images/main-window.png" width="900" alt="The main window: sidebar with projects, sessions, machines and accounts; a session table grouped by project; usage cards for each account">
</p>

### See it in action

<p align="center">
  <img src="docs/images/hero.gif" width="720" alt="A screen recording of the whole desktop: clicking the AgentSignal menu bar icon (a warning triangle with 2) opens the Agents tab; the limit alert is snoozed for an hour and the menu bar count drops to 1; clicking a working session shows its details beside the popover; the Projects tab lists each project, and clicking checkout-api shows its four sessions; the Usage tab shows each account's 5-hour and weekly limits">
</p>

## What it does

- **Status of every session:** Working, Needs you, Finished or Stopped, with a pop-up when one
  needs you or finishes.
- **What each one is about:** its name, and your latest request or where it stands.
- **Open** jumps to the exact terminal tab or app chat. **Allow** and **Deny** answer a permission
  prompt from the menu bar (optional).
- **Limits:** every account's 5-hour and weekly windows with reset times, a pace mark on each
  bar, and "out in 1h 20m" when you're on track to run out early.
- **Hard refresh:** one click has Claude Code and Codex renew a login that ran out.
- **Personal and work accounts** side by side.

No sign-up, no AgentSignal server, no analytics. Your data stays in one file on your Mac.

## Works with

| Agent | Status | Limits | Open goes to |
| --- | --- | --- | --- |
| **Claude Code** in Terminal, iTerm2, Ghostty or the Claude app's Code tab | ✓ | ✓ | The exact terminal tab, or the Claude app |
| **Codex** CLI and app | ✓ | ✓ | The exact tab or chat |
| **opencode** CLI and app | ✓ | (no plan limits) | The app or its web page |
| **Antigravity** app and agy CLI | ✓ | Gemini models, when you click ↻ | The app |
| Claude Code and Codex **cloud sessions** | ✓ (checked every 2 min; for Codex, turn it on in Settings) | | The session's web page, or the Codex app |

**Not covered:** chats in claude.ai or the Claude app (only its Code tab), Cursor's and VS Code's
own agents, agents on other computers over SSH (you can [track those by hand](docs/guide.md#starting-and-tracking-sessions)),
API-key spending, and token counts. AgentSignal is a Mac app only.

## Using more than one Mac

Each Mac's AgentSignal shows what that Mac can see. Nothing is synced between Macs.

| | Shows on |
| --- | --- |
| Sessions running on a Mac (terminal, Claude app Code tab, Codex, opencode, Antigravity) | That Mac only |
| Claude Code on the web and Codex cloud sessions | Every Mac signed in to the account |
| Claude Code with **Remote Control** on, running on another computer | Every Mac signed in to the account, as "Another computer" |
| **claude.ai project threads** | Only a Mac where the thread was given a folder. Anthropic's session list leaves project threads out, so AgentSignal only finds the ones the Claude app noted on that Mac |
| A claude.ai project's own chat | Nowhere |
| Usage limits | Every Mac signed in to the account |

So on a new Mac, a project's threads appear only once one of them works in a folder there.

## What it reads, writes and sends

| | |
| --- | --- |
| **Reads** | Events from the agents' own hooks, and the session records the agents keep on your Mac (titles, folders, status). For the live Claude checks, your Claude Code login from the keychain, at the moment of each request. |
| **Writes** | Only when you click **Install**: AgentSignal's entries in each agent's hooks file, after backing it up. **Remove** takes them out again. Its own data goes in `~/Library/Application Support/AgentSignal`. |
| **Sends** | Read-only checks: Claude limits and cloud sessions to Anthropic, Codex limits through Codex's own program, and GitHub for a newer AgentSignal. They're **on by default**, and each has a switch in Settings. Codex cloud sessions, which need your Codex login sent to OpenAI, are **off** until you turn them on. A [hard refresh](#hard-refresh) has Claude Code and Codex renew their own logins, only when you click it. Nothing goes anywhere else. |

Details, including the account risk of the live Claude checks: [Privacy and safety](docs/privacy.md).

## Install

**⬇ [Download AgentSignal](https://github.com/trojanuary/agent-signal/releases/latest/download/AgentSignal.dmg)**
for an Apple silicon Mac (M1 or later) with **macOS 14 (Sonoma) or newer**. No GitHub account is needed.

1. Open the downloaded **AgentSignal.dmg** and drag **AgentSignal** onto **Applications**.
2. Open AgentSignal from Applications. It's signed with an Apple Developer ID and notarized by
   Apple, so it opens like any other app.

**Updating:** when a new version is out, an **Update available** badge appears next to AgentSignal's name.
Click it and the new version installs and reopens by itself. Version 0.2.0 and older don't have the
badge, so download the new version once by hand.

**Coming from Agent Deck?** AgentSignal is its new name. Quit Agent Deck, install AgentSignal and
open it: it moves your data and settings over and points your agents' hooks at itself. Codex asks
you to trust the changed hooks once. Then drag the old AgentDeck app to the Bin.

<details>
<summary>Check the download, or build it yourself instead</summary>

Each release lists the DMG's SHA-256 checksum. To check yours:

```bash
shasum -a 256 ~/Downloads/AgentSignal.dmg
```

To build it yourself (on Intel Macs too) you need Xcode or the Command Line Tools
(`xcode-select --install`). A copy built on your Mac runs without signing or an Apple account.

```bash
git clone https://github.com/trojanuary/agent-signal.git
cd agentsignal
./scripts/build-app.sh --install
```
</details>

An icon (a small traffic light) appears in the menu bar, and the first time, a **setup window**
opens. It lists the agents it found on your Mac with a **Connect** button each, walks you through
signing in to agy (Antigravity's CLI), and asks which agents may be checked for usage, with the
account risk of each spelled out. Click **Start** when you're done. You can open it again from
**Settings → Data → Show setup again**, and everything in it is also in Settings.

<p align="center"><img src="docs/images/setup-window.png" width="600" alt="The setup window: Welcome to AgentSignal, 1 agent ready. Claude is ready; Codex and Antigravity are found with a Connect button each, and a How to sign in to Antigravity's CLI link; opencode is not on this Mac. Below, usage switches for Claude, Codex and Antigravity, each with what it asks and its account risk"></p>

## Set it up (5 minutes)

The setup window does all of this. To do it by hand, open **Settings** (the gear in the popover).

<p align="center"><img src="docs/images/settings.png" width="420" alt="Settings: an Install button for each agent"></p>

1. **Click Install next to each agent you use.** Claude Code, Codex and Antigravity have a
   setting called *hooks*: commands they run when something happens, such as "a turn finished".
   Install adds a hook that tells AgentSignal about it. It doesn't change anything else, backs up
   the file first, and **Remove** undoes it. [Exactly which files change](docs/privacy.md#what-it-changes-on-your-mac).
2. **Codex only: trust the hooks.** Codex won't run a new hook until you say so. Click
   **Trust hooks** in AgentSignal: it asks Codex's own app server to trust AgentSignal's hooks, and
   only those. You can also do it in Codex: **Settings → Hooks** (**Trust all** approves every hook
   in the list), or `/hooks` in the CLI. On a new Mac, Codex's Hooks page stays empty until a
   project is open in Codex, so the button is the easy way there. Then start a new Codex chat.
   Codex asks again for each login folder and after each reinstall; until then AgentSignal shows
   "not approved yet".
3. **Optional: Claude usage from the status line.** Click **Install** on "Claude usage from
   Claude Code's status line". If you have your own status line, it keeps working.

Sessions show up when you send your next prompt. Sessions that were already open show up after
their next prompt.

You can also connect from the command line: `/Applications/AgentSignal.app/Contents/MacOS/AgentSignal install claude codex opencode agy statusline`

## Learn more

- **[Guide](docs/guide.md):** a tour of the popover, notifications, usage, the main window, and
  what each word in the app means.
- **[How it works](docs/how-it-works.md):** hooks, the files it keeps, sessions it finds without
  hooks, and what it can't track.
- **[Privacy and safety](docs/privacy.md):** every online check, what it reads and changes, and
  Antigravity safety.
- **[Troubleshooting and uninstall](docs/troubleshooting.md)**

## For developers

AgentSignal is a native Swift and SwiftUI app with **no third-party dependencies**. One binary is
the menu bar app, the hook helper the agents call, and a small command-line tool.

```bash
swift build                        # build
./scripts/test.sh                  # run the tests (no network or accounts needed)
./scripts/build-app.sh --install   # build AgentSignal.app and copy it to /Applications
```

Read [ARCHITECTURE.md](ARCHITECTURE.md) for how it works inside, [CONTRIBUTING.md](CONTRIBUTING.md)
for building, testing and releases, and [TESTS.md](TESTS.md) for what each test checks. To report
a security problem, see [SECURITY.md](SECURITY.md).

## License

[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE).

In plain words: you can use AgentSignal for free, for anything, including at work, and you can read
and change the code. If you give a changed copy to others, or run a changed copy as a service
others use, you must share your changes under the same license. Just using it asks nothing of you.
