# Architecture

This document explains how AgentSignal is built and why it is built that way. For what the app
does and how to use it, see the [README](README.md). For how to build, test and send changes,
see [CONTRIBUTING.md](CONTRIBUTING.md).

## At a glance

| | |
| --- | --- |
| **Language** | Swift 5.9+ |
| **UI** | SwiftUI (`MenuBarExtra`, windows, settings), with a little AppKit for window and app control |
| **Platform** | macOS 14 Sonoma or later, Apple Silicon releases |
| **Build** | Swift Package Manager, one executable target and one test target |
| **Dependencies** | None. Only Apple frameworks plus the system SQLite3 library |
| **Storage** | One JSON file (`data.json`) and one append-only event log (`events.jsonl`) |
| **Network** | Seven optional, read-only checks, all in one file (`Online.swift`) |
| **Tests** | XCTest, run with `swift test`, no network or real accounts needed |
| **CI/CD** | GitHub Actions on a macOS runner; tagged versions publish a DMG |

## The big idea

Every AI coding agent AgentSignal supports already has an official way to run a command when
something happens: **hooks** for Claude Code, Codex and Antigravity, and a **plugin** for
opencode. AgentSignal registers itself there. It never scrapes terminals, watches screens or
patches the agents.

```
 ┌──────────────┐   official hooks/plugin   ┌──────────────────────┐
 │ Claude Code  │   run:                    │                      │
 │ Codex        │ ────────────────────────▶ │  events.jsonl        │
 │ opencode     │   AgentSignal hook <agent>  │  (one line per event)│
 │ Antigravity  │                           └──────────┬───────────┘
 └──────────────┘                                      │ read every second
                                                       ▼
                    ┌───────────────────────────────────────────────┐
  Claude app        │ AgentSignal app (Store)                        │
  records, ───────▶ │ works out each session's status, project and  │
  opencode DB,      │ account; checks that processes are still alive│
  online checks     └──────────┬──────────────────────┬─────────────┘
                               ▼                      ▼
                        data.json (saved)      menu bar · window · notifications
```

1. An agent fires a hook, which runs `AgentSignal hook <agent>`. This is the same binary as the app,
   started in a tiny mode (`HookCLI.swift`).
2. The helper reads the hook's JSON from stdin, adds where the agent runs (process id, terminal
   tab, host app), appends one line to `events.jsonl` and exits with status 0. It never goes
   online. Permission hooks can wait for a bounded time when menu bar approval is enabled.
3. The running app (`Store.swift`) reads new lines once a second, turns them into session
   updates, and saves the result to `data.json`.
4. On the same timer it checks that each running agent's process still exists, pulls in sessions
   that other apps record on disk (Claude app, Codex app, opencode), and runs the optional online
   checks on their own slower schedules.
5. SwiftUI views observe the `Store` and redraw. Status changes can raise a macOS notification.

## Why it is built this way

**Hooks instead of polling or screen reading.** Hooks are documented by each agent's vendor, fire
at exactly the moment a status changes (prompt sent, permission needed, turn finished), and carry
the session id, folder and message. Polling process lists or terminal output would be slower,
fragile and much more invasive.

**One binary, several modes.** The app, the hook helper, the status line helper, the installer
and the developer tools are all the same executable, picked by the first command-line word
(`main.swift`). Hooks point at the installed app's path, so there is nothing extra to install,
update or keep in sync.

**A file as the queue.** The helper appends to a file and the app reads it. There is no socket,
daemon or XPC service to set up, and if the app isn't running, events simply wait. To read, the app
first moves the file aside, so hooks that fire meanwhile start a fresh one, and a line it can't
parse is skipped rather than stopping the rest.

**Plain JSON for storage.** Everything the app knows fits in a few `Codable` types
(`Models.swift`) saved as one readable file. It is easy to inspect, back up or delete. New fields
are always `Optional` so older files keep loading.

**No dependencies.** SwiftUI and Foundation cover everything the app needs, and SQLite3 ships with
macOS for reading Codex's and opencode's databases. No third-party code means nothing to audit
for a tool that sits next to your logins, and nothing to break on a macOS update.

**Network kept in one place.** All network access lives in `Online.swift`, every request
only reads (some go through Codex's own CLI), and each one has an off switch in Settings.
`SafetyTests` fails the build if networking code shows up in any other file, or if a request
other than the known ones appears.

**Never touch what isn't ours.** Logins are read only at the moment of a request, never stored,
refreshed or logged. A hard refresh has Claude Code or Codex renew its own: on a click, or for Claude when its token runs out while a cloud session is going. Antigravity's login and local server are never touched at all
(see [Antigravity safety](docs/privacy.md#antigravity-safety)). Installing hooks backs up each settings
file first and only adds entries tagged `AgentSignal`, so the user's own hooks are left alone.

**Time alone never changes a status.** A session only moves to a new status because an event,
a process check or the user said so. This keeps the app honest: a "Working" card means the agent
said it was working.

## Source layout

Everything lives in `Sources/AgentSignal/`. Files are organized by job, not by layer, so a change
to one agent or one feature usually touches one or two files.

| File | Job |
| --- | --- |
| `main.swift` | Entry point. Picks the mode from the command line, then starts the SwiftUI app and menu bar label |
| `Models.swift` | The data model: `AgentKind`, `SessionStatus`, `Session`, `Project`, `Account`, `HookEvent`, `AppData` |
| `Store.swift` | The heart of the app. Reads events, applies status rules, groups sessions into projects, discovers accounts, tracks usage, builds the Attention list, sends notifications and saves |
| `HookCLI.swift` | The hook and status line helper, plus `Paths` (where every file lives) |
| `Logins.swift` | Finds each Claude and Codex login folder, and which account it is signed in to |
| `HookInstaller.swift` | Adds and removes AgentSignal's hooks, the opencode plugin and the status lines, with backups |
| `Actions.swift` | Open, Stop, Resume and New session: brings the right terminal tab or app to the front |
| `Online.swift` | **Every network request** the app makes |
| `Updater.swift` | The "Update available" badge, and swapping the app for the new release when it's clicked |
| `ClaudeApp.swift` | Reads the Claude desktop app's local session records and project list (read-only) |
| `CodexThreads.swift` | Reads the Codex app's chat list from its SQLite database (read-only) |
| `OpenCode.swift` | Reads opencode's sessions from its SQLite database (read-only) |
| `Demo.swift` | Writes made-up data for screenshots |
| `LiveCheck.swift` | `AgentSignal check`: verifies the agents' file formats against your real files |
| `Snapshot.swift` | `AgentSignal snapshot`: renders a view to a PNG |
| `Views/` | SwiftUI views: popover, cards, session details, main window, Settings, icons, theme |

### The Store

`Store` is a single `@Observable` class that owns `AppData` and runs one 1-second timer. Each tick
it processes new events, checks processes, and, on their own intervals, syncs other sources and
runs online checks. Views read from it directly and call its methods for user actions. Keeping
this in one class makes the flow easy to follow: if a status is wrong, the answer is in
`Store.swift`.

Tests create a `Store(live: false)`, which loads and processes data but starts no timer, sends no
notifications and never goes online.

### Session status

A session is one of `starting`, `working`, `needsYou`, `finished`, `stopped`, or `untracked` (a
cloud session nothing reports on). `Store.status(for:)` maps each agent's event names to these.
For example, `UserPromptSubmit` and `PreToolUse` mean Working, `PermissionRequest` or a
permission-prompt `Notification` means Needs you, `Stop` means Finished and `SessionEnd` means
Stopped. An event it doesn't know leaves the status unchanged. A terminal session whose process has gone becomes Stopped.

### Sessions that don't come from hooks

Some sessions are found by reading what other apps keep on disk, or by asking online:

| Source | How |
| --- | --- |
| Claude desktop app (Code tab, SSH, older Cowork) | Its local session record files |
| Claude cloud sessions and project threads | `Online.swift`, optional |
| Codex app chats | Codex's `state_*.sqlite` |
| Codex cloud sessions | `Online.swift`, off by default: the list, then a 3-second listen to each running one, since the list doesn't say which wait for you. With a Codex older than 0.175 and the switch off, `codex cloud list --json` |
| opencode | opencode's SQLite database |

These formats are not promised to stay stable, which is why `scripts/test-live.sh` exists: it
reads your real files and fails, naming the field, when something AgentSignal relies on changes.

### Usage limits

Each account shows its 5-hour and weekly windows. Claude's come from the live usage check or, when
offline, from numbers Claude Code saves locally through the status line. Codex's come from its
app server or its logs. Antigravity's come through the agy CLI's own status line, so AgentSignal
never asks Google.

## Files on disk

All app data is in `~/Library/Application Support/AgentSignal/` (override with
`AGENTSIGNAL_SUPPORT`; tests and the demo also override the home folder with `AGENTSIGNAL_HOME`).

| File | What it is |
| --- | --- |
| `data.json` | Projects, sessions, accounts and latest usage |
| `events.jsonl` | Events waiting to be read. Usually empty |
| `decisions/` | Allow/Deny answers from the popover, picked up by a waiting permission hook |
| `answer-permissions` | Present only when answering permission prompts from the menu bar is on |
| `statusline-passthrough` | The user's own Claude status line command, which keeps running |

## Testing

There are two kinds of tests (details in [TESTS.md](TESTS.md)):

- **Automated tests** (`swift test` or `scripts/test.sh`) run against a fake home folder, fake
  logins, a fake Anthropic server and a fake `codex` program. They need no accounts or network and
  run in CI on every push. `SafetyTests` also enforce the project's rules: networking only in
  `Online.swift`, only the known read-only requests, Antigravity's login never touched, and tests
  never touching real folders.
- **Live checks** (`scripts/test-live.sh`) run only on a developer's Mac with real logins. They
  confirm the online checks still answer and the agents' file formats haven't changed. They print
  pass/fail counts only, never tokens or emails.

## Build and release

- `scripts/build-app.sh` builds a release binary and wraps it in `AgentSignal.app`. With
  `DEVELOPER_ID` set it signs with that Developer ID, the hardened runtime and a timestamp
  (entitlements in `Resources/AgentSignal.entitlements`); otherwise with a local certificate if one
  exists, else ad hoc. `--install` copies it to `/Applications`.
- `scripts/make-dmg.sh` packages the app as `build/AgentSignal.dmg` with `dmgbuild`: a window with
  an arrow to Applications (`scripts/dmg/`), signed too when `DEVELOPER_ID` is set.
  `scripts/notarize.sh` sends the app or DMG to Apple's notary service and staples the ticket.
  `scripts/check-dmg.sh` installs from the DMG and checks the signature, the stapled tickets and
  that Gatekeeper accepts it as notarized (`--unsigned`: that Gatekeeper blocks it). It refuses to
  run with Gatekeeper turned off, since then every app passes.
- **CI** (`.github/workflows/ci.yml`): leak check on Linux, then build, tests, test report and
  DMG on a [NoMac](https://nomac.app/ci) Mac, on every push to `main` and every pull request. Pull
  requests from forks use GitHub's own Macs. Changes that only touch docs skip the Mac.
- **Release** (`.github/workflows/release.yml`): pushing a `v*` tag builds, signs and notarizes
  the app and DMG and publishes the DMG on the Releases page. The version comes only from the
  tag. The certificate and notary key come from repository secrets, listed at the top of the file.
- **Updates** (`Updater.swift`): the app asks GitHub for the latest release, so publishing one is all
  it takes. A click on the badge downloads `AgentSignal.dmg` and checks the app inside against the
  running app's own designated requirement (bundle id plus Developer ID team), so a release signed
  by anyone else is refused. The two apps are swapped in one step (`renamex_np`), because the
  agents' hooks run that path at any moment. Pre-releases aren't offered.
- `scripts/check-leaks.sh` scans for secrets and personal data before every push and in CI.

## Extending it

**Adding an agent:** add a case to `AgentKind` in `Models.swift` and build. The compiler points at
every `switch` that needs the new case (its app, color, login folder, new-session command and so
on). Then add its install steps in `HookInstaller.swift`, map its event names in
`Store.status(for:)`, draw its icon in `Views/Icons.swift`, and add a row to `SettingsView.swift`.

**Adding an online check:** put it in `Online.swift`, give it a Settings switch and a sensible
interval, add it to the list `SafetyTests.test_X06` allows, and document it in the
"Going online" table in [docs/privacy.md](docs/privacy.md).
