<p align="center"><img src="Resources/AppIcon.png" width="84" alt="AgentSignal icon"></p>

<h1 align="center">AgentSignal</h1>

<p align="center"><b>Which of your coding agents is stuck waiting on you?</b><br>
AgentSignal tells you from the Mac menu bar, and takes you to the right terminal tab in one click.</p>

<p align="center"><a href="https://github.com/trojanuary/agent-signal/releases/latest/download/AgentSignal.dmg"><b>⬇ Download for Mac</b></a><br>
macOS 14 or later · Apple silicon · free and open source</p>

<p align="center">
  <img src="docs/images/hero.gif" width="900" alt="AgentSignal in use: the menu bar icon shows a warning triangle with a count, and the list of agents is open below it. Allow answers a permission request, Open jumps to the waiting terminal tab, the Usage tab shows each account's limits, and the full window shows every project and session at once">
</p>

You start Claude Code in one tab and Codex in another, then go do something else. Ten minutes later
you find out one of them stopped right away to ask if it could run `npm test`. AgentSignal puts a ⚠
in the menu bar when that happens.

The full window shows everything at once: your projects, every session, and what's left on each account.

<p align="center">
  <img src="docs/images/main-window.png" width="900" alt="The full window: projects, sessions, machines and accounts in the sidebar, every session in a table grouped by project, and 5-hour and weekly usage for each account at the bottom">
</p>

- **See who needs you.** Every session is listed as waiting, working, finished or stopped, and you
  get a notification when one needs you or finishes.
- **Get to it fast.** **Open** goes to the exact terminal tab or app. For Claude Code and Codex you
  can also answer permission prompts with **Allow** or **Deny** in the menu bar, once you turn that
  on in Settings.
- **Know what's left of your limits.** Your 5-hour and weekly limits for personal and work accounts
  are side by side, with a warning when you're going to run out before the reset.

<p align="center">
  <img src="docs/images/menubar-tour.png" width="900" alt="The three tabs under the menu bar icon: Agents (sessions grouped by status), Projects (each project with its agents) and Usage (5-hour and weekly limits for each account)">
</p>

<p align="center"><sub>Screenshots use made-up data.</sub></p>

## Works with

| | Status | Limits | Open goes to |
| --- | --- | --- | --- |
| **Claude Code** | ✓ | ✓ | The terminal tab, or the Claude app |
| **Codex** | ✓ | ✓ | The terminal tab, or the chat in the Codex app |
| **opencode** | ✓ | It has none | The app or its web page |
| **Antigravity** | ✓ | Gemini models | The app |

Terminal, iTerm2 and Ghostty all work. Claude Code cloud sessions show up too, and so do Codex ones once
you turn on **Settings → Codex cloud sessions**. That's off by default, because it
[sends your Codex login to OpenAI](docs/privacy.md#codex-cloud-sessions) in a way OpenAI doesn't document.
Cursor's and VS Code's own agents don't show up. Here is [the full list of what it can't see](docs/how-it-works.md#what-it-cant-track).

## Your data

There's no AgentSignal account, server or analytics: your sessions stay in a file on your Mac, and
the only things it contacts are your agents' own services and GitHub, for updates. You can switch
each of those checks off, and [Privacy and safety](docs/privacy.md) lists them all, including the
account risk of the live Claude checks and of Codex cloud sessions.

## Install

1. [Download AgentSignal.dmg](https://github.com/trojanuary/agent-signal/releases/latest/download/AgentSignal.dmg),
   open it and drag **AgentSignal** onto **Applications**.
2. Open it. The setup window finds the agents on your Mac; click **Connect** next to each one, then
   **Start**. For Codex, also click **Trust hooks**.
3. Send a prompt in any agent, and its session shows up in the menu bar.

The app is signed with an Apple Developer ID and notarized, so it opens like any other app. If you had Agent Deck, AgentSignal's old name, see
[how to move over](docs/troubleshooting.md#coming-from-agent-deck).

### Build from source

This also works on Intel Macs. You need Xcode or its Command Line Tools (`xcode-select --install`),
and there are no other dependencies.

```bash
git clone https://github.com/trojanuary/agent-signal.git
cd agent-signal
./scripts/build-app.sh --install
```

## More

- [Guide](docs/guide.md): everything in the app, including
  [several accounts](docs/guide.md#several-claude-or-codex-accounts) and
  [hard refresh](docs/guide.md#hard-refresh)
- [How it works](docs/how-it-works.md), also [on more than one Mac](docs/how-it-works.md#using-more-than-one-mac)
- [Troubleshooting and uninstall](docs/troubleshooting.md)
- [Contributing](CONTRIBUTING.md), [architecture](ARCHITECTURE.md) and [reporting a security problem](SECURITY.md)

Found a bug or missing something? [Open an issue](https://github.com/trojanuary/agent-signal/issues).

AgentSignal is licensed under the [AGPL-3.0](LICENSE). You can use it for free, also at work. If you
share a changed version, or run one as a service for others, share its code under the same license.
