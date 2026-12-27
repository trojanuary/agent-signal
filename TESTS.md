# AgentSignal tests

Run them with:

```bash
./scripts/test.sh     # runs `swift test` and writes build/TEST-REPORT.md
```

Every test works inside a temporary fake home folder and a fake AgentSignal data folder (see
`Tests/AgentSignalTests/TestSupport.swift`). No test reads or changes your real `~/.claude`,
`~/.codex*`, `~/.gemini`, opencode data or AgentSignal data. `test_X05` checks this.

The suite needs only macOS and Swift: no accounts, no network, no agents installed. It runs on
every push on a GitHub Actions macOS runner. The online checks are covered too, with fake logins
(see `FakeLoginTests` below). The real-login checks are in `scripts/test-live.sh`, for your Mac only.

## Latest result

**616 passed, 0 failed**, with the known issues below marked as expected. Run on a Mac (macOS 26), 2026-12-27.

## What each test checks

### Status detection (`StatusTests`)
| Test | Checks | Result |
| --- | --- | --- |
| S01 | Each Claude Code hook event gives the right status (Starting, Working, Needs you, Finished, Stopped). | ✅ |
| S02 | Claude's "still idle" reminder is not treated as a question, but a permission prompt is. | ✅ |
| S03 | Codex hook events give the right status, including Interrupt counting as Finished. | ✅ |
| S04 | Antigravity hook events give the right status. | ✅ |
| S05 | An unknown event leaves the status unchanged. | ✅ |
| S06 | Where an agent runs is detected: Terminal, Ghostty, VS Code, the Claude app, the Codex app, the Antigravity app. | ✅ |
| S07 | Only notifications that are a question for you (permission, a form to fill, a background job waiting) make a card Needs you; sign-in done, a finished job or a mod's message don't. A turn that ends on an API error (StopFailure) is Needs you. | ⏳ |
| S08 | The menu bar number counts alerts and sessions waiting for you, but not snoozed ones; they count again when the snooze runs out, and a new request isn't snoozed. | ✅ |
| S09 | A hidden alert stays hidden until something really changes: a limit stays hidden when its reset time reads a few minutes off and comes back for the next window; the stopped-sessions line comes back only when a new session joins it, not when one leaves. | ⏳ |

### From events to sessions (`PipelineTests`)
| Test | Checks | Result |
| --- | --- | --- |
| P01 | A whole Claude session, from start through working, permission, finished and ended, shows correctly. The permission text reads "Allow Bash: npm install swiftlint?". | ✅ |
| P02 | Events are removed from the queue once read. | ✅ |
| P03 | Data is saved and loads again after a restart. | ✅ |
| P04 | A project is created from the folder name, and sessions in a subfolder join it. | ✅ |
| P05 | Each login folder (`~/.codex`, `~/.codex-work`) is its own account, and is reused. | ✅ |
| P06 | Where a session runs and its process id are recorded. | ✅ |
| P07 | Antigravity's own field names (conversationId, workspacePaths) are understood. | ✅ |
| P08 | A session whose process has exited becomes Stopped. | ✅ |
| P09 | A session whose process is alive stays Working. | ✅ |
| P10 | Broken lines in the event queue are skipped without losing the good ones. | ✅ |
| P11 | Claude's status line data becomes the 5-hour and weekly usage bars. | ✅ |
| P12 | Allow from the popover is written where the waiting hook picks it up. | ✅ |
| P13 | Removing a project removes its sessions, and only those. | ✅ |
| P14 | A data file saved by an older version still loads. | ✅ |
| P15 | A Codex session with no terminal and no app id is treated as the Codex app, so Open brings the Codex app forward. | ✅ |
| P16 | Codex app chats started without a project all go in one "Codex chats" project; Codex's own helper threads (in "/") get no card. | ✅ |
| P17 | A hidden session leaves the lists and comes back by itself when you send it a new request. | ✅ |
| P18 | Hiding a project hides its sessions. | ✅ |
| P19 | A session tracked by hand keeps the machine and status you set; only you change it. | ✅ |
| P20 | A Working session stays Working however long it's quiet; only a real signal (an event, the process ending, the agent's own list) changes it. | ✅ |
| P21 | A process number that macOS has given to another program is not the agent: a session whose process started after its last sign of life becomes Stopped. | ⏳ |
| P22 | A session that was opened and closed before anything was asked goes to Hidden, for Claude, Codex and Antigravity alike. One that was used stays, one you bring back stays, and it returns by itself when you start using it. Sessions saved by earlier versions are left alone. | ⏳ |
| P23 | The start of your latest request is kept for the card's second line, from Claude's, Codex's and Antigravity's own events. In a Claude project thread only your own words are kept, not the envelope around them. | ⏳ |
| P24 | Stopped sessions are never hidden for you. After two days the Attention list offers Show and Hide: Show outlines just those sessions and hides nothing, Hide hides just them. | ⏳ |
| P25 | A name you give a card with its pencil stays, whatever the agent calls the session later. | ⏳ |
| P26 | The main window's rows sort by the column whose title you click: newest activity first to start with, status in the order needs you, working, finished, stopped. | ⏳ |
| P27 | Projects are A to Z until you drag one. After that they keep the order you gave them, also after a restart, and new projects go after them. | ⏳ |
| P21 | The Attention list shows limits 85% or more used, expired Codex logins and agents whose hooks aren't installed. | ✅ |
| P22 | An opencode permission request from the plugin shows "Needs you" with what it asks. | ✅ |
| P23 | A hidden Attention item stays hidden until what it's about changes (for example, a new limit window). | ✅ |
| P24 | A Codex login that expired shows "expired", not also "hooks aren't approved". | ✅ |
| P25 | A session that goes from working to finished or stopped, or starts waiting for you, gets an unread dot (and a pop-up); other changes don't. | ✅ |
| P26 | A `data.json` that can't be read is kept aside as `data-unreadable-<time>.json`, not replaced by empty data. | ✅ |
| P27 | `AgentSignal demo` refuses to run without its own `AGENTSIGNAL_SUPPORT` folder, so your real data stays. | ✅ |

### Usage and accounts (`UsageTests`)
| Test | Checks | Result |
| --- | --- | --- |
| U01 | Codex's current log format (weekly limit only) is read with the plan name and an "as of" time. | ✅ |
| U02 | With both 5-hour and weekly limits, 5-hour is shown first. | ✅ |
| U03 | Limits that already reset show as "no recent use", not as a misleading 0%. | ✅ |
| U04 | Codex's older log format (resets_in_seconds) still works. | ✅ |
| U05 | The latest entry wins, and junk or partial lines are ignored. | ✅ |
| U06 | One Codex login used in two workspaces (Business and Personal, switched in the Codex app) gives two accounts, each with its own plan, label and usage. An unused login folder gets none. | ✅ |
| U07 | A long session that is still being written in an older day folder is still used. | ✅ |
| U08 | The Claude login email is read from Claude's local file. | ✅ |
| U09 | Antigravity login files are never opened, even when they exist. | ✅ |
| U10 | Plan names are readable ("Business Prolite"). | ✅ |
| U11 | The plan Codex reports decides whether a login is labelled Business or Personal. | ✅ |
| U12 | Opening an old Codex thread (which touches its file) does not bring back that thread's old numbers; the latest reading by its own time wins. | ✅ |
| U13 | Claude limits are read from Claude Code's own saved copy in ~/.claude.json, with the time it was fetched. | ✅ |
| U14 | A Codex chat belongs to the workspace whose limits its log last reported. | ✅ |
| U15 | Claude's model-only weekly limits (for example Fable) each get their own line. | ✅ |
| U16 | Live Codex limits from `codex app-server` are read: the plan, only the windows it has (5-hour, Weekly), and their reset times. | ✅ |
| U17 | Antigravity quota from the agy CLI's status line: only the Gemini models count, as "5-hour" and "Weekly"; the Claude and GPT group and agy's 1970 placeholder reset time are left out; only the quota and plan are kept, never the email. | ✅ |
| U18 | The pace mark on a usage bar is how far through its window we are (5-hour, Weekly and model weekly limits); windows of unknown length, without a reset time or already reset get none. | ✅ |
| U19 | "Out in …" shows only when the pace so far would use the limit up before it resets, not in the first tenth of a window, and not once it's used up. | ✅ |
| U21 | Each limit alert (85% used, going fast) fires once per window, and again in the next window. | ✅ |
| U22 | Changing plans (Pro to Prolite) keeps one Codex account, with the newest plan and numbers. | ✅ |
| U23 | Codex rows that earlier versions added for each plan are merged at launch: the newest numbers, their sessions and a typed label are kept. Business and other emails stay separate. | ✅ |
| U24 | A Codex cloud task goes to the workspace signed in to now, not the folder's first account. | ✅ |
| U25 | A 30-day Codex limit is called Monthly, from the logs and live, and has a pace mark. | ✅ |
| U26 | A dragged usage card takes the place of the card it is moved over, up or down. The order is kept after a restart, and new accounts go at the end. | ⏳ |

### Installing hooks (`HookInstallerTests`)
| Test | Checks | Result |
| --- | --- | --- |
| H01 | Installing Claude hooks keeps your own settings and hooks, adds one AgentSignal entry per event, and makes a backup. | ✅ |
| H02 | Installing twice adds no duplicates. | ✅ |
| H03 | Uninstalling removes only AgentSignal's entries. | ✅ |
| H04 | Codex hooks go into every Codex login folder, each naming its own folder. | ✅ |
| H05 | Antigravity gets only its own `agentsignal` block, and other tools' hooks stay. | ✅ |
| H06 | Your own Claude status line keeps working, and comes back on uninstall. | ✅ |
| H07 | The permission hook gets a longer timeout than the others; Codex's SessionEnd and Interrupt hooks stay at 3 s, Codex's limit. | ✅ |
| H08 | Settings shows Codex hooks as "not approved yet" until Codex records your approval in config.toml. | ✅ |
| H09 | The opencode plugin is written to opencode's plugins folder, reports through `AgentSignal hook opencode`, never goes online, and is removed cleanly. | ✅ |
| H10 | Installing Antigravity also sets the agy CLI's status line. Your own status line keeps running through ours and comes back, with its other settings, when you remove it. | ✅ |
| H11 | Claude hooks installed by an older version get new events (like StopFailure) by themselves at launch; your own hooks stay, and hooks you never turned on aren't added. | ⏳ |
| H13 | Codex hooks show as "not approved yet" again after they change (the app moved), even though Codex still holds the old approval. | ✅ |
| H14 | Approving someone else's Codex hooks doesn't count as approving AgentSignal's. | ✅ |
| H15 | Run from the disk image or macOS's temporary copy, AgentSignal connects nothing and leaves working hooks alone; removing still works. | ✅ |
| H16 | Connecting Codex before signing in says to sign in first and doesn't mark Codex as connected. | ✅ |
| H17 | One broken Codex `hooks.json` stops the install before any Codex folder is changed. | ✅ |
| H18 | A broken Antigravity CLI settings file stops the install before `hooks.json` is changed. | ✅ |
| H19 | Hooks added by Agent Deck (the old name) are replaced by ones that run AgentSignal, and its old opencode plugin is removed. | ✅ |

### The hook helper, run as a real program (`HookCLITests`)
| Test | Checks | Result |
| --- | --- | --- |
| C01 | A hook writes one event, prints nothing and exits successfully. | ✅ |
| C02 | A Codex hook knows which login folder it belongs to. | ✅ |
| C03 | An Antigravity hook reads its own event name format. | ✅ |
| C04 | Garbage input never makes the hook fail, so it can't break an agent. | ✅ |
| C05 | The hook finishes in well under a second. | ✅ |
| C06 | A permission hook doesn't wait when menu bar answering is off. | ✅ |
| C07 | With answering on, Allow from AgentSignal reaches the agent. | ✅ |
| C08 | With no answer, the hook gives up after its timeout and the agent shows its own prompt. | ✅ |
| C09 | The status line helper records limits. | ✅ |
| C10 | The status line helper still runs your own status line. | ✅ |
| C11 | `AgentSignal install` and `uninstall` from the command line work. | ✅ |
| C12 | The popover and main window draw without crashing. | ✅ |
| C13 | A Codex permission request that Codex's own reviewer answers ("Approve for me", read from the end of the session log) keeps the card Working with no alert; one you answer yourself is Needs you. | ⏳ |

### opencode (`OpenCodeTests`)
| Test | Checks | Result |
| --- | --- | --- |
| O01 | Busy, finished, idle-for-hours and archived sessions get the right status, and nothing is busy once opencode is closed. | ✅ |
| O02 | Only the session table is queried, never accounts, credentials or tokens. | ✅ |
| O03 | Recent top-level sessions are read, and sub-agents and old sessions are skipped. | ✅ |
| O04 | A busy opencode session appears in AgentSignal, and long-finished ones aren't added. | ✅ |
| O05 | No opencode installed means no sessions and no errors. | ✅ |
| O06 | A session opencode no longer lists (for example, deleted when you closed it) becomes Stopped. | ✅ |

### Claude app sessions (`ClaudeAppTests`)
| Test | Checks | Result |
| --- | --- | --- |
| A01 | A Code tab record gets the right status: working, needs you, finished, stopped or archived. An old summary doesn't count, and the app's placeholder title ("Local session…") is ignored. | ✅ |
| A02 | A Cowork session's status comes from the end of its log: an unanswered permission request is "needs you". | ✅ |
| A03 | An SSH session from the Code tab shows its host as the machine. A Cowork session shows its folder. Old sessions aren't added, and the account name and email in Cowork records are never kept. | ✅ |
| A04 | A Code tab session that also sends hook events keeps the hooks' status but takes the app's title. | ✅ |
| A05 | Remote Control starts a new session each time it connects; only the newest one per folder is shown, and the older ones are hidden, unless their process still runs. | ⏳ |
| A06 | Claude app projects (the app's cloud projects) become AgentSignal projects, each with one grey Untracked Claude session: the newest five the first time, then each new one. Opening one again moves its card up instead of adding a second. A removed one stays gone. A session one starts on this Mac joins it. The card says how many cloud sessions use the folder and, from the Claude app's log, when one last ran a command on this Mac. | ⏳ |
| A07 | A Claude Code session with Remote Control is one card: its copy in Anthropic's list (cse_/session_ prefix) and the app's early record card are dropped. | ✅ |
| A08 | Sessions in folders inside your home folder get their own projects instead of one project named after you; old data is fixed. | ✅ |
| A09 | Claude Code's own session file fixes what hooks miss: a turn stopped with Esc goes from Working to Finished, a session sent to the background leaves no stuck Working card, a card left behind by /clear in the same process is Stopped, and a real session name replaces the folder name. | ⏳ |
| A10 | Sessions without a folder share one Unsorted project (old duplicates are merged), and get the agent's name as title. A session started in your home folder is titled "Home folder". | ⏳ |
| A11 | A Claude project thread gets its own name, not the project's: the app's title, or, when the app left it untitled, the person's first request (their message or the words a coordinator quoted), else the coordinator's note. The app's later title replaces that guess, a name you gave stays, and older threads in the same folder are not hidden. | ⏳ |
| A12 | Claude Code sessions started in the same folder don't all read as the folder: each takes Claude Code's own name for it from its transcript (the name you typed with /rename first, else its newest own name), or your first request if it has none yet. A later name from Claude Code replaces it; a name you gave the card stays. A session from before AgentSignal kept requests gets its latest one from the same transcript. | ⏳ |
| A13 | A Claude project thread's card takes the name the thread gave itself (the newest, also over the app's first title), else the heading of its first task list, else the coordinator's note. The card's second line is the Claude app's note on where the session stands, until you ask something new; pasted output is left out of the request line. A terminal session Claude Code hasn't named yet takes its Remote Control copy's name, and that copy still gets no card. | ⏳ |
| A14 | A card you mark finished (✓) or stopped (■) stays that way when the Claude app or the cloud still reports it as before. It follows them again once the session does something new there: another status, or a new note on where it stands. A newer activity time alone doesn't count. | ⏳ |
| A15 | A cloud card you hide stays hidden until the session does something new (the cloud's activity time moving on isn't enough), and one you remove for good isn't added again by the cloud or the Claude app. | ⏳ |
| A16 | What you removed or hid survives reinstalling and updating: it is all kept in data.json (lists earlier versions kept in the app's settings move there). Removing a project keeps its cards and the project away, and a hidden card stays hidden when another card replaces it under a new id. | ⏳ |

### Things stay as you left them (`StayPutTests`)
| Test | Checks | Result |
| --- | --- | --- |
| Y01–Y10 | Removed and hidden cards, projects, accounts and alerts stay away: when Claude says it is idle, when you close the terminal, when opencode still lists the session, and when a reset time differs by a fraction of a second. A status you set or a session you track by hand keeps its status. | ✅ |
| Y11–Y20 | Statuses and times are true: nothing stays Working after a day away or after it was deleted in the Claude app, Esc on a permission prompt clears Needs you, `/compact` changes nothing, a permission card keeps its command and buttons, a second question wakes a snoozed card, times are when it happened, and a question in a hidden project shows. | ✅ |
| Y21, Y22, Y37 | Claude's Weekly Fable line survives a status line update, and an idle terminal's old numbers don't replace newer ones; a new window does. | ✅ |
| Y23–Y27, Y38 | One project per repo: after a rename, in another letter case, from the cloud and this Mac, and in a worktree. Two owners' repos of the same name stay apart. | ✅ |
| Y28–Y30 | A damaged event, events left by a crash, and a value this version doesn't know each lose nothing else. | ✅ |
| Y31–Y35 | What brings things back: a new request, a card that needs you, the next turn, and adding a removed account by hand. | ✅ |
| Y36 | A turn that ended on an error still needs you, though Claude Code is idle. | ✅ |
| Y39 | Long machine names are shortened on cards; addresses stay whole. | ✅ |
| Y40 | Codex installed with npm finds `node`, also when the app is opened from Finder. | ✅ |

### Cloud sessions (`CloudTests`)
None of these go online. They check how the answers are read and shown.

| Test | Checks | Result |
| --- | --- | --- |
| W01 | Claude cloud sessions get the right status: running, waiting for you, idle, quiet for hours, archived. | ✅ |
| W02 | Codex cloud tasks get the right status. A finished task you haven't opened is "needs you". | ✅ |
| W03 | A cloud session shows "Cloud" as its machine and joins the project named after its repo. It opens its web page, can't be resumed in a terminal, and stops once it leaves the list. | ✅ |
| W04 | A project or session you rename keeps your name; the agent's own title no longer replaces it. | ✅ |
| W05 | A Remote Control session on another computer goes into its repo's project (not Unsorted) and shows "Another computer" as its machine. Idle but still connected is Finished; disconnected is Stopped. | ✅ |

### Online checks with fake logins (`FakeLoginTests`)
These run the real online code from start to finish, but against fakes: a fake Claude login file,
a fake Anthropic server inside the test (no request leaves the test), and a fake `codex` program
that answers like the real one. With a fake home, AgentSignal never reads the real keychain or runs
the real Codex CLI.

| Test | Checks | Result |
| --- | --- | --- |
| L01 | Live Claude usage: the fake login is sent as a plain GET to api.anthropic.com, the windows show on the account, and 91% shows in Attention. | ✅ |
| L02 | An expired Claude login sends nothing at all, and the card and Attention say it expired. | ✅ |
| L03 | Claude cloud sessions: the organization comes from `~/.claude.json`, the session shows on Cloud in a project named after its repo, and it stops when it leaves the list. | ✅ |
| L11 | Claude project threads, which the cloud list leaves out, are asked for one by one by the id the Claude app keeps: each gets a card with its title and status under its project, the grey card is hidden, and leaving the list doesn't stop it. | ⏳ |
| L12 | Before the setup window's Start, no request is sent and no sign-in is read, even with a valid login. | ✅ |
| L04 | A "too many requests" answer makes that check wait an hour, even if you click refresh. | ✅ |
| L05 | Live Codex usage through the fake `codex app-server`: windows, plan "Business Prolite", Business label. It skips the notices sent before the answer. | ✅ |
| L06 | Codex cloud tasks through the fake `codex cloud list`. An expired login shows in Attention with the right sign-in command. AgentSignal only ever asks Codex for `app-server` and `cloud list`, and never uses its own network code for Codex. | ✅ |
| L07 | Clicking refresh runs a fake `agy -p /usage` (nothing runs it before), using the tab-separated layout agy prints without a terminal, and only the Gemini lines are kept; an unused window shows no reset time. | ✅ |
| L08 | agy's terminal layout (aligned columns, local time) is read too. | ✅ |
| L09 | A second Codex login folder in the same Business workspace adds no extra card. | ✅ |
| L10 | Two days before Claude Code's sign-in ends, Attention says so and clicking copies `claude auth login`; ten days before, nothing. Read on this Mac only. | ✅ |

### Safety promises (`SafetyTests`)
These scan the app's source code, so a future change that breaks a promise fails the suite.

| Test | Checks | Result |
| --- | --- | --- |
| X01 | Only `Online.swift` contains networking code. | ✅ |
| X02 | Nothing refers to Antigravity's credentials or its local server, and only the live Claude usage file reads the keychain. | ✅ |
| X03 | The only Antigravity paths used are `~/.gemini`, `~/.gemini/config/hooks.json` and the agy CLI's `~/.gemini/antigravity-cli/settings.json`. | ✅ |
| X04 | Antigravity is only started plainly in a terminal, or as `agy -p /usage` from one place: `refreshUsageNow`, which only the refresh buttons call. | ✅ |
| X05 | Tests only use the fake folders. | ✅ |
| X06 | No online check, sign-in read or pop-up permission prompt happens before the setup window's Start. | ✅ |
| X06 | The only requests are plain GETs for Claude usage and Claude cloud sessions, plus Codex's own `codex cloud list`. Codex's login file is never read. The Claude login is never refreshed or changed. | ✅ |

### Display text (`FormattingTests`)
| Test | Checks | Result |
| --- | --- | --- |
| F01 | Paths are shortened (`~`, `/tmp` instead of `/private/tmp`). | ✅ |
| F02 | Ages read "now", "4m", "2h", "3d". | ✅ |
| F03 | "MacBook Pro (38)" shows as "MacBook Pro". | ✅ |
| F04 | Permission prompts show the actual command or file. | ✅ |
| F05 | Business and Work labels get the business badge. | ✅ |
| F06 | Laptops, desktops and servers get the right icon. | ✅ |
| F07 | Time left reads "45m", "1h 8m", "2h", "2d 3h". | ✅ |

### Step-by-step scenarios (`Tests/AgentSignalTests/Scenarios`)
Each test replays a story: an agent does something, AgentSignal reads it, you click something, time
passes, the app restarts. The cards are checked after each step. `Replay.swift` has the building blocks
(`claude(...)`, `codex(...)`, `tick()`, `restart()`, `letTimePass(hours:)`, `expect(...)`) and the comment
above each test tells its story.

| File | Stories about | Tests | Known issues |
| --- | --- | --- | --- |
| `AgyDayTests` | Antigravity: many model calls in one turn, closing it without an end, quota from its status line | 19 | 13 |
| `AlertsAndCountsTests` | The menu bar number, blue dots, snoozing and alerts over days | 22 | 16 |
| `BusyDayTests` | Several agents at once, clicks in between, restarts and hours passing | 11 | 2 |
| `ClaudeDayTests` | Claude Code in the terminal: /clear, /compact, resume, forks, sub-agents, Esc, plans | 25 | 5 |
| `ClaudeDesktopTests` | The Claude app: Code tab, SSH, Cowork, Remote Control, project threads | 31 | 22 |
| `ClaudeUsageTests` | Claude's limits through a week, from open terminals, the saved copy and live answers | 19 | 10 |
| `CloudLifeTests` | Cloud sessions, project threads and Codex cloud tasks over many refreshes | 27 | 16 |
| `CodexAccountsTests` | Codex workspaces, plans, logins and folders that change over weeks | 26 | 16 |
| `CodexDayTests` | Codex in the terminal, its app and the cloud: helpers, approvals, interrupts | 26 | 14 |
| `FirstWeekTests` | Connecting and disconnecting, and what it does to the agents' settings files | 16 | 5 |
| `HookHelperTests` | Whole sessions through the real hook helper, with odd, huge and broken input | 28 | 7 |
| `InterleaveTests` | Events that arrive late, out of order, or disagree with each other | 19 | 7 |
| `LifecycleTests` | The app is closed, updated or asleep while agents keep working | 23 | 4 |
| `LiveAppTests` | Stories first seen by clicking around in the running app | 8 | 5 |
| `OpenCodeDayTests` | opencode through its database and its plugin | 25 | 14 |
| `PermissionsTests` | Allow, Deny, two requests at once, questions and plans | 18 | 6 |
| `ProjectLifeTests` | How sessions join projects: folders, repos, worktrees, names, order | 28 | 18 |
| `PutAwayTests` | Hide, remove, clear, mark and snooze, and what may bring a card back | 22 | 9 |
| `RandomReplayTests` | 200 random stories of 25 steps, checked against simple rules after every step | 5 | 3 |
| `TitlesOverTimeTests` | What a card is called over a session's life | 18 | 6 |

## Known issues

198 of the 416 scenarios show something that is wrong today. Each has a line such as
`XCTExpectFailure("Known issue 7: …")`, so the suite passes. When you fix the issue, the test fails
until you delete that line, and from then on it guards the fix. Search for `Known issue 7` to find an issue's tests.

| # | Severity | What goes wrong | Where | Tests |
| --- | --- | --- | --- | --- |
| 1 | High | A helper agent's step clears another helper's waiting question | Store.swift apply, HookCLI.swift | 3 |
| 2 | High | When two requests wait, answering one hides the other | Store.swift answer, HookInstaller.swift (opencode plugin) | 3 |
| 3 | High | New activity moves cards under the pointer, so Allow can approve the wrong request | Store.swift sessions | 1 |
| 4 | High | Deny shows Finished at once, though the agent goes on | Store.swift answer | 2 |
| 5 | High | No Finished alert when a turn ends right after a permission request | Store.swift notify | 2 |
| 6 | High | Renaming a card or saving an account puts its old status and numbers back | Store.swift update, MainWindow.swift, Cards.swift | 3 |
| 7 | High | Antigravity shows Finished, with an alert, after every model call | Store.swift status(for:) | 5 |
| 8 | High | A removed session with Remote Control returns as an "Another computer" card | Store.swift remove, syncCloud | 3 |
| 9 | High | Two Codex logins stop each other's cloud tasks, with false alerts | Store.swift syncCloud | 1 |
| 10 | High | A new Codex email gets the old email's limits, rows and chats | Store.swift Codex accounts | 5 |
| 11 | High | An opencode sub-agent gets its own card and alert, and its question is lost | OpenCode.swift, HookInstaller.swift | 2 |
| 12 | High | An opencode turn that was cut off flickers between Stopped and Working, with repeated alerts | Store.swift syncOpenCode, OpenCode.swift | 2 |
| 13 | High | opencode's questions and errors don't show as Needs you | HookInstaller.swift (opencode plugin) | 2 |
| 14 | High | Hidden opencode cards return when opencode is reopened | Store.swift follow | 2 |
| 15 | High | A card put away in the middle of a turn returns after AgentSignal restarts | Store.swift putAwayMidTurn | 4 |
| 16 | High | A card put away before its agent was closed or had started ignores your next request | Store.swift putAwayMidTurn | 5 |
| 17 | High | A hidden project stays hidden when new work starts in it | Store.swift showProject | 7 |
| 18 | High | Show does nothing on a card of a hidden project | PopoverView.swift | 1 |
| 19 | High | After the agent runs `cd`, the card's folder, name and Resume are wrong | Store.swift apply | 2 |
| 20 | High | Claude's questions and plans read "Allow AskUserQuestion: questions?" with Allow and Deny | Models.swift, HookCLI.swift | 2 |
| 21 | High | Sign-in, login, hook approval and stopped-session alerts never return once hidden | Store.swift attention | 4 |
| 22 | High | A request containing "<" gives no name and no second line | ClaudeApp.swift ask(in:) | 2 |
| 23 | High | A long quiet command in the Claude app counts as finished after 10 minutes | ClaudeApp.swift | 4 |
| 24 | High | Esc in the Code tab without hooks repeats the Finished alert | Store.swift syncClaudeApp | 1 |
| 25 | High | A waiting Claude app session you marked finished waits again the next day | Store.swift syncClaudeApp | 1 |
| 26 | High | A Claude app session becomes two cards, or returns, when its id comes late or changes | ClaudeApp.swift, Store.swift | 4 |
| 27 | High | A repo inside a folder you once used joins that folder's project | Store.swift projectFor | 1 |
| 28 | High | Esc isn't noticed in a login with its own config folder | ClaudeApp.swift | 1 |
| 29 | High | After the app is moved, Codex hooks and the status line still point at the old place | HookInstaller.swift | 1 |
| 30 | High | A terminal that repeats old numbers hides newer ones, so an 85% alert is missed | Store.swift usage | 1 |
| 31 | Medium | An allowed command still says Needs you until it ends | Store.swift | 2 |
| 32 | Medium | Allow and Deny stay on a card that can't be answered anymore | Store.swift setStatus, Cards.swift | 2 |
| 33 | Medium | The same limit alerts again, or loses its snooze, when its reset time moves a little | Store.swift limit alerts, snoozeKey | 3 |
| 34 | Medium | Old limits from an idle terminal or a closed app replace newer ones | Store.swift usage | 7 |
| 35 | Medium | The stopped-sessions reminder repeats or loses its snooze when one card goes | Store.swift attention | 3 |
| 36 | Medium | An Esc from hours ago says "finished now" | Store.swift syncClaudeCode | 1 |
| 37 | Medium | Codex accounts without a plan, or added by hand, disappear at every restart | Store.swift load | 4 |
| 38 | Medium | Removing, adding back or naming Codex rows mixes up Personal and Business | Store.swift Codex accounts | 5 |
| 39 | Medium | The account you pick for a chat is changed back | Store.swift Codex accounts | 1 |
| 40 | Medium | Chats from a second Codex folder lose their title, their card or Resume | Store.swift, Actions.swift | 3 |
| 41 | Medium | A Codex chat that runs for weeks stops updating the limits | Usage reader | 1 |
| 42 | Medium | A card you moved to another project jumps back | Store.swift | 4 |
| 43 | Medium | Renaming or moving a chat in the Codex app doesn't reach its card | Store.swift syncCodex | 4 |
| 44 | Medium | Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted | GitRepo.swift, Store.swift projectFor | 8 |
| 45 | Medium | opencode's own session names don't reach the card | Store.swift syncOpenCode | 2 |
| 46 | Medium | A locked, rebuilt or slightly late opencode database stops working cards | OpenCode.swift | 3 |
| 47 | Medium | A waiting card you hid returns as soon as you answer it | Store.swift follow | 2 |
| 48 | Medium | Names given in the Claude app don't reach the card | Store.swift syncClaudeApp | 3 |
| 49 | Medium | Remote Control's cleanup hides cards you brought back, and loses a name you gave | Store.swift | 3 |
| 50 | Medium | Open goes to the Claude app for a session you continued in Terminal | Store.swift syncClaudeApp | 1 |
| 51 | Medium | A snoozed card stays asleep when a different question comes | Store.swift follow | 2 |
| 52 | Medium | The Claude app's notes are shown late, or not used | Store.swift syncClaudeApp, ClaudeApp.swift | 4 |
| 53 | Medium | Cloud threads that were quiet, or behind 30 newer ones, are no longer followed | Store.swift, Online.swift | 4 |
| 54 | Medium | Cloud cards you hid, removed or marked return without anything new | Store.swift syncCloud, follow | 5 |
| 55 | Medium | Codex cloud tasks: a failed one says Finished, and an older one that still runs says Stopped | Online.swift | 2 |
| 56 | Medium | An expired sign-in is silent when only Cloud sessions is on | Online.swift | 1 |
| 57 | Medium | Half an emoji or a broken character drops the whole event | HookCLI.swift | 4 |
| 58 | Medium | Very long commands and error messages are kept whole | HookCLI.swift | 2 |
| 59 | Medium | Events that arrive out of order leave a finished card Working | Store.swift apply | 5 |
| 60 | Medium | Codex chats disappear when Codex's list can't be read, or when you show a deleted one | Store.swift syncCodex | 2 |
| 61 | Medium | Connecting handles some settings files badly: links, empty files, a deleted status line | HookInstaller.swift | 4 |
| 62 | Medium | A name you type is overwritten by the agent's next event | Store.swift apply | 2 |
| 63 | Medium | A pasted 64 KB first request or a cut-off rename loses the name | ClaudeApp.swift | 2 |
| 64 | Low | An alert and its bar can differ by 1% | Store.swift | 1 |
| 65 | Low | The 5-hour bar moves below Weekly after it was away | Store.swift usage | 1 |
| 66 | Low | A config folder written with a slash at the end becomes a second account | Store.swift | 1 |
| 67 | Low | The sign-in warning stays after live usage is turned off | Online.swift | 1 |
| 68 | Low | Hidden and removed cards leave a blue dot | Store.swift unread | 2 |
| 69 | Low | Reopening a session and quitting it sends a Stopped alert | Store.swift notify | 1 |
| 70 | Low | One ended sign-in gives two alerts | Store.swift attention | 1 |
| 71 | Low | "Until tomorrow morning" after midnight lasts 32 hours | Cards.swift | 1 |
| 72 | Low | The menu bar number is late when a session reaches two days | Store.swift | 1 |
| 73 | Low | Names stop at "e.g.", and typed `&amp;` becomes `&` | ClaudeApp.swift | 2 |
| 74 | Low | Deleting an opencode session AgentSignal never showed adds a hidden card | Store.swift apply | 1 |
| 75 | Medium | A removed card stays away when its session asks for permission | Store.swift apply | 1 |
| 76 | Medium | A question asked while AgentSignal was closed gives no alert when it opens | Store.swift notify | 1 |
| 77 | Medium | A removed Codex cloud task never returns, even when you send it a follow-up | Store.swift syncCloud | 1 |
| 78 | Medium | A second clone or a moved repo gets a new project | Store.swift projectFor | 2 |
| 79 | Low | Pressing Esc in Codex gives a Finished alert | Store.swift notify | 1 |
| 80 | Low | With live usage off, a lower number from the terminal you use doesn't lower the bar | Store.swift usage | 1 |

## Bugs these tests found (all fixed)

- The hook path was wrong when run outside the app, which caused duplicate hooks on reinstall
  and hooks left behind on uninstall (H01–H03, H06).
- Sessions saved before machine names were cleaned up still showed "MacBook Pro (38)".

## Not covered yet

- Clicking through the real menu bar popover. macOS needs accessibility permission for that.
  C12 checks that the views draw.
- SSH sessions started outside the Claude app (a plain `ssh` in a terminal). Track those by hand.
