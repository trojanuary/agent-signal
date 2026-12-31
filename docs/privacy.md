# Privacy and safety

[← README](../README.md) · [Guide](guide.md) · [How it works](how-it-works.md) · [Privacy and safety](privacy.md) · [Troubleshooting](troubleshooting.md)

## Going online: exactly what it does

AgentSignal works from files on your Mac. These eight checks are the **only** ones that reach a server. All
but **Codex cloud sessions** are on by default, and each one has a switch in **Settings**. None of them runs, and no
login is read, until you click **Start** in the setup window, so the choices you make there count
from the first request:

| Check | Setting | How often | What it does |
| --- | --- | --- | --- |
| Claude limits | **Live Claude usage** | every 10 min | `GET https://api.anthropic.com/api/oauth/usage`, the request Claude Code's own `/usage` makes |
| Claude cloud sessions | **Cloud sessions** | every 2 min | `GET https://api.anthropic.com/v1/code/sessions`, the list the Claude app's Code tab shows |
| Claude project threads | **Cloud sessions** | every 2 min | `GET https://api.anthropic.com/v1/code/sessions/<id>` for each of your 30 newest project threads that is still going (the list above leaves them out). The ids come from the Claude app's own file on your Mac |
| Claude projects | **Cloud sessions** | every 2 min | `GET https://api.anthropic.com/v1/code/channels`, the list of your projects, then `…/channels/<id>/timeline` for each one that was busy in the last day or still has a card going, to find threads that never got a folder on your Mac and the titles of those that run on it. The second answer also contains the threads' messages: AgentSignal only takes ids, titles, statuses, times and the one-line note on where a thread stands, and drops the rest |
| Codex limits | **Live Codex usage** | every 10 min | Starts Codex's own `codex app-server` and asks for the rate limits, the way the Codex app does |
| Codex cloud tasks | **Cloud sessions** | every 2 min | Runs Codex's own `codex cloud list --json` for each Codex login folder. Codex 0.175 removed that command, so with a current Codex this finds nothing |
| Codex cloud sessions | **Codex cloud sessions**, off by default | every 2 min | `GET https://codex-cloud-backend.chatgpt.com/v1/threads`, then for each running session a connection of up to 3 seconds to `…/ThreadService/Attach` on the same server, to hear whether it's waiting for you. See [below](#codex-cloud-sessions) |
| Updates | **Check for updates** | every hour | `GET https://api.github.com/repos/trojanuary/agent-signal/releases/latest`, with no login and nothing about you. Clicking **Update available** then downloads that release's DMG from GitHub |

- **Read-only.** Only reads. Nothing is ever created, changed or deleted.
- **Gentle.** ↻ can ask sooner, but never more than once every 30 seconds. After a "too many
  requests" answer, that check waits an hour.
- **Your Claude login** is read for each request from the macOS keychain item
  "Claude Code-credentials" (or `~/.claude/.credentials.json` if Claude Code keeps it there).
  macOS may ask once whether `security` may use it; click **Always Allow**. It's never saved,
  logged, refreshed or sent anywhere else. Every other Claude login has an item of its own,
  "Claude Code-credentials-" and eight characters (or `.credentials.json` in its folder), so macOS may ask once for each.
- **With several accounts**, the Claude and Codex checks above run once for each login, each with that login only.
  A second login whose account you removed in AgentSignal isn't read for them anymore.
- **Adding an account** runs `claude auth login` or `codex login` in Terminal. You sign in there and in your browser;
  AgentSignal doesn't see your password or the code. It only notices that the folder is signed in.
- **A hard refresh has the agent renew its own login.** When you pick
  [Hard refresh](guide.md#hard-refresh), at most once a minute, AgentSignal runs `claude -p /usage`, or asks
  Codex's own `codex app-server` to renew its login. Those programs go online themselves and save the new login
  where they always do. AgentSignal never handles the part of the login that renews it, and no message is sent to a model.
  This also happens without a click, at most every 2 hours for each login, when it ran out while one of its cloud sessions
  was working or waiting for you. Turning off **Cloud sessions** stops that.
- **Your Codex login is only sent if you turn on Codex cloud sessions**, and only to OpenAI. The other
  Codex checks go through Codex's own program, just as if you ran it yourself.
- **All in one file.** Every network request AgentSignal makes itself is in
  `Sources/AgentSignal/Online.swift`, and a test fails if networking appears anywhere else. The two
  Codex checks are different: that file starts Codex's own `codex app-server` and `codex cloud
  list`, and those programs go online with Codex's login. AgentSignal can't see what they send,
  just as it can't when you run them yourself. The same goes for the programs a hard refresh runs.
- **Links you click** (Open on a cloud session, for example) open claude.ai or chatgpt.com in your
  browser. AgentSignal itself sends nothing there.
- These aren't official, documented APIs, so they could change. If one stops answering, AgentSignal
  keeps the last numbers and shows when they're from.

> ⚠️ **Account risk.** Since February 2026, Anthropic's terms say a Claude Free, Pro or Max login
> shouldn't be used "in any other product, tool, or service". Enforcement so far has targeted
> tools that *run the model* on a subscription, not read-only checks like these. Still, some
> accounts were banned by mistake in January 2026 and later restored. CodexBar, a popular menu bar
> app, makes the same usage request every 5 minutes by default; its maintainer has had one
> suspension report and judged it unrelated. **If you'd rather not take any risk, turn off
> "Live Claude usage" and "Cloud sessions" in Settings.** AgentSignal then never uses your Claude
> login, and shows the numbers Claude Code saves locally.

### Codex cloud sessions

Codex has no command that lists cloud sessions any more, and OpenAI has no documented way to do it.
If you turn on **Codex cloud sessions**, AgentSignal asks the server that the Codex app itself uses:

- It reads the access token from each Codex login folder's `auth.json` at the moment of a request and
  sends it only to `codex-cloud-backend.chatgpt.com`. It's never saved, logged or refreshed by AgentSignal.
- It only listens. It can't answer an approval, and hanging up doesn't interrupt the session. The
  question itself passes through AgentSignal, which looks at its kind and drops it.
- It can stop working with any change OpenAI makes. OpenAI's terms don't mention this use, so there may
  be some account risk. That's why it's off by default.

## Privacy and permissions

- **No AgentSignal server, no account, no analytics.** Nothing about you is sent anywhere except
  the checks above, which go only to Anthropic, to OpenAI (Codex) and to GitHub.
- **Logins:**
  - **Claude:** the login token is read only by `Online.swift`, only to make the checks above.
  - **Codex:** AgentSignal reads the email and plan name from each Codex login folder's
    `auth.json` on your Mac, to label the account. It uses the token in it only if you turn on
    **Codex cloud sessions**.
  - **Antigravity:** its login is never read. AgentSignal only receives the quota and plan name
    that the agy CLI passes to its own status line, and drops the rest (including your email).

**What's stored on your Mac.** Everything AgentSignal keeps is in
`~/Library/Application Support/AgentSignal/` (see [the files](how-it-works.md#the-files)). `data.json`
is plain, unencrypted JSON, readable by your user account like the agents' own transcripts. It
holds session titles, folders, the first 200 characters of your latest request to each session,
account emails and plan names, and the latest usage numbers. It never holds a login token.

macOS may ask for these permissions:

| Permission | When | Why |
| --- | --- | --- |
| **Keychain** ("security wants to use … Claude Code-credentials") | First live Claude check, once for each Claude login | To read your Claude login for the usage and cloud-session checks |
| **Automation → Terminal / iTerm2 / Ghostty** | First time you click Open on a terminal session | To bring that exact tab to the front |
| **Notifications** | First launch | To tell you when an agent needs you, finishes or stops |

## What it changes on your Mac

Only when you click **Install** or **Connect** (or run `AgentSignal install ...`), or add an account for an agent you already connected. Before the first change, each
file is backed up once as `<file>.agentsignal-backup`.

| Agent | File | Change |
| --- | --- | --- |
| Claude | `~/.claude/settings.json` (and each `~/.claude-*` folder you've signed in to) | Adds AgentSignal entries under `hooks`; optionally sets `statusLine` |
| Codex | `~/.codex/hooks.json` (and each `~/.codex-*` folder you've signed in to) | Adds AgentSignal entries under `hooks`. **Trust hooks** has Codex's own app server write their `trusted_hash` to that folder's `config.toml` |
| opencode | `~/.config/opencode/plugins/agentsignal.js` | A small new plugin file |
| Antigravity | `~/.gemini/config/hooks.json` | Adds one `agentsignal` block |
| Antigravity CLI | `~/.gemini/antigravity-cli/settings.json` | Sets `statusLine` to AgentSignal (your own command keeps running through it) |
| Claude app | nothing | Its session records are only read |

Your own hooks and settings in those files are left alone. AgentSignal recognizes its own entries
by their exact command (the path to `AgentSignal` followed by `hook <agent>` or `statusline`). If a
settings file isn't valid JSON, Install stops and leaves it as it is instead of overwriting it.

**Updates** replace the AgentSignal app itself, only when you click **Update available**. The new copy
must be signed by the same Apple developer as the one you have, or it isn't installed. Your data and
settings stay as they are.

## Antigravity safety

Google has suspended Antigravity accounts that were used through third-party tools that reuse
Antigravity's login to reach Google's servers
([discussion](https://github.com/google-gemini/gemini-cli/discussions/20632)). To stay well
clear of that, AgentSignal:

- **never contacts Google** in any way;
- **never reads** Antigravity's login or tokens, and never talks to the Antigravity app's
  local server;
- **only uses** two documented settings: the hooks file (`~/.gemini/config/hooks.json`) and the
  agy CLI's status line (`~/.gemini/antigravity-cli/settings.json`). Both run a command on your
  own Mac;
- **only runs agy when you click ↻, and only after you allow it** (it's off until you click
  **Allow** on the Antigravity usage card, in the setup window or in Settings), as `agy -p /usage`,
  never on a timer and at most once a minute. Open only brings the app to the front.

**How usage gets in without asking Google.** The agy CLI already fetches your quota for its own
status line. Its [documented status line setting](https://antigravity.google/docs/cli/statusline)
runs a command of your choice and passes it that quota. AgentSignal installs itself as that command,
so it receives the numbers agy already has, much like Claude Code's status line. If you had your
own status line, it keeps working. The Antigravity desktop app has no such setting, so for it you
type the numbers in with ✎.

**When you click ↻**, AgentSignal runs `agy -p /usage`, exactly the command you'd type. agy asks
Google itself; AgentSignal never sees its login. ⚠️ A Google forum reply says wrapping `agy -p` in
third-party apps "is not supported under consumer plans", so this carries some risk. That's why it
only runs when you click, never in the background.

What AgentSignal never does, because these are the patterns linked to bans: reading agy's local
server with its CSRF token, or calling Google with Antigravity's login.
