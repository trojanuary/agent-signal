# AgentSignal guide

[← README](../README.md) · [Guide](guide.md) · [How it works](how-it-works.md) · [Privacy and safety](privacy.md) · [Troubleshooting](troubleshooting.md)

A tour of everything in the app. New here? Start with the [README](../README.md).

## Words used in AgentSignal

| Word | What it means |
| --- | --- |
| **Hook** | A setting in Claude Code, Codex or Antigravity that runs a command when something happens, such as "a turn finished". It's the agent's own, documented feature. AgentSignal adds a hook that writes one line to a file on your Mac, so it knows what each session is doing. |
| **Install / Remove** | Adds or takes out AgentSignal's hooks for one agent. See [what Install changes](privacy.md#what-it-changes-on-your-mac). |
| **Session** | One conversation with an agent. Starting Claude Code three times gives three sessions. |
| **Needs you** | The agent is waiting for a permission ("Allow Bash: npm test?") or an answer. |
| **Attention** | The list at the top of the popover of things that aren't sessions but need you: a nearly used-up limit, an expired login, hooks not set up. |
| **Untracked** | A gray card for something AgentSignal knows exists but can't see the status of, such as a Claude app project that runs in the cloud. |
| **5-hour / Weekly limit** | The usage windows of a Claude or Codex subscription. Each resets at its own time. **Weekly Fable** is a weekly limit for one Claude model (Fable). |
| **Status line** | The line Claude Code and the agy CLI show under the prompt. AgentSignal can read your limits from it. |
| **Remote Control** | A Claude Code feature that lets you drive a session on your Mac from claude.ai or the phone app. |
| **Cloud session** | A Claude Code or Codex session that runs on Anthropic's or OpenAI's servers rather than your Mac. |
| **agy** | The Antigravity command-line tool. |
| **opencode** | An open-source coding agent for the terminal, with an optional desktop app. |

## First launch: the setup window

The first time you open AgentSignal, a setup window lists **Claude, Codex, Antigravity and
opencode**: *Ready* when its hooks are in, *Found on this Mac* with a **Connect** button, or *Not on
this Mac*. Codex shows a **Trust hooks** button: Codex runs new hooks only once they are trusted.

**Signing in to agy.** Open *How to sign in to Antigravity's CLI (agy)* under Antigravity:

1. Click **Open agy in Terminal** (or type `agy` in any terminal).
2. Pick **Google OAuth**. agy opens Google's sign-in page; choose your account and allow access.
3. Google Antigravity shows *"Paste this code into your application"*. Click **Copy to clipboard**.
4. Back in the terminal where agy waits, paste the code (⌘V) and press Return.

The code goes to agy, never to AgentSignal.

**Accounts** lists your Claude and Codex logins. If you use more than one, for example Business and
Personal, add the others there: see [Several Claude or Codex accounts](#several-claude-or-codex-accounts).

The window also has the **Show agent usage?** switches
(one per agent, each with its risk), cloud sessions (Codex's are off until you turn them on), the Claude status line, a short privacy
summary, notifications and launch at login. **Start** opens the main window. Open it again any time
from **Settings → Data → Show setup again**.

<p align="center"><img src="images/setup-window.png" width="600" alt="The setup window: the agents it found with a Connect button where needed, and your Claude and Codex accounts with an Add an account button"></p>

### Connecting agents by hand

The setup window does all of this for you. You can also do it in **Settings** (the gear in the popover):

<p align="center"><img src="images/settings.png" width="420" alt="Settings: an Install button for each agent"></p>

1. **Click Install next to each agent you use.** This adds a hook that tells AgentSignal what the agent is doing.
   It backs up the file first, and **Remove** undoes it. [Exactly which files change](privacy.md#what-it-changes-on-your-mac).
2. **For Codex, click Trust hooks.** Codex's own app server then trusts AgentSignal's hooks, and only those. You
   can also do it in Codex, under **Settings → Hooks** (**Trust all** approves every hook in the list) or with
   `/hooks` in the CLI. Start a new Codex chat afterward. Codex asks again for each login folder and after each
   reinstall; until then AgentSignal shows "not approved yet".
3. **If you like, get Claude usage from the status line.** Click **Install** on "Claude usage from Claude Code's
   status line". If you have your own status line, it keeps working.

Sessions that were already open show up after their next prompt.

Or do it from the command line:

```bash
/Applications/AgentSignal.app/Contents/MacOS/AgentSignal install claude codex opencode agy statusline
```

## Light or dark

AgentSignal is dark by default. Pick **Light** or **Match macOS** in **Settings → Appearance**.

<p align="center"><img src="images/light-popover.png" width="285" alt="The popover in light mode"></p>

## The menu bar icon

The icon is a small traffic light. When something is waiting for you, it turns into a **⚠ with a
count**, so you can see it from any app. The count is the Attention items plus the sessions
that need you. Snoozed ones aren't counted (see below).

## Notifications and the blue dot

When a session starts waiting for you, or stops working (Working → Finished or Stopped), you
get a pop-up:

<p align="center"><img src="images/notification.png" width="256" alt="A notification: Add retries to the payment webhook · Claude. Finished, ready for review"></p>

Click it to open the menu bar popover on that session, with its details beside it.

The menu bar icon also gets a **blue dot**, like unread mail. Opening the popover clears it;
the cards that changed keep their own blue dot until you close it.

<p align="center">
  <img src="images/menubar-dot.png" width="52" alt="The menu bar icon with a blue dot">
  &nbsp;&nbsp;
  <img src="images/popover-unread.png" width="285" alt="The popover: the two finished cards have blue dots">
</p>

Two days before Claude Code's sign-in ends (the date `claude auth login` is needed again), you
also get one pop-up and an Attention item; click it to copy the command. Codex has no such date
(an expired Codex login shows in Attention), and Antigravity's sign-in is never read.

**Allowing the pop-ups.** AgentSignal asks macOS for permission when it first opens; click
**Allow**. If they end up blocked, Attention says so, and clicking it opens AgentSignal's page in
macOS Notifications settings. Settings shows whether macOS allows them, with **Send a test**.
Turn the pop-ups off there with **Notify when an agent needs you, finishes or stops**.

<p align="center">
  <img src="images/notifications-blocked.png" width="285" alt="Attention: macOS blocks AgentSignal's pop-ups">
  &nbsp;&nbsp;
  <img src="images/settings-notifications.png" width="330" alt="Settings: Notify when an agent needs you, finishes or stops. Allowed by macOS. Send a test">
</p>

## The popover: your agents

Click the icon to open the popover. This is where you'll spend most of your time.

<p align="center"><img src="images/popover-agents.png" width="285" alt="The popover in Agents mode"></p>

A card has three lines: the session's **name**, a small gray line with **where it stands or what
you last asked**, and where it runs. Point at a card for its buttons, including a **pencil** to
rename it.

From top to bottom:

1. **Header buttons:**
   - **+** starts a new agent session, a project, an account, or a session you track by hand.
   - **⤢** (the expand arrows) opens the main window, the full dashboard (⌘O).
   - **⚙** opens Settings, and **⏻** quits.
2. **Agents · Projects · Usage** tabs switch between the three views.
3. **Filters** (Agents only): All, Needs you, Working, Finished, Stopped, each with a count. The chip with the
   crossed-out eye on the right lists the sessions you've hidden; you can bring each one back or remove it for good.
4. **Attention:** things that need you that aren't sessions. In the screenshot, a Claude weekly
   limit is 92% used. It also lists Codex logins that have expired, Codex hooks waiting for your
   approval, and agents on this Mac that aren't connected yet.
   - **Click an item** to go to the right place: its usage card, Settings, the Codex app, or (for
     an expired login) it copies the sign-in command for you.
   - The **moon** snoozes an item for 30 minutes, 1 hour, 4 hours or until 9 AM tomorrow. It
     stays in the list, dimmed, with the time it wakes; it isn't counted in the menu bar until
     then. Click the time to wake it now.
   - The **eye** hides an item until something changes (for example, a new limit window starts).
   - Click the **ATTENTION** header to fold the list away.
5. **Session cards**, grouped by status. Click a group's header (NEEDS YOU, WORKING, FINISHED, STOPPED, UNTRACKED) to fold it;
   folded, it shows how many cards it hides, and AgentSignal remembers it. **UNTRACKED** holds your
   Claude app projects in gray: they run in the cloud, where AgentSignal can't see their status.
   Each card shows:
   - the **agent icon**, with a small badge for the account: a green person for Personal, a purple
     briefcase for Business;
   - the **title**: the session's name, or the folder name if it has none;
   - the **machine** and **folder** (hover the folder to see its full path);
   - the **status** and how long it's been in it (for example, "Waiting 1m").
   - **Needs you** cards also show what the agent is asking, such as *Allow Bash: npm test?*
     If you turn on **Answer permission prompts from the menu bar** in Settings, Claude and Codex
     cards also get **Allow** and **Deny** buttons.
   - Point at a **Needs you** card for its **moon**: snooze it like an Attention item. It moves to
     the end of the group, dimmed, with the time it wakes, and a new request from that session isn't snoozed.
   - **Open** appears on Finished and Needs you cards, and on any card when you hover. It reads
     **Open in App** when the session runs in a desktop app rather than a terminal. Hovering shows small buttons in place of the status: on a Working card **✓** (mark finished), **■ Stop**,
     **hide** (the crossed-out eye) and **remove** (the trash, which asks first); on a stopped card **▶ Resume**, hide and remove. For a terminal session ■ interrupts it
     and ▶ resumes it in a new terminal (see [Open, Stop, Resume](#open-stop-resume)). AgentSignal can't reach
     sessions in an app or the cloud, so there ■ only marks it stopped and ▶ opens it.
6. **Clear** next to STOPPED hides all stopped sessions at once.
7. **Mark as…** in a Working or Needs you session's details (click its card) sets it to Finished
   or Stopped yourself, handy when an agent ended without telling AgentSignal. If the agent sends a
   new event later, its real status wins. The same choice is in the ⋯ menu in the Projects tab and
   in the main window's right-click menu.

### What the statuses mean

| Status | Meaning | What sets it |
| --- | --- | --- |
| **Starting** | The session opened, but nothing has happened yet | The agent's "session start" event |
| **Working** | Thinking or running tools | You sent a prompt, or the agent used a tool |
| **Needs you** | Asking for permission or asking you a question | A permission or notification event |
| **Finished** | The turn is done and it's waiting for your next prompt | The agent's "turn finished" event |
| **Stopped** | The session ended, or its process is gone | A "session end" event, or the process exited |

A session only changes status when the agent says so. AgentSignal never guesses from a timer.

## Session details

Click any card to open its details beside the popover.

<p align="center"><img src="images/popover-details.png" width="525" alt="The details card next to the popover: project, account, folder, machine, where the session stands, your latest request, a note"></p>

It shows **where the session stands** (the Claude app's own one-line note after its latest turn)
and **your latest request** to it, in full. Here you can:

- **rename** the session (click the title; on a card, the pencil that appears when you point at it does the same);
- move it to another **project**, or change its **account**;
- add a **note** for yourself;
- **Open** it, or **Reveal in Finder** to open its folder;
- **hide** it (eye), **remove** it (trash), and for terminal sessions **Stop** or **Resume** it.

## The popover: projects

Open the **Projects** tab to see one card per project, with how many sessions are in
each status. **Click a card** to list its sessions under it, and click a session for its details.

- **Edit, hide or remove:** click **⋯** on a card (or right-click it) to rename, hide or remove
  the project. Removing a project also removes its sessions from AgentSignal. With a card open,
  hover a session and click its **⋯** (or right-click it) to open, rename, move, hide or remove it.
  Renaming happens in place: type the new name and press Return, or Escape to cancel. Nothing
  here changes the agents themselves, only what AgentSignal shows.

<p align="center"><img src="images/popover-projects.png" width="285" alt="The popover in Projects mode: one card per project with its agents, machine, folder and status counts"></p>

- Projects are listed A to Z until you **drag one** onto another: it lands just before that one,
  and from then on the order is yours. The main window's sidebar (drag a project up or down there)
  and its table follow the same order. New projects go after the ones you placed.
- A project is created **automatically** the first time an agent runs in a new folder, named
  after that folder. Sessions in a subfolder join the parent folder's project, except for your home
  folder: a session started right in ~ goes to **Home folder**, and folders inside it get their own projects.
- Chats in a **Codex app project** go into an AgentSignal project with the same name. Codex chats
  started without a project go into one **Codex chats** project.
- **Claude app projects** (the projects you start in the Claude app, which run in the cloud)
  also get a card, with one gray Claude session marked **Untracked** (☁︎). The Claude app keeps
  only their names on your Mac, so AgentSignal can't tell whether they're working. Sessions such a
  project starts on your Mac, in a folder with the same name, join its card. The first time, only
  your five newest are added; after that each new one is. One you hide or remove stays gone.
- **Threads of a Claude app project** that run in the cloud get their own cards while **Cloud sessions** is on,
  under the project of the same name, or the one that already holds the project's other threads.
- Cloud sessions join the project whose name matches their repository.

## Usage

Open the **Usage** tab: one card per account, one bar per limit window. Clicking a usage item under
Attention opens this tab on that card.

<p align="center"><img src="images/popover-usage.png" width="285" alt="Usage cards for Claude, Codex and Antigravity"></p>

- Each window is a limit with its own reset time: **5-hour**, **Weekly**, and for Claude
  sometimes a model-specific weekly limit, such as **Weekly Fable** (the weekly limit for the Claude Fable model).
- A bar turns orange at 85% or more, and the limit also appears in **Attention**.
- The small **tick** on each bar is the pace mark: where you'd be if you used the limit evenly
  over the window. Left of the tick, you're fine; right of it, you're using it faster.
- When your pace so far would use a limit up before it resets, the reset time is replaced by
  **out in 1h 20m** in orange.
- **Pop-ups:** once per window when a limit reaches 85%, and once when it's on track to run out
  before it resets. Turn them off in **Settings → Notify when a limit is nearly used up or going fast**.
- **Your own order:** click a card, hold, and move it up or down; the others make room. The main
  window's cards can be dragged too, and both keep the same order. New accounts go at the end.
- **↻** asks for fresh numbers right away (it spins while it works). Hold or right-click it for a
  [hard refresh](#hard-refresh).
- **Codex** gets one card per workspace, because one Codex login can switch between Personal and
  Business, and each has its own limits. The small label next to the name (Pro, Business) is
  the plan. Changing plans updates the card; it doesn't add another one.
- **Codex Personal and Business at the same time:** a Codex login folder is signed in to one workspace at a time, and
  only that one's limits and cloud sessions can update. The other card says so. To follow both, give the other one a
  login of its own with **Add an account** ([how](#several-claude-or-codex-accounts)), or click **Copy** on its card
  and paste the command into Terminal. Your usual login stays as it is, and each cloud session shows under its own account.
- **Allow usage access.** A card whose check is off shows *"Antigravity: Allow usage access to
  show this agent's limits."* **Allow…** opens **Show agent usage?**, which says what the check does
  and its risk, with **Allow** and **Don't allow**. Live Claude and Codex usage are on unless you
  turned them off; Antigravity's is off until you allow it.
- **Antigravity** (Gemini models only): once allowed, click **↻** and AgentSignal runs `agy -p /usage`, the
  same command you'd type, and reads the result. It never does this on its own, only when you
  click. The numbers also fill in by themselves while you use the agy CLI in a terminal (see
  below). **✎** still lets you type them in.

Where the numbers come from:

| Agent | Source |
| --- | --- |
| Claude | **Live:** asks Anthropic every 10 minutes, the same request Claude Code's `/usage` makes. **Local:** the last numbers Claude Code saved, and its status line. |
| Codex | **Live:** asks Codex's own `codex app-server` every 10 minutes. **Local:** the limits Codex writes into its session logs. |
| Antigravity | **When you click ↻:** runs `agy -p /usage`. **Local:** the agy CLI hands its own quota to its status line command, which AgentSignal installs. Only the Gemini models' 5-hour and weekly limits. |
| opencode | It has no plan limits. |

"Live" checks can be turned off in Settings. See [Going online](privacy.md#going-online-exactly-what-it-does).

### Several Claude or Codex accounts

Claude Code and Codex are signed in to one account per folder: `~/.claude` and `~/.codex`. To follow Business and
Personal at the same time, each account needs a folder of its own, also when both use the same email.

1. In the setup window or in **Settings**, under **Accounts**, click **Add an account** and pick Claude or Codex, and
   Business or Personal.
2. Terminal opens and runs the agent's own sign-in, which opens your browser. Pick the account or workspace you
   want there. The browser may first offer the one you used last.
3. The login shows up under **Accounts** by itself. It gets its own usage card, its cloud sessions show under it,
   and AgentSignal's hooks are added to its folder if you connected that agent. For Codex, click **Trust hooks** once more.

In the setup window, from picking an account to the finished login:

<p align="center"><img src="images/setup-add-account.png" width="560" alt="Three steps in the setup window's Accounts section: the Add an account menu with Claude and Codex, Business and Personal; Claude Business waiting for you to finish signing in, with Open again and Cancel; and Claude Business in the list with the command that starts it and a Copy button"></p>

Later, the same in **Settings**:

<p align="center"><img src="images/settings-add-account.png" width="100%" alt="Three steps in Settings under Accounts: Codex Personal picked in the Add an account menu, waiting for you to finish signing in, and in the list with its start command"></p>

Each account then has its own card:

<p align="center"><img src="images/several-accounts.png" width="760" alt="The main window with a usage card each for Claude Personal, Claude Business, Codex Business, Codex Personal and Antigravity"></p>

To work with that account in a terminal, start the agent with the command shown under the login (**Copy** copies it),
for example `CLAUDE_CONFIG_DIR=~/.claude-business claude`. To type less, add an alias to `~/.zshrc`:

```bash
alias claude-business='CLAUDE_CONFIG_DIR=~/.claude-business claude'
```

- **Your usual login stays as it is.** Plain `claude` and `codex` keep using it.
- **Two logins with the same account** show a warning. Click **Sign in again** and pick the other account in the browser.
- **Folders you already made** are found too, if they are in your home folder and start with `.claude-` or `.codex-`.
  If one isn't connected yet, click **Connect** next to it.
- **The Claude app** is signed in to one account at a time. Its sessions show under the login of the same
  organization.
- **To stop following a login,** right-click its account in the main window's sidebar and pick **Remove account…**. This doesn't sign it out.

### Hard refresh

Claude Code and Codex sign in with a token that runs out: Claude Code's after a few hours, Codex's after some
days. Only the program itself renews it, when it runs. If you've only used the Claude app for a while, for example,
Claude's card says *"Limits and cloud sessions update again the next time Claude Code runs in Terminal, or hold ↻ for a hard refresh"*, and ↻ can't help.

<p align="center"><img src="images/hard-refresh.png" width="480" alt="The menu of the Claude card's refresh button, open on Hard refresh: Runs empty claude once in the background"></p>

Either of these starts one:

- **Hold ↻** on a card, move to **Hard refresh** and let go. Or **right-click ↻** and click it.
- The ↻ above the cards, or the arrow beside **Refresh** in the main window, does it for Claude and Codex together.

What it runs, in the background and without a Terminal window:

| Agent | Runs | Then |
| --- | --- | --- |
| Claude | `claude -p /usage`, which shows your limits. To ask for them, Claude Code renews a token that ran out. Your hooks and MCP servers don't run, and no session is saved. Runs for each Claude login folder | Asks for limits and cloud sessions again |
| Codex | Codex's own `codex app-server`, asked to renew the login (`account/read`), for each Codex login folder | Asks for limits and cloud sessions again |
| Antigravity | Nothing extra: ↻ already runs agy itself (`agy -p /usage`) | |

- It sends no message to a model, so it uses none of your limits and starts no session.
- It needs the `claude` or `codex` command on this Mac. The card says so if AgentSignal can't find it.
- It runs when you click, at most once a minute. It also runs by itself, at most every 2 hours for each login, when a token
  ran out while a cloud session of that login was working or waiting for you: without it, AgentSignal wouldn't hear that the
  session finished. Turn off **Cloud sessions** in Settings to stop that. After a "too many requests" answer, that check still waits its hour.
- Codex cloud sessions only come up if **Codex cloud sessions** is on in Settings (it's off by default). If it's off,
  the card says so after a hard refresh, with a **Turn on** button.
- If the sign-in itself has ended, nothing can renew it. The card then gives you the command:
  `claude auth login` or `codex login`.

## The main window

Open it with the **⤢** expand button in the popover, or ⌘O. It shows everything at once, in a table.

<p align="center"><img src="images/main-window.png" width="675" alt="The main window: sidebar, session table grouped by project, usage cards"></p>

- **Sidebar:** projects, then session views (All, Needs you, Working, Finished, Stopped), then machines, each with a session count, and
  accounts. Hover an account to see its email. Right-click an item to
  rename, edit or remove it. **Hidden** (when you have hidden sessions) lists them so you can show them again.
- **Renaming:** double-click a project's name (or hover it and click ✎), or right-click a session
  → **Rename…**. The new name is AgentSignal's own; the agent itself isn't changed, and its title
  won't replace yours later.
- **Table:** sessions grouped by project, A to Z. Inside a project the rows start with the newest activity on top; click a column's title to sort by it, and again to turn the order round. Hover an account to see its email. Drag a column edge to resize it. Double-click a row to
  open the session; right-click for more, such as *Move to project*.
- **Usage by account** along the bottom, with **Refresh**. Click its title to fold the cards away; folded, it
  shows the fullest limit (for example "highest: Claude · Personal 92% weekly fable").

## Updates

When a new version is out, an **Update available** badge appears next to the name in the popover and
the main window. Click it: AgentSignal downloads the new version, checks that it's signed by the same
developer, puts it in place of the old one and reopens. Your agents keep running and your data stays.

If that doesn't work, the badge changes to **Download update** and opens the download page instead; hover
over it to see why. **Settings → Updates** shows your version, checks right away, or turns the checks off.

Version 0.2.0 and older don't have the badge, so download the new version once by hand.

## Starting and tracking sessions

**+ New** offers a new session, a new project or a new account. The **New session** sheet has
two tabs:

- **Start it here:** opens a terminal in a folder you pick and starts the agent you pick, with the
  account you pick. Choose Terminal or Ghostty in Settings.
- **Track a session by hand:** for anything AgentSignal can't see by itself, such as an agent on
  another computer over SSH or Parsec. Give it a title, project, machine, folder and status. AgentSignal
  never changes it on its own; you set its status from its details.

<p align="center"><img src="images/new-session.png" width="525" alt="The New session sheet, on its Track by hand tab"></p>

## Open, Stop, Resume

**Open** takes you to wherever the session lives:

| Where it runs | What Open does |
| --- | --- |
| Terminal or iTerm2 | Brings that exact tab to the front (macOS asks once for permission) |
| Ghostty (1.3 or later) | Focuses that exact terminal |
| Codex app | Opens that exact chat |
| Claude app, Antigravity, VS Code, Cursor | Brings the app to the front |
| OpenCode app | Brings the app to the front, or opens opencode's web page if only its server is running |
| Cloud | Opens the session's web page (claude.ai/code or chatgpt.com/codex) |

**Stop** sends Ctrl-C to an agent running in a terminal. It's not offered for desktop apps,
because one app process runs many chats and stopping it would stop them all.

**Resume** opens a new terminal in the same folder and runs `claude --resume <id>` or
`codex resume <id>`, with the same account.
