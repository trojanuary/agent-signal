# Troubleshooting and uninstall

[← README](../README.md) · [Guide](guide.md) · [How it works](how-it-works.md) · [Privacy and safety](privacy.md) · [Troubleshooting](troubleshooting.md)

## Troubleshooting

| Problem | Fix |
| --- | --- |
| An agent doesn't show up | Check that Settings shows it as installed, then send a prompt in that agent. Sessions appear on their first event. |
| Codex doesn't show up | Trust AgentSignal's hooks: click **Trust hooks** in AgentSignal's Settings (or Codex app → **Settings → Hooks**, or `/hooks` in the CLI), then start a **new** chat. **Trust all** in Codex approves every hook in the list, so check it only holds hooks you know. |
| Codex's Settings → Hooks says "No hooks found" | Codex lists hooks there only for projects open in the app, so on a new Mac it's empty. Click **Trust hooks** in AgentSignal instead, or open a project in Codex first. |
| "Codex login expired" in Attention | Right-click ↻ on the Codex card and pick **Hard refresh**. If that doesn't help, click the item to copy the sign-in command, then paste it into Terminal. |
| Claude usage says "Limits and cloud sessions update again the next time Claude Code runs" | Normal. Until then, Claude cloud cards that were going turn gray and say when they were last seen that way ("Working 12h ago"): they may have finished since. AgentSignal has Claude Code renew its login by itself for those, at most every 8 hours. Claude Code's access token lasts a few hours and only Claude Code renews it (using only the Claude app doesn't). To update now, hold or right-click ↻ on the card and pick **Hard refresh**: it runs Claude Code once in the background, which renews its own login ([how it works](guide.md#hard-refresh)). |
| Codex cloud sessions don't show up | Turn on **Settings → Codex cloud sessions** (off by default). If they belong to your other workspace, Personal or Business, that one also needs its own login: use **Settings → Accounts → Add an account** ([how](guide.md#several-claude-or-codex-accounts)). |
| A second Claude or Codex account doesn't show up | Each account needs a login folder of its own: use **Settings → Accounts → Add an account**. If you signed in with plain `claude` or `codex`, that replaced the account in the usual folder. A folder you made yourself has to be in your home folder, with a name that starts with `.claude-` or `.codex-`. |
| "This is the same account as …" under Accounts | The browser signed in with the account it already had open. Click **Sign in again** and pick the other account or workspace. If the browser doesn't offer it, sign out on claude.ai or chatgpt.com first. |
| "Claude login in … isn't connected yet" in Attention | That login has no AgentSignal hooks, so its sessions don't show. Click **Connect** next to it in **Settings → Accounts**. |
| A hard refresh says "couldn't renew its login" | Check that you're online. If you are, the sign-in itself has ended: run `claude auth login` or `codex login` in Terminal, then click ↻. |
| A hard refresh "can't find" `claude` or `codex` | It needs the command-line program. AgentSignal looks in `~/.local/bin`, Homebrew, `/usr/local/bin` and nvm, and for Codex in the ChatGPT app. |
| "Claude Code's sign-in has expired" in Attention | Anthropic refused the sign-in. Right-click ↻ on the Claude card and pick **Hard refresh**. If it still says so, run `claude` in Terminal, sign in if it asks, then click ↻. |
| Claude limits are empty | AgentSignal shows limits for Pro and Max plans; Free plans have none to show, and Team and Enterprise seats haven't been tested. Check that **Live Claude usage** is on, or install the status line and send a prompt in Claude Code. |
| Open doesn't go to the right Terminal tab | Allow AgentSignal in **System Settings → Privacy & Security → Automation**. |
| You moved the app | The hooks point to the old place. Open the app from its new place, then in Settings click **Remove** and **Install** for each agent. |
| "AgentSignal is running from a temporary place" | macOS runs a downloaded app from a temporary copy until you move it in Finder, and hooks pointing there would break when AgentSignal quits. Quit it, drag **AgentSignal** into **Applications**, and open it from there. If it's already there, drag it to the Desktop and back. |
| The badge says "Download update" | The update couldn't install itself; hover over the badge for the reason. Most often your account can't change apps in **Applications**, or AgentSignal runs from somewhere else. Click the badge, download the DMG and drag AgentSignal to Applications. |
| You want to start over | Quit AgentSignal and delete `~/Library/Application Support/AgentSignal/data.json`. |

## Coming from Agent Deck

AgentSignal is Agent Deck's new name. To move over:

1. Quit Agent Deck, then [install AgentSignal](../README.md#install) and open it. It moves your data and settings
   over and points your agents' hooks at itself.
2. Codex asks you to trust the changed hooks once. Click **Trust hooks** in AgentSignal.
3. Drag the old AgentDeck app to the Trash.

## Uninstall

1. In Settings, click **Remove** next to each agent and next to the Claude status line. Or run:
   ```bash
   /Applications/AgentSignal.app/Contents/MacOS/AgentSignal uninstall claude codex opencode agy statusline
   ```
2. Quit AgentSignal and delete `/Applications/AgentSignal.app`.
3. Optional: delete `~/Library/Application Support/AgentSignal`.
