# How AgentSignal works

[← README](../README.md) · [Guide](guide.md) · [How it works](how-it-works.md) · [Privacy and safety](privacy.md) · [Troubleshooting](troubleshooting.md)

```
 ┌──────────────┐   each agent's official   ┌──────────────────────┐
 │ Claude Code  │   hooks or plugin run:    │                      │
 │ Codex        │ ────────────────────────▶ │  events.jsonl        │
 │ opencode     │   AgentSignal hook <agent>  │  (one line per event)│
 │ Antigravity  │                           └──────────┬───────────┘
 └──────────────┘                                      │ read every second
                                                       ▼
                    ┌───────────────────────────────────────────────┐
  Claude app        │ AgentSignal app                                │
  records, ───────▶ │ works out each session's status, project and  │
  opencode list,    │ account; checks that processes are still alive│
  online checks     └──────────┬──────────────────────┬─────────────┘
                               ▼                      ▼
                        data.json (saved)      menu bar · window · notifications
```

1. Each agent has an official way to run a command when something happens: **hooks** for Claude,
   Codex and Antigravity, and a **plugin** for opencode. AgentSignal adds itself there.
2. When something happens, the agent runs `AgentSignal hook <agent>`. That's the same app in a tiny
   mode that takes a few milliseconds. It notes where the agent runs (its process, terminal tab and
   app), adds one line to `events.jsonl`, and exits. If you enable menu bar approvals, permission hooks wait for an answer or time out.
3. The app reads new lines every second, updates the sessions and saves them to `data.json`.
4. Every few seconds it checks that each running agent's process still exists. If it's gone, the
   session becomes **Stopped**.

### The files

Session files are in `~/Library/Application Support/AgentSignal/`:

| File | What it is |
| --- | --- |
| `data.json` | Your projects, sessions (with the start of your latest request to each), accounts and latest usage. Plain, readable JSON. |
| `events.jsonl` | Pending events, including request previews and permission summaries. May accumulate while the app is closed. |
| `decisions/` | Allow/Deny answers from the popover, picked up by a waiting hook. |
| `answer-permissions` | Exists only if "Answer permission prompts from the menu bar" is on. |
| `statusline-passthrough` | Your own Claude status line command, if you had one. |
| `agy-statusline-passthrough` | Your previous agy status line command, if any. |
| `data-unreadable-<time>.json` | Only if `data.json` ever failed to load: the old file, kept instead of being overwritten. |

## Sessions AgentSignal finds without hooks

Besides hooks, AgentSignal reads a few things on your Mac so it can show sessions that hooks
can't reach. It only **reads** these; it never changes them.

- **Claude app sessions:** the app keeps a small record for each Code tab and SSH session (and
  Cowork sessions before November 2026).
  AgentSignal reads the title, folder, times, SSH host and "waiting for you" flags, and nothing
  else (not your name or email). SSH sessions show the SSH host as their machine.
- **Claude app projects:** projects you start in the Claude app run in the cloud, and the app
  only keeps their name on your Mac. Each new one shows up as a gray Claude session in an
  **Untracked** group at the bottom of the Agents tab, and as a project in the Projects tab.
  Sessions it starts on your Mac (in a folder with the same name) are grouped under it. The first
  time, only your five newest are added.
- **Claude project threads:** each thread a Claude project runs on your Mac gets its own card.
  It is named after, in this order: the name the thread gave itself when it renamed, the Claude app's title,
  the thread's title in its project (looked up while **Cloud sessions** is on), the heading of its first
  task list, your first message in it, the task it was started with. Except for the looked-up title, these come from that
  session's transcript in `~/.claude/projects`; only those lines are read. Threads are separate pieces of work, so unlike
  Remote Control reconnects, older ones in the same folder aren't hidden. The project's own
  coordinator runs in the cloud: it is the gray **Untracked** card named after the project.
- **Cloud sessions working in a folder on your Mac:** the Claude app notes each command such a
  session runs here in its own log (`~/Library/Logs/Claude/main.log`), without the command itself.
  AgentSignal reads the time and session id of those lines, from the end of the log, so the gray
  card can say when its cloud sessions were last active here.
- **opencode:** its local session list, as a fallback when the plugin isn't installed.
- **Cloud sessions:** your Claude Code cloud sessions and, if you turn it on, your Codex ones. These are online
  checks; see the next sections.

A few things that may surprise you:

- **Each conversation is a new session.** Starting Claude Code three times in the same folder
  gives three cards. Clear the stopped ones when you're done. Each card takes the name Claude Code
  gives that conversation (kept in its transcript in `~/.claude/projects`; a name you typed with
  `/rename` comes first), or your first request until it has one. Only those lines are read.
- **Remote Control** starts a new Claude Code session each time it connects. AgentSignal shows only
  the newest one per folder and hides the rest, unless an older one is still running. Threads of a
  Claude project are not hidden this way: each is its own work.
- **Stopping a turn with Esc**, also on a permission prompt, sends no hook. AgentSignal reads Claude Code's own session file in
  `~/.claude/sessions` instead, so the card goes to Finished within a few seconds. The same file
  gives the session's name, and tells it when a session was sent to the background, so the
  original card doesn't stay Working.
- **A session you opened and closed without asking anything** goes straight to Hidden, for every
  agent. It comes back by itself if you start using it.
- **Each card's small second line says where the session stands.** For a Claude app session that
  is the app's own one-line note after its latest turn. Otherwise it is your latest request to
  that agent (without pasted output). Claude and Codex hand it to
  AgentSignal with each request; Antigravity's is shown if its event carries one. Only the first
  200 characters are kept, in `data.json` on your Mac.
- **Stopped sessions are never hidden for you.** Once some have been stopped for two days, the
  Attention list and one pop-up tell you, each with two buttons. **Show** outlines those sessions
  in the list with a bold border and hides nothing. **Hide** hides just those.

  <p align="center"><img src="images/stopped-reminder.png" width="285" alt="Attention: 2 sessions stopped for 2+ days, with Show and Hide buttons"></p>
- **Projects are matched by their GitHub repo, not only by name.** Cloud sessions of a repo and
  sessions in its folder or a worktree share one project, also after you rename it. Two repos with
  the same name but another owner stay apart. For this the hook helper reads `.git/config` in the
  session's folder or the nearest folder above it, up to your home folder; it runs no git command and keeps only the repo's `owner/name`.
- **Rename any card** with the pencil that appears next to its name when you point at the card. Your name stays, whatever the agent calls
  the session later.
- **What you hide or remove stays away.** A session you hid comes back when you send it a new
  request or when it needs you. One you removed comes back only when you send it a new request.
  The rest of the turn it was in, closing it, and Claude's "still idle" reminder don't count.
  An account you removed stays away until you add it again with **Add Account**, or **Add an account** in Settings.
- **Remote Control on a session running on this Mac** doesn't add a second card. Claude Code notes
  which cloud copy belongs to it (in `~/.claude/sessions`), and AgentSignal shows only the local card.

## What it can't track

AgentSignal only knows what the agents tell it or leave on your Mac. Here is where that runs out:

| What | What you see | Why |
| --- | --- | --- |
| **Claude project threads that run in the cloud** (and other cloud sessions given a folder on your Mac) | With **Cloud sessions** on, each one gets its own card with its real title and status, under its project (see [Going online](privacy.md#going-online-exactly-what-it-does)). If it can't be looked up, one gray **Untracked** card per folder says how many cloud sessions it stands for and when one last ran a command on your Mac. A thread that was never given a folder on this Mac is found through the list of your projects, and shows once it was busy in the last day and isn't resolved. The project's own chat never shows | Anthropic's session list leaves them out. The Mac keeps the ids of those with a folder, so each is asked for by id; the others come from their project's list of threads. |
| **Claude chats and newer Cowork sessions** in the Claude app | Nothing | Chats live only on claude.ai (see [Ideas for later](#ideas-for-later)). Since November 2026, Cowork runs inside the Claude app's own virtual machine and no longer leaves a record on your Mac. Code tab sessions are still tracked. |
| **Antigravity agents running remotely** | Nothing | Reaching them would mean using Antigravity's login or its local server, which AgentSignal never does (see [Antigravity safety](privacy.md#antigravity-safety)). |
| **Agents on another computer** (SSH, Parsec), except Claude app SSH sessions | Nothing, unless you add it by hand. Claude Code there with **Remote Control** on does show up, as "Another computer" (Anthropic's list doesn't say which one), in its repo's project | Hooks only run on the machine the agent runs on. Use **+ New → Track a session by hand**. |
| **Sessions started before you clicked Install**, or with hooks removed | Nothing until the next event | Status comes from each agent's hooks. |
| **Claude and Codex cloud sessions** | Status up to 2 minutes late; only the last 24 hours | They're checked every 2 minutes, and only while **Cloud sessions** is on (for Codex, also **Codex cloud sessions**). If Claude Code's login token runs out while one is going, AgentSignal has Claude Code [renew it](guide.md#hard-refresh). Until that works, Claude cards turn gray: "Working 12h ago". |
| **An agent that ends without saying so** (crash, closed window, killed process) | May stay **Working** | AgentSignal never changes a status just because time passed. Terminal sessions are marked Stopped when their process is gone (or its number now belongs to a newer program); otherwise click the card and use **Mark as…**. |
| **Antigravity usage** | Gemini models only, updated when you click ↻ | AgentSignal never asks Google itself; it reads what agy reports. |
| **Cursor's and VS Code's own agents** | Nothing | AgentSignal has no hooks for them. Claude Code or Codex running in their terminals does show up. |
| **API-key spending** | Nothing | AgentSignal shows subscription limits only. |
| **Claude limits on free plans**, and token counts per session | Nothing | Free plans have no limits to show (Team and Enterprise seats haven't been tested); per-session token counts aren't built yet. |

## Using more than one Mac

Each Mac's AgentSignal shows what that Mac can see. Nothing is synced between Macs.

| | Shows on |
| --- | --- |
| Sessions running on a Mac (terminal, Claude app Code tab, Codex, opencode, Antigravity) | That Mac only |
| Claude Code on the web and Codex cloud sessions | Every Mac signed in to the account |
| Claude Code with **Remote Control** on, running on another computer | Every Mac signed in to the account, as "Another computer" |
| **claude.ai project threads** | Every Mac signed in to the account. On a Mac where the thread was given a folder, it can be under that folder's project |
| A claude.ai project's own chat | Nowhere |
| Usage limits | Every Mac signed in to the account |

## Ideas for later

- **Plain claude.ai chats.** Tested 2026-12-10: claude.ai's chat list
  (`claude.ai/api/organizations/<org>/chat_conversations`) can't be reached with Claude Code's
  login. Cloudflare's bot check answers 403 before the login is even looked at. The only route left
  is the claude.ai cookie from the Claude app's cookie store, which needs a one-time macOS prompt for
  the "Claude Safe Storage" key, may still be blocked by the bot check, and would show only a chat's
  last-active time (chats have no working or waiting status).
