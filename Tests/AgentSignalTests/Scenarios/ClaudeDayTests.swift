import XCTest
@testable import AgentSignal

/// A power user's day in Claude Code in the terminal, step by step: /clear, /compact, /resume, forks, two
/// sessions in one folder, subagents, plan approval, Esc, rate limits, closed terminals, tmux left for days.
@MainActor
final class ClaudeDayTests: ReplayTestCase {
    /// Cards that count in the menu bar number: waiting for you and not snoozed.
    var waiting: Int { store.sessions(status: .needsYou).filter { store.snoozedUntil(Store.snoozeKey($0)) == nil }.count }
    /// The Attention list's line about stopped sessions, if it shows.
    var stoppedLine: [String] { store.attention.map(\.text).filter { $0.contains("stopped") } }

    // MARK: Esc

    // You ask, press Esc, ask again, get a permission prompt, press Esc on it, and the app restarts.
    func test_escTwiceInOneSessionEndsFinishedEachTime() {
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); claudeSays("busy"); tick()
        expect("app: working")
        claudeSays("idle"); tick()                                   // Esc: no hook event, only Claude Code's own file
        expect("app: finished")
        store.unread = []                                            // you open the popover
        claude("UserPromptSubmit", ask: "Try again", pid: getpid()); claudeSays("busy", secondsFromNow: 0); tick()
        expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "npm test", pid: getpid()); tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        XCTAssertEqual(waiting, 1)
        store.unread = []                                            // you look at it
        claudeSays("idle"); tick()                                   // Esc on the prompt
        expect("app: finished")
        XCTAssertEqual(waiting, 0)
        XCTAssertEqual(store.unread, [], "you pressed Esc on the prompt yourself: no alert")
        restart(); tick()
        expect("app: finished")
    }

    // You pressed Esc late at night with AgentSignal closed, and open it ten hours later.
    func test_escWhileTheAppWasClosedShowsWhenItHappened() {
        XCTExpectFailure("Known issue 36: An Esc from hours ago says \"finished now\"")
        claude("UserPromptSubmit", ask: "Refactor the parser", minutesAgo: 600)
        claudeSays("idle", secondsFromNow: -590 * 60)                // Esc ten minutes after asking
        restart(); tick()
        expect("app: finished")
        XCTAssertLessThan(card("s1")!.statusSince, Date() - 9 * 3600, "it went idle almost ten hours ago, not just now")
        XCTAssertEqual(store.unread, [], "no alert for something you stopped yourself last night")
    }

    // A second login (CLAUDE_CONFIG_DIR=~/.claude-work): you press Esc during a turn, then on a permission prompt.
    func test_escIsNoticedInASessionWithItsOwnConfigFolder() {
        XCTExpectFailure("Known issue 28: Esc isn't noticed in a login with its own config folder")
        let work = Paths.home + "/.claude-work", file = work + "/sessions/\(getpid()).json"
        func says(_ status: String) {
            TestEnv.write(#"{"pid":\#(getpid()),"sessionId":"w1","status":"\#(status)","statusUpdatedAt":\#((Date().timeIntervalSince1970 + 1) * 1000)}"#, to: file)
        }
        hook(.claude, "UserPromptSubmit", "w1", folder: "/work/app", ask: "Fix the login bug", pid: getpid(), terminal: "Apple_Terminal", configDir: work)
        says("busy"); tick()
        expect("app: working")
        says("idle"); tick()                                         // Esc
        expect("app: finished")
        hook(.claude, "UserPromptSubmit", "w1", folder: "/work/app", ask: "Try again", pid: getpid(), terminal: "Apple_Terminal", configDir: work)
        hook(.claude, "PermissionRequest", "w1", folder: "/work/app", tool: "Bash", input: "npm test", pid: getpid(), terminal: "Apple_Terminal", configDir: work)
        tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        says("idle"); tick()                                         // Esc on the prompt
        expect("app: finished")
        XCTAssertEqual(waiting, 0)
    }

    // Claude runs `cd frontend` during a turn; later you close the terminal and want to resume the session.
    func test_cdDuringATurnKeepsTheFolderTheSessionResumesFrom() {
        XCTExpectFailure("Known issue 19: After the agent runs `cd`, the card's folder, name and Resume are wrong")
        claude("SessionStart", folder: "/work/app", pid: getpid(), more: ["source": "startup"])
        claude("UserPromptSubmit", folder: "/work/app", ask: "Run the frontend tests", pid: getpid()); tick()
        claude("PreToolUse", folder: "/work/app", pid: getpid()); claude("PostToolUse", folder: "/work/app/frontend", pid: getpid())
        claude("Stop", folder: "/work/app/frontend", pid: getpid()); tick()
        expect("app: finished")
        XCTAssertEqual(project(of: "s1"), "app")
        claude("SessionEnd", folder: "/work/app/frontend", pid: getpid()); tick(); restart(); tick()
        expect("app: stopped")
        XCTAssertEqual(card("s1")?.folder, "/work/app", "Resume runs `claude --resume` here; from the subfolder Claude Code can't find the session")
    }

    // You deny a command in the terminal, Claude tries another one, you press Esc on that.
    func test_deniedCommandThenAnotherQuestionThenEsc() {
        claude("UserPromptSubmit", ask: "Clean the build", pid: getpid()); claudeSays("busy"); tick()
        claude("PreToolUse", pid: getpid()); claude("PermissionRequest", tool: "Bash", input: "rm -rf build", pid: getpid()); tick()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        claude("PreToolUse", pid: getpid()); tick()                  // denied: Claude goes on to the next tool
        expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "make clean", pid: getpid()); tick()
        expect("app: needsYou (Allow Bash: make clean?)")
        claude("Notification", pid: getpid(), more: ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"]); tick()
        expect("app: needsYou (Allow Bash: make clean?)")
        claudeSays("idle"); tick()
        expect("app: finished")
        claude("Notification", pid: getpid(), more: ["notification_type": "idle_prompt"]); tick()
        expect("app: finished")
    }

    // MARK: Subagents

    // Two subagents run side by side. One asks for permission; the other keeps reading files.
    func test_aSubagentThatKeepsWorkingDoesNotHideAnothersPermissionPrompt() {
        XCTExpectFailure("Known issue 1: A helper agent's step clears another helper's waiting question")
        claude("UserPromptSubmit", ask: "Review the whole repo", pid: getpid()); claudeSays("busy"); tick()
        claude("PreToolUse", pid: getpid(), more: ["agent_id": "a1"])
        claude("PermissionRequest", tool: "Bash", input: "npm test", pid: getpid(), more: ["agent_id": "a1"]); tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        claude("PreToolUse", pid: getpid(), more: ["agent_id": "a2"])     // the other subagent reads a file
        claude("PostToolUse", pid: getpid(), more: ["agent_id": "a2"]); tick()
        expect("app: needsYou (Allow Bash: npm test?)", because: "the prompt is still on screen, waiting for you")
        XCTAssertEqual(waiting, 1)
        claude("PostToolUse", pid: getpid(), more: ["agent_id": "a1"]); tick()   // you allow it, the command ran
        expect("app: working")
        claude("Stop", pid: getpid()); tick()
        expect("app: finished")
    }

    // The main turn ends while a background subagent still works; it reports back and Claude ends a second turn.
    func test_subagentWorkAfterTheMainTurnShowsWorkingThenFinishedOnce() {
        claude("UserPromptSubmit", ask: "Run the slow tests in the background", pid: getpid()); claudeSays("busy"); tick()
        claude("Stop", pid: getpid()); claudeSays("idle", secondsFromNow: 0); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
        store.unread = []
        Thread.sleep(forTimeInterval: 0.05)
        claude("PreToolUse", pid: getpid()); claude("PostToolUse", pid: getpid()); tick()   // the subagent's tools
        expect("app: working", because: "something is still running in this session")
        claude("Notification", pid: getpid(), more: ["notification_type": "agent_completed"]); tick()
        expect("app: working")
        claude("Stop", pid: getpid()); tick()                        // Claude reads the result and ends its turn
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    // MARK: /clear, /compact

    // You name a card, /clear, work in the new session, /clear twice more without asking anything.
    func test_clearLeavesTheOldCardStoppedAndEmptyOnesHidden() {
        claude("SessionStart", "s1", pid: getpid(), more: ["source": "startup"])
        claude("UserPromptSubmit", "s1", ask: "Fix the login bug", pid: getpid()); claude("Stop", "s1", pid: getpid()); tick()
        var mine = card("s1")!; mine.title = "Login fix"; store.update(mine)
        store.unread = []
        claude("SessionEnd", "s1", pid: getpid()); claude("SessionStart", "s2", pid: getpid(), more: ["source": "clear"])
        claudeSays("idle", "s2"); tick()
        expect("Login fix: stopped", "app: starting")
        XCTAssertEqual(store.unread, [], "/clear is not news")
        claude("UserPromptSubmit", "s2", ask: "Now the signup page", pid: getpid()); claudeSays("busy", "s2", secondsFromNow: 0); tick()
        expect("Login fix: stopped", "app: working")
        claude("Stop", "s2", pid: getpid()); tick()
        claude("SessionEnd", "s2", pid: getpid()); claude("SessionStart", "s3", pid: getpid(), more: ["source": "clear"])
        claude("SessionEnd", "s3", pid: getpid()); claude("SessionStart", "s4", pid: getpid(), more: ["source": "clear"])
        claudeSays("idle", "s4"); tick()
        expect("Login fix: stopped", "app: stopped", "app: starting")
        XCTAssertEqual(card("s3")?.hidden, true, "nothing was asked in it")
        restart(); tick()
        expect("Login fix: stopped", "app: stopped", "app: starting")
        store.remove(card("s1")!); tick(); restart(); tick()
        expect("app: stopped", "app: starting")
    }

    // /clear in a session you had hidden, and the SessionEnd hook never arrived.
    func test_clearWithoutSessionEndKeepsAHiddenCardHidden() {
        claude("UserPromptSubmit", "s1", ask: "Fix the login bug", pid: getpid()); claude("Stop", "s1", pid: getpid()); tick()
        store.setHidden(card("s1")!, true); store.unread = []
        claude("SessionStart", "s2", pid: getpid(), more: ["source": "clear"]); claudeSays("idle", "s2"); tick()
        expect("app: starting")
        XCTAssertEqual(card("s1")?.status, .stopped, "its process runs another session now")
        XCTAssertEqual(card("s1")?.hidden, true)
        XCTAssertEqual(store.unread, [])
        claude("Notification", "s2", pid: getpid(), more: ["notification_type": "idle_prompt"]); tick()
        expect("app: starting")
    }

    // A long turn: permission, auto-compact in the middle, the end, then /compact by hand on a card you hid.
    func test_compactNeverChangesWhatTheCardSays() {
        claude("UserPromptSubmit", ask: "Migrate the database", pid: getpid()); claudeSays("busy"); tick()
        claude("PermissionRequest", tool: "Bash", input: "psql -f up.sql", pid: getpid()); tick()
        claude("SessionStart", pid: getpid(), more: ["source": "compact"]); tick()
        expect("app: needsYou (Allow Bash: psql -f up.sql?)")
        claude("PostToolUse", pid: getpid()); tick()
        let since = card("s1")!.statusSince
        claude("SessionStart", pid: getpid(), more: ["source": "compact"]); tick()
        expect("app: working")
        XCTAssertEqual(card("s1")!.statusSince, since)
        claude("Stop", pid: getpid()); claudeSays("idle"); tick()
        expect("app: finished")
        store.unread = []
        claude("SessionStart", pid: getpid(), more: ["source": "compact"]); claudeSays("idle"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, [])
        store.setHidden(card("s1")!, true)
        claude("SessionStart", pid: getpid(), more: ["source": "compact"]); tick(); restart(); tick()
        expect()
        XCTAssertEqual(card("s1")?.status, .finished)
    }

    // MARK: /resume, --fork-session, closing the terminal

    // Yesterday's session, which you hid after closing its terminal, is resumed today.
    func test_resumingAHiddenSessionFromYesterdayComesBackWhenYouAsk() {
        let old = process()
        claude("UserPromptSubmit", ask: "Fix the login bug", minutesAgo: 1440, pid: old.processIdentifier)
        claude("Stop", minutesAgo: 1430, pid: old.processIdentifier); tick()
        old.terminate(); old.waitUntilExit(); tick()
        expect("app: stopped")
        store.setHidden(card("s1")!, true); store.unread = []
        let today = process()
        claude("SessionStart", pid: today.processIdentifier, more: ["source": "resume"]); tick()
        expect(because: "opening it is not a request yet")
        claudeSays("idle", pid: today.processIdentifier); tick()
        expect()
        XCTAssertEqual(store.unread, [])
        claude("UserPromptSubmit", ask: "One more thing", pid: today.processIdentifier); claudeSays("busy", pid: today.processIdentifier, secondsFromNow: 0); tick()
        expect("app: working")
        claude("Stop", pid: today.processIdentifier); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
        XCTAssertEqual(card("s1")?.lastAsk, "One more thing")
    }

    // A session you removed is resumed: nothing shows until you ask it something, then it is a normal card again.
    func test_resumingARemovedSessionStaysAwayUntilYouAsk() {
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); claude("Stop", pid: getpid()); claude("SessionEnd", pid: getpid()); tick()
        store.remove(card("s1")!)
        claude("SessionStart", pid: getpid(), more: ["source": "resume"]); claudeSays("idle"); tick()
        claude("SessionStart", pid: getpid(), more: ["source": "compact"]); tick(); restart(); tick()
        expect()
        claude("UserPromptSubmit", ask: "Add a test", pid: getpid()); claudeSays("busy", secondsFromNow: 0); tick()
        expect("app: working")
        claude("PermissionRequest", tool: "Write", input: "/work/app/test.js", pid: getpid()); tick()
        expect("app: needsYou (Allow Write: /work/app/test.js?)")
        claude("PostToolUse", pid: getpid()); claude("Stop", pid: getpid()); tick()
        expect("app: finished")
        XCTAssertEqual(store.data.sessions.count, 1)
        XCTAssertFalse(store.wasRemoved("s1"))
    }

    // In one terminal: /resume to an older session, work there, /resume back.
    func test_switchingSessionsWithResumeInOneTerminal() {
        claude("UserPromptSubmit", "old", ask: "Fix the login bug", pid: getpid())
        claude("Stop", "old", pid: getpid()); claude("SessionEnd", "old", pid: getpid())
        claude("SessionStart", "new", pid: getpid(), more: ["source": "startup"])
        claude("UserPromptSubmit", "new", ask: "Write the docs", pid: getpid()); claude("Stop", "new", pid: getpid()); tick()
        var a = card("old")!; a.title = "Login"; store.update(a)
        var b = card("new")!; b.title = "Docs"; store.update(b)
        expect("Login: stopped", "Docs: finished")
        claude("SessionEnd", "new", pid: getpid()); claude("SessionStart", "old", pid: getpid(), more: ["source": "resume"])
        claudeSays("idle", "old"); tick()
        expect("Login: finished", "Docs: stopped", because: "the resumed session is idle, the other one is closed")
        claude("UserPromptSubmit", "old", ask: "And the logout bug", pid: getpid()); claudeSays("busy", "old", secondsFromNow: 0); tick()
        expect("Login: working", "Docs: stopped")
        claude("Stop", "old", pid: getpid()); tick()
        claude("SessionEnd", "old", pid: getpid()); claude("SessionStart", "new", pid: getpid(), more: ["source": "resume"])
        claudeSays("idle", "new"); tick()
        expect("Login: stopped", "Docs: finished")
        XCTAssertEqual(store.data.sessions.count, 2)
    }

    // `claude --resume s1 --fork-session` in a second terminal while the first is still open.
    func test_aForkIsItsOwnCardAndLeavesTheOriginalAlone() {
        let first = process(), second = process()
        claude("UserPromptSubmit", "s1", ask: "Fix the login bug", pid: first.processIdentifier)
        claude("Stop", "s1", pid: first.processIdentifier); claudeSays("idle", "s1", pid: first.processIdentifier); tick()
        store.unread = []
        claude("SessionStart", "fork", pid: second.processIdentifier, more: ["source": "resume"]); claudeSays("idle", "fork", pid: second.processIdentifier); tick()
        expect("app: finished", "app: starting")
        claude("UserPromptSubmit", "fork", ask: "Try it another way", pid: second.processIdentifier)
        claudeSays("busy", "fork", pid: second.processIdentifier, secondsFromNow: 0); tick()
        expect("app: finished", "app: working")
        XCTAssertEqual(card("s1")?.status, .finished)
        claude("Stop", "fork", pid: second.processIdentifier); claude("SessionEnd", "fork", pid: second.processIdentifier)
        second.terminate(); second.waitUntilExit(); tick()
        expect("app: finished", "app: stopped")
        XCTAssertEqual(card("s1")?.status, .finished)
        XCTAssertEqual(store.unread, ["fork"])
        restart(); tick()
        expect("app: finished", "app: stopped")
    }

    // You close the terminal window in the middle of a turn, AgentSignal restarts, and you `claude --continue`.
    func test_closingTheTerminalStopsTheCardAndContinueRevivesIt() {
        let first = process()
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: first.processIdentifier); tick()
        var mine = card("s1")!; mine.title = "Login fix"; store.update(mine)
        first.terminate(); first.waitUntilExit(); tick()
        expect("Login fix: stopped")
        XCTAssertEqual(store.unread, ["s1"])
        store.unread = []
        restart(); tick()
        expect("Login fix: stopped")
        let second = process()
        claude("SessionStart", pid: second.processIdentifier, more: ["source": "resume"]); tick()
        expect("Login fix: starting")
        claudeSays("idle", pid: second.processIdentifier, more: #","name":"Fix login redirect","nameSource":"auto""#); tick()
        expect("Login fix: finished", because: "it is idle, and your name for it stays")
        XCTAssertEqual(store.unread, [])
        claude("UserPromptSubmit", ask: "Go on", pid: second.processIdentifier); claudeSays("busy", pid: second.processIdentifier, secondsFromNow: 0); tick()
        expect("Login fix: working")
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    // MARK: Two sessions in one folder, background

    // Two terminals in one folder. One waits for permission, the other finishes; then the waiting one's terminal is closed.
    func test_twoSessionsInOneFolderKeepTheirOwnStatus() {
        let one = process(), two = process()
        claude("UserPromptSubmit", "s1", ask: "Fix the login bug", pid: one.processIdentifier)
        claude("UserPromptSubmit", "s2", ask: "Write the docs", pid: two.processIdentifier)
        claudeSays("busy", "s1", pid: one.processIdentifier); claudeSays("busy", "s2", pid: two.processIdentifier); tick()
        expect("app: working", "app: working")
        claude("PermissionRequest", "s1", tool: "Bash", input: "npm test", pid: one.processIdentifier)
        claude("Stop", "s2", pid: two.processIdentifier); claudeSays("idle", "s2", pid: two.processIdentifier); tick()
        expect("app: needsYou (Allow Bash: npm test?)", "app: finished")
        XCTAssertEqual(waiting, 1)
        XCTAssertEqual(store.unread, ["s1", "s2"])
        XCTAssertEqual(store.data.projects.count, 1)
        store.unread = []
        one.terminate(); one.waitUntilExit(); tick()
        XCTAssertEqual(card("s1")?.status, .stopped)
        XCTAssertEqual(card("s2")?.status, .finished)
        XCTAssertEqual(waiting, 0)
        XCTAssertEqual(store.unread, [], "you closed it yourself")
    }

    // A working session is sent to the background: it carries on as a job with its own session.
    func test_aSessionSentToTheBackgroundBecomesOneCard() {
        let front = process(), job = process()
        claude("UserPromptSubmit", "s1", ask: "Run the long migration", pid: front.processIdentifier)
        claudeSays("busy", "s1", pid: front.processIdentifier, more: #","parkedJobId":"job1abcd""#); tick()
        expect("app: working", because: "the job hasn't reported yet: the card is not lost")
        claude("PreToolUse", "job1abcd-77", pid: job.processIdentifier); tick()
        expect("app: working")
        XCTAssertEqual(card("s1")?.hidden, true, "the job's card stands for it")
        XCTAssertEqual(store.unread, [], "nothing stopped for real")
        claude("Stop", "job1abcd-77", pid: job.processIdentifier); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["job1abcd-77"])
        restart(); tick()
        expect("app: finished")
    }

    // MARK: Rate limit

    // A turn fails on the rate limit, you snooze it, Claude Code resumes by itself, and it fails once more.
    func test_rateLimitNeedsYouUntilItResumesByItself() {
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); claudeSays("busy"); tick()
        claude("StopFailure", pid: getpid(), more: ["last_assistant_message": "You've hit your limit"]); claudeSays("idle"); tick()
        expect("app: needsYou (You've hit your limit)")
        XCTAssertEqual(waiting, 1)
        store.snooze(Store.snoozeKey(card("s1")!), until: Date() + 3600)
        claude("Notification", pid: getpid(), more: ["notification_type": "idle_prompt"]); tick()
        expect("app: needsYou (You've hit your limit)")
        XCTAssertEqual(waiting, 0)
        store.unread = []
        Thread.sleep(forTimeInterval: 1.1)
        claude("Notification", pid: getpid(), more: ["notification_type": "quota_auto_resume_fired"]); claudeSays("busy", secondsFromNow: 0); tick()
        expect("app: working")
        claude("PreToolUse", pid: getpid()); claude("PostToolUse", pid: getpid()); tick()
        Thread.sleep(forTimeInterval: 1.1)
        claude("StopFailure", pid: getpid(), more: ["last_assistant_message": "You've hit your limit"]); claudeSays("idle"); tick()
        expect("app: needsYou (You've hit your limit)")
        XCTAssertEqual(waiting, 1, "a new failure is not the one you snoozed")
        XCTAssertEqual(store.unread, ["s1"])
        claude("Notification", pid: getpid(), more: ["notification_type": "quota_auto_resume_fired"]); claudeSays("busy", secondsFromNow: 0); tick()
        claude("Stop", pid: getpid()); claudeSays("idle"); tick()
        expect("app: finished")
        restart(); tick()
        expect("app: finished")
    }

    // You hide a busy card, its turn fails on the rate limit, and later resumes by itself.
    func test_aHiddenCardThatHitsTheRateLimitComesBack() {
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); claudeSays("busy"); tick()
        store.setHidden(card("s1")!, true)
        claude("PreToolUse", pid: getpid()); tick()
        expect()
        claude("StopFailure", pid: getpid()); claudeSays("idle"); tick()
        expect("app: needsYou (Stopped on an error)")
        XCTAssertEqual(store.unread, ["s1"])
        claude("Notification", pid: getpid(), more: ["notification_type": "quota_auto_resume_fired"]); claudeSays("busy", secondsFromNow: 0); tick()
        expect("app: working")
        claude("Stop", pid: getpid()); tick()
        expect("app: finished")
    }

    // MARK: Plan approval and questions (through the real hook helper)

    // MARK: Answering from the popover

    // Allow from the popover, a second prompt that nobody answers before the hook gives up, then the terminal.
    func test_allowFromThePopoverThenAPromptThatTimesOut() {
        let d1 = UUID().uuidString, d2 = UUID().uuidString
        claude("UserPromptSubmit", ask: "Deploy", pid: getpid()); claudeSays("busy")
        claude("PermissionRequest", tool: "Bash", input: "make build", pid: getpid(), decision: d1); tick()
        expect("app: needsYou (Allow Bash: make build?)")
        store.answer(card("s1")!, allow: true)
        expect("app: working")
        XCTAssertEqual(try? String(contentsOf: Paths.decisions.appendingPathComponent(d1)), "allow")
        store.answer(card("s1")!, allow: true)                       // a second click does nothing more
        claude("PermissionResolved", pid: getpid(), decision: d1); claude("PostToolUse", pid: getpid()); tick()
        expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "make deploy", pid: getpid(), decision: d2); tick(); restart(); tick()
        expect("app: needsYou (Allow Bash: make deploy?)")
        XCTAssertEqual(card("s1")?.pendingDecisionID, d2)
        claude("PermissionResolved", pid: getpid(), decision: d2); tick()     // the hook gave up waiting
        expect("app: needsYou (Allow Bash: make deploy?)", because: "the terminal still asks")
        XCTAssertNil(card("s1")?.pendingDecisionID, "no buttons that can't answer anymore")
        store.answer(card("s1")!, allow: false)
        expect("app: needsYou (Allow Bash: make deploy?)")
        claude("PostToolUse", pid: getpid()); claude("Stop", pid: getpid()); tick()
        expect("app: finished")
    }

    // Deny from the popover; Claude takes another route and ends the turn.
    func test_denyFromThePopoverThenClaudeCarriesOn() {
        let d1 = UUID().uuidString
        claude("UserPromptSubmit", ask: "Clean up", pid: getpid()); claudeSays("busy")
        claude("PermissionRequest", tool: "Bash", input: "rm -rf build", pid: getpid(), decision: d1); tick()
        store.unread = []
        store.answer(card("s1")!, allow: false)
        XCTAssertEqual(waiting, 0)
        XCTAssertEqual(store.unread, [])
        claude("PermissionResolved", pid: getpid(), decision: d1); claude("PreToolUse", pid: getpid()); tick()
        expect("app: working", because: "Claude was told no and tries something else")
        claude("PostToolUse", pid: getpid()); claude("Stop", pid: getpid()); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
    }

    // MARK: Days later

    // A tmux session asks for permission on Friday; you snooze it until tomorrow and come back on Monday.
    func test_tmuxSessionStillNeedsYouAfterThreeDays() {
        claude("UserPromptSubmit", ask: "Upgrade the dependencies"); claudeSays("busy", secondsFromNow: 0)
        claude("PermissionRequest", tool: "Bash", input: "npm update"); tick()
        store.snooze(Store.snoozeKey(card("s1")!), until: Date() + 20 * 3600)
        XCTAssertEqual(waiting, 0)
        letTimePass(hours: 72); tick(); restart(); tick()
        expect("app: needsYou (Allow Bash: npm update?)")
        XCTAssertEqual(waiting, 1, "the snooze ran out on Saturday")
        XCTAssertEqual(stoppedLine, [], "nothing stopped")
        XCTAssertGreaterThan(Date().timeIntervalSince(card("s1")!.statusSince), 71 * 3600)
        claude("PostToolUse"); tick()
        expect("app: working")
        claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
    }

    // A card left by /clear is offered after two days; you hide it, resume it, close it, and two more days pass.
    func test_stoppedReminderComesBackForACardYouUsedAgain() {
        claude("UserPromptSubmit", "s1", ask: "Fix the login bug"); claude("Stop", "s1")
        claude("SessionEnd", "s1"); claude("SessionStart", "s2", more: ["source": "clear"]); tick()
        expect("app: stopped", "app: starting")
        letTimePass(hours: 72); tick()
        XCTAssertEqual(stoppedLine, ["1 session stopped for 2+ days"])
        store.hideLongStopped(); tick(); restart(); tick()
        expect("app: starting")
        XCTAssertEqual(stoppedLine, [])
        claude("SessionEnd", "s2"); claude("SessionStart", "s1", more: ["source": "resume"])
        claude("UserPromptSubmit", "s1", ask: "One more thing"); claude("Stop", "s1"); tick()
        expect("app: finished")
        claude("SessionEnd", "s1"); tick()
        expect("app: stopped")
        XCTAssertEqual(stoppedLine, [], "it only just stopped")
        letTimePass(hours: 72); tick()
        XCTAssertEqual(stoppedLine, ["1 session stopped for 2+ days"])
    }

    // MARK: Removed cards

    // The app was closed overnight: a finished turn, a new request and a permission prompt are all waiting in the queue.
    func test_eventsFromWhileTheAppWasClosedGiveTheRightCardAndTimes() {
        claude("UserPromptSubmit", ask: "Fix the login bug", minutesAgo: 900); claude("Stop", minutesAgo: 890)
        claude("UserPromptSubmit", ask: "Add a test", minutesAgo: 5)
        claude("PermissionRequest", tool: "Bash", input: "npm test", minutesAgo: 4)
        claudeSays("busy", secondsFromNow: -300)
        restart(); tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        XCTAssertEqual(waiting, 1)
        XCTAssertEqual(card("s1")?.lastAsk, "Add a test")
        XCTAssertEqual(Date().timeIntervalSince(card("s1")!.statusSince), 240, accuracy: 5)
        XCTAssertEqual(Date().timeIntervalSince(card("s1")!.started), 900 * 60, accuracy: 5)
        claude("PostToolUse"); claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
    }

    // You remove a card in the middle of a turn, and then Claude asks for permission.
    func test_aRemovedCardThatAsksForPermissionComesBack() {
        XCTExpectFailure("Known issue 75: A removed card stays away when its session asks for permission")
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); claudeSays("busy"); tick()
        store.remove(card("s1")!)
        claude("PreToolUse", pid: getpid()); claude("PostToolUse", pid: getpid()); tick()
        expect(because: "the rest of the turn doesn't bring it back")
        claude("PermissionRequest", tool: "Bash", input: "git push", pid: getpid()); tick()
        expect("app: needsYou (Allow Bash: git push?)", because: "Claude is waiting for you and nothing else says so")
        XCTAssertEqual(waiting, 1)
    }
}
