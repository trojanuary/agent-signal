import XCTest
@testable import AgentSignal

/// Stories about order and disagreement. Each hook is its own process, so lines land out of order, late or
/// twice; and one session is described by several sources at once (hooks, Claude Code's own file, the Claude
/// app's record, the cloud list, opencode's database and plugin, Codex's database). Whatever the order, the
/// cards should end up the same and true.
@MainActor
final class InterleaveTests: ReplayTestCase {
    var claudeHome: String { Paths.home + "/.claude" }
    var gemini: String { Paths.home + "/.gemini" }

    // MARK: Lines out of order, late or twice

    // Claude runs two tools at once (two sub-agents). One asks permission; the other finishes while that prompt is still open.
    func test_aParallelToolFinishingKeepsThePermissionPromptUp() {
        XCTExpectFailure("Known issue 1: A helper agent's step clears another helper's waiting question")
        let prompt = UUID().uuidString
        claude("UserPromptSubmit", ask: "Tidy the repo", pid: getpid()); tick()
        expect("app: working")
        claude("PreToolUse"); claude("PreToolUse")
        claude("PermissionRequest", tool: "Bash", input: "rm -rf build", decision: prompt); tick()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        claude("PostToolUse"); tick()   // the other tool, a file read, is done
        expect("app: needsYou (Allow Bash: rm -rf build?)", because: "Claude still waits for your answer")
        XCTAssertEqual(card("s1")?.pendingDecisionID, prompt, "and the Allow and Deny buttons still answer it")
        claude("Notification", more: ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"]); tick()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        store.answer(card("s1")!, allow: true)
        expect("app: working")
        claude("PermissionResolved", decision: prompt); claude("PostToolUse"); tick()
        expect("app: working")
        claude("Stop"); tick()
        expect("app: finished")
    }

    // One turn, its lines landing in different orders. The time on each line says what really happened last: Stop.
    func test_aTurnReadsTheSameWhateverOrderItsLinesLandIn() {
        XCTExpectFailure("Known issue 59: Events that arrive out of order leave a finished card Working")
        let turn: [(name: String, secondsAgo: Double)] = [("SessionStart", 50), ("UserPromptSubmit", 40), ("PreToolUse", 30), ("PostToolUse", 20), ("Stop", 10)]
        for (n, order) in [[0, 1, 2, 3, 4], [1, 0, 2, 3, 4], [0, 1, 3, 2, 4], [0, 1, 2, 4, 3], [0, 2, 3, 4, 1]].enumerated() {
            for i in order { claude(turn[i].name, "s\(n)", folder: "/work/p\(n)", minutesAgo: turn[i].secondsAgo / 60) }
            tick()
            XCTAssertEqual(card("s\(n)")?.status, .finished, "lines landed in the order \(order.map { turn[$0].name })")
            XCTAssertEqual(card("s\(n)")?.statusSince.timeIntervalSinceNow ?? 0, -10, accuracy: 3, "finished 10 seconds ago")
        }
    }

    // Codex: you press Esc while a command runs. The command's "done" line was written first but lands after the Interrupt.
    func test_aLineFromBeforeTheInterruptDoesNotPutCodexBackToWorking() {
        XCTExpectFailure("Known issue 59: Events that arrive out of order leave a finished card Working")
        codex("UserPromptSubmit", ask: "Run the tests", minutesAgo: 1)
        codex("PreToolUse", minutesAgo: 0.9); tick()
        expect("app: working")
        codex("Interrupt", minutesAgo: 0.1); tick()
        expect("app: finished")
        codex("PostToolUse", minutesAgo: 0.2); tick()
        expect("app: finished", because: "that line is older than the Interrupt")
        tick(); restart(); tick()
        expect("app: finished")
    }

    // You quit Claude in the middle of a turn: Stop and SessionEnd are written by two helpers and land in either order.
    func test_quittingMidTurnEndsStoppedInEitherOrder() {
        for (n, endLandsFirst) in [false, true].enumerated() {
            let agent = process(), id = "q\(n)", folder = "/work/q\(n)"
            claude("UserPromptSubmit", id, folder: folder, ask: "Go", pid: agent.processIdentifier); tick()
            XCTAssertEqual(card(id)?.status, .working)
            agent.terminate(); agent.waitUntilExit()
            for name in endLandsFirst ? ["SessionEnd", "Stop"] : ["Stop", "SessionEnd"] { claude(name, id, folder: folder, pid: agent.processIdentifier) }
            tick()
            XCTAssertEqual(card(id)?.status, .stopped)
            XCTAssertNil(card(id)?.hidden, "it did work, so it stays in the list")
            restart(); tick()
            XCTAssertEqual(card(id)?.status, .stopped)
        }
        XCTAssertEqual(store.sessions.count, 2)
    }

    // You answer a prompt in the terminal; its helper keeps waiting and only gives up after the next prompt is already up.
    func test_aSlowHelperFromTheLastPromptDoesNotTakeTheNextPromptsButtons() {
        let first = UUID().uuidString, second = UUID().uuidString
        claude("UserPromptSubmit", ask: "Deploy", pid: getpid())
        claude("PermissionRequest", tool: "Bash", input: "npm test", decision: first); tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        claude("PostToolUse"); tick()   // allowed in the terminal
        expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "git push", decision: second); tick()
        expect("app: needsYou (Allow Bash: git push?)")
        claude("PermissionResolved", decision: first); tick()   // the first helper gives up
        expect("app: needsYou (Allow Bash: git push?)")
        XCTAssertEqual(card("s1")?.pendingDecisionID, second)
        restart(); tick()
        expect("app: needsYou (Allow Bash: git push?)")
        store.answer(card("s1")!, allow: true)
        expect("app: working")
        XCTAssertEqual(try? String(contentsOf: Paths.decisions.appendingPathComponent(second)), "allow")
        XCTAssertNil(try? String(contentsOf: Paths.decisions.appendingPathComponent(first)))
        claude("PermissionResolved", decision: second); claude("PostToolUse"); tick()
        expect("app: working")
        claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
    }

    // The hooks are installed twice (your settings and a project's), so every line arrives twice.
    func test_everyLineTwiceChangesNothing() {
        for _ in 1...2 { claude("SessionStart", pid: getpid()) }; tick()
        expect("app: starting")
        for _ in 1...2 { claude("UserPromptSubmit", ask: "Fix the login bug") }; tick()
        expect("app: working")
        for _ in 1...2 { claude("PermissionRequest", tool: "Bash", input: "npm test") }; tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        for _ in 1...2 { claude("PostToolUse") }; tick()
        expect("app: working")
        for _ in 1...2 { claude("Stop") }; tick()
        expect("app: finished")
        XCTAssertEqual(store.data.projects.count, 1)
        XCTAssertEqual(store.data.accounts.count, 1)
        store.remove(card("s1")!)
        for _ in 1...2 { claude("Stop") }; tick()
        expect()
        restart(); tick()
        expect()
        for _ in 1...2 { claude("UserPromptSubmit", ask: "One more thing") }; tick()
        expect("app: working")
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    // AgentSignal is closed for three hours. Claude asks, is answered in the terminal, finishes and is quit; Codex asks and still waits.
    func test_whatHappenedWhileTheAppWasClosedReadsTrueHoursLater() {
        claude("UserPromptSubmit", "a", folder: "/work/a", ask: "Refactor", minutesAgo: 200)
        codex("UserPromptSubmit", "b", folder: "/work/b", ask: "Write docs", minutesAgo: 200); tick()
        expect("a: working", "b: working")
        claude("PermissionRequest", "a", folder: "/work/a", tool: "Bash", input: "make", minutesAgo: 180)
        claude("PostToolUse", "a", folder: "/work/a", minutesAgo: 179)
        claude("Stop", "a", folder: "/work/a", minutesAgo: 170)
        claude("SessionEnd", "a", folder: "/work/a", minutesAgo: 169)
        codex("PermissionRequest", "b", folder: "/work/b", tool: "shell", input: "rm x", minutesAgo: 120)
        restart()
        expect("a: stopped", "b: needsYou (Allow shell: rm x?)")
        XCTAssertEqual(store.unread, [], "nothing pops up for what is hours old")
        XCTAssertEqual(card("a")?.statusSince.timeIntervalSinceNow ?? 0, -169 * 60, accuracy: 60)
        XCTAssertEqual(card("b")?.statusSince.timeIntervalSinceNow ?? 0, -120 * 60, accuracy: 60)
        XCTAssertEqual(store.menuBarCount(), store.attention.count + 1, "but the menu bar counts the one that waits")
        tick(); tick()
        expect("a: stopped", "b: needsYou (Allow shell: rm x?)")
        codex("PostToolUse", "b", folder: "/work/b"); codex("Stop", "b", folder: "/work/b"); tick()
        expect("a: stopped", "b: finished")
        XCTAssertEqual(store.unread, ["b"])
    }

    // You press Esc mid-turn: no hook, Claude Code's file says idle. A tool line from just before lands afterwards.
    func test_escThenALineFromBeforeItIsOneFinishedAndOneAlert() {
        XCTExpectFailure("Known issue 59: Events that arrive out of order leave a finished card Working")
        claude("UserPromptSubmit", ask: "Long job", minutesAgo: 1)
        claude("PreToolUse", minutesAgo: 0.5); claudeSays("busy", secondsFromNow: -30); tick()
        expect("app: working")
        claudeSays("idle", secondsFromNow: -5); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
        store.unread = []   // you looked at it
        claude("PostToolUse", minutesAgo: 0.2); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, [], "one turn, one alert")
    }

    // A permission prompt you hid: Claude Code repeats it a few seconds later, and the helper gives up waiting.
    func test_hiddenQuestionStaysHiddenWhenItIsOnlyRepeated() {
        let prompt = UUID().uuidString
        claude("UserPromptSubmit", ask: "Clean up", pid: getpid())
        claude("PermissionRequest", tool: "Bash", input: "rm -rf dist", decision: prompt); tick()
        expect("app: needsYou (Allow Bash: rm -rf dist?)")
        store.setHidden(card("s1")!, true)
        expect()
        claude("Notification", more: ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"]); tick()
        expect()
        claude("PermissionResolved", decision: prompt); tick()
        expect()
        restart(); tick()
        expect()
        XCTAssertEqual(card("s1")?.status, .needsYou)
        claude("PostToolUse"); claude("Stop"); tick()   // answered in the terminal, and the turn ends
        expect()
        XCTAssertEqual(card("s1")?.status, .finished)
        claude("UserPromptSubmit", ask: "Now push"); claude("PermissionRequest", tool: "Bash", input: "git push"); tick()
        expect("app: needsYou (Allow Bash: git push?)")
    }

    // Claude, Codex and Antigravity work in one folder; their lines are mixed in one file.
    func test_threeAgentsInOneFolderInterleavedKeepTheirOwnStatus() {
        func agy(_ name: String) { hook(.agy, name, "g", folder: "/work/app", configDir: gemini) }
        claude("UserPromptSubmit", "c", ask: "Backend"); codex("UserPromptSubmit", "x", ask: "Frontend"); agy("PreInvocation"); tick()
        expect("app: working", "app: working", "app: working")
        XCTAssertEqual(store.data.projects.count, 1)
        codex("PermissionRequest", "x", tool: "shell", input: "npm i"); claude("PreToolUse", "c"); agy("PreToolUse")
        claude("PostToolUse", "c"); agy("PostToolUse"); tick()
        XCTAssertEqual([card("c")?.status, card("x")?.status, card("g")?.status], [.working, .needsYou, .working])
        XCTAssertEqual(store.unread, ["x"])
        agy("PostInvocation"); claude("PermissionRequest", "c", tool: "Edit", input: "main.swift"); codex("PostToolUse", "x"); agy("Stop"); tick()
        XCTAssertEqual([card("c")?.status, card("x")?.status, card("g")?.status], [.needsYou, .working, .finished])
        restart(); tick()
        XCTAssertEqual([card("c")?.status, card("x")?.status, card("g")?.status], [.needsYou, .working, .finished])
        codex("Interrupt", "x"); claude("PostToolUse", "c"); claude("Stop", "c"); codex("SessionEnd", "x"); tick()
        XCTAssertEqual([card("c")?.status, card("x")?.status, card("g")?.status], [.finished, .stopped, .finished])
        XCTAssertEqual(Set(store.data.sessions.map(\.agent)), [.claude, .codex, .agy])
        XCTAssertEqual(store.data.sessions.count, 3)
    }

    // Antigravity and opencode report every step of a turn like a new request. You remove one card and hide the other
    // mid-turn, then AgentSignal restarts (an update) while those turns still run.
    func test_cardsPutAwayMidTurnStayAwayWhenTheAppRestartsDuringThatTurn() {
        XCTExpectFailure("Known issue 15: A card put away in the middle of a turn returns after AgentSignal restarts")
        func agy(_ name: String) { hook(.agy, name, "g", folder: "/work/gem", configDir: gemini) }
        func oc(_ name: String) { hook(.opencode, name, "o", folder: "/work/oc", configDir: OpenCode.configDir) }
        agy("PreInvocation"); oc("UserPromptSubmit"); tick()
        expect("gem: working", "oc: working")
        store.remove(card("g")!); store.setHidden(card("o")!, true)
        agy("PreInvocation"); oc("UserPromptSubmit"); tick()
        expect()
        restart()
        agy("PreInvocation"); oc("UserPromptSubmit"); tick()
        expect(because: "still the turns they were put away in")
        agy("Stop"); oc("Stop"); tick()
        expect()
        agy("PreInvocation"); oc("UserPromptSubmit"); tick()
        expect("gem: working", "oc: working", because: "your next requests")
    }

    // MARK: Claude Code's own file, the Claude app's record and the cloud list

    // /clear ends one session and starts another in the same process. The two lines land in either order.
    func test_clearLeavesTheOldCardStoppedAndTheNewOneLiveInEitherOrder() {
        for (n, startLandsFirst) in [false, true].enumerated() {
            let agent = process(), pid = agent.processIdentifier, old = "old\(n)", new = "new\(n)", folder = "/work/c\(n)"
            claude("UserPromptSubmit", old, folder: folder, ask: "First", pid: pid); claude("Stop", old, folder: folder, pid: pid)
            claudeSays("idle", old, pid: pid); tick()
            XCTAssertEqual(card(old)?.status, .finished)
            if startLandsFirst { claude("SessionStart", new, folder: folder, pid: pid, more: ["source": "clear"]) }
            claude("SessionEnd", old, folder: folder, pid: pid)
            if !startLandsFirst { claude("SessionStart", new, folder: folder, pid: pid, more: ["source": "clear"]) }
            claudeSays("idle", new, pid: pid); tick(); tick()
            XCTAssertEqual(card(old)?.status, .stopped)
            XCTAssertEqual(card(new)?.status, .starting)
            XCTAssertNil(card(new)?.hidden)
            claude("UserPromptSubmit", new, folder: folder, ask: "Second", pid: pid); claudeSays("busy", new, pid: pid); tick()
            XCTAssertEqual(card(old)?.status, .stopped)
            XCTAssertEqual(card(new)?.status, .working)
        }
    }

    // After /clear, Claude Code's own file still names the old session for a moment.
    func test_aSessionFileOneStepBehindDoesNotStopTheSessionThatJustStarted() {
        XCTExpectFailure("Known issue 59: Events that arrive out of order leave a finished card Working")
        let agent = process(), pid = agent.processIdentifier
        claude("UserPromptSubmit", "old", ask: "First", pid: pid); claude("Stop", "old", pid: pid); claudeSays("idle", "old", pid: pid, secondsFromNow: 0); tick()
        expect("app: finished")
        claude("SessionEnd", "old", pid: pid); claude("SessionStart", "new", pid: pid, more: ["source": "clear"]); tick()   // the file still says "old"
        XCTAssertEqual(card("new")?.status, .starting)
        claudeSays("idle", "new", pid: pid); tick(); tick()
        XCTAssertEqual(card("old")?.status, .stopped)
        XCTAssertEqual(card("new")?.status, .starting, "it is the session you are looking at")
        XCTAssertNil(card("new")?.hidden)
    }

    // A Code tab session in the Claude app sends hook events and has the app's record. They arrive in any order.
    func test_claudeAppSessionIsOneCardWhicheverSourceComesFirst() {
        let app = "com.anthropic.claudefordesktop"
        for (n, first) in ["hooks", "record", "record without its Claude Code id"].enumerated() {
            let id = "k\(n)", folder = "/work/k\(n)"
            if first == "hooks" { claude("UserPromptSubmit", id, folder: folder, ask: "Fix login", pid: getpid(), app: app); tick() }
            if first == "record" { claudeApp(id, title: "Fix the login bug", folder: folder); tick() }
            if n == 2 {   // the app writes its record before it knows the Claude Code session id
                TestEnv.write(#"{"sessionId":"local_\#(id)","cwd":"\#(folder)","title":"","lastActivityAt":\#(Date().timeIntervalSince1970 * 1000)}"#,
                              to: ClaudeApp.codeFolder + "/a/o/local_\(id).json")
                tick()
            }
            claude("UserPromptSubmit", id, folder: folder, ask: "Fix login", pid: getpid(), app: app)
            claudeApp(id, title: "Fix the login bug", folder: folder); tick(); tick()
            let mine = { self.store.data.sessions.filter { $0.folder == folder }.map { "\($0.title): \($0.status.rawValue)" } }
            XCTAssertEqual(mine(), ["Fix the login bug: working"], "\(first) first")
            claude("Stop", id, folder: folder, pid: getpid(), app: app); tick()
            claudeApp(id, title: "Fix the login bug", folder: folder, more: turnSummary("completed", "Login fixed")); tick()
            XCTAssertEqual(mine(), ["Fix the login bug: finished"], "\(first) first")
            XCTAssertEqual(card(id)?.lastReport, "Login fixed")
            claude("SessionEnd", id, folder: folder, pid: getpid(), app: app); tick()
            claudeApp(id, title: "Fix the login bug", folder: folder, more: turnSummary("completed", "Login fixed")); tick()
            XCTAssertEqual(mine(), ["Fix the login bug: stopped"], "\(first) first")
        }
        restart(); tick()
        expect("Fix the login bug: stopped", "Fix the login bug: stopped", "Fix the login bug: stopped")
    }

    // A terminal session with Remote Control on is also in the cloud list. The list and Claude Code's own file arrive in either order.
    func test_remoteControlCopyIsOneCardWhicheverArrivesFirst() {
        var copy = cloud("cse_abc", .working, title: "Fix login"); copy.remoteControl = true
        claude("UserPromptSubmit", ask: "Fix login", pid: getpid()); tick()
        store.syncCloud([copy], agent: .claude, home: claudeHome)   // the list first: nothing says yet that it is the same session
        claudeSays("busy", more: #","bridgeSessionId":"session_abc""#); tick()
        expect("app: working")
        store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect("app: working")
        store.setHidden(card("s1")!, true)
        store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect()
        claude("Stop"); claudeSays("idle", more: #","bridgeSessionId":"session_abc""#); tick()
        copy.status = .finished
        store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect()
        restart(); store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect()
        claude("UserPromptSubmit", ask: "And logout"); claudeSays("busy", more: #","bridgeSessionId":"session_abc""#); tick()
        copy.status = .working
        store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect("app: working")
    }

    // MARK: opencode: its database and its plugin

    // A new turn starts in opencode: its plugin says so at once, the database a moment later.
    func test_opencodeDatabaseFromBeforeTheNewTurnDoesNotEndIt() {
        XCTExpectFailure("Known issue 46: A locked, rebuilt or slightly late opencode database stops working cards")
        func oc(_ name: String) { hook(.opencode, name, "ses_1", folder: "/work/app", configDir: OpenCode.configDir) }
        opencode([("ses_1", "/work/app", false, 5)]); tick()
        expect("ses_1: finished")
        store.unread = []   // you looked at it
        oc("UserPromptSubmit"); tick()   // the database row is still the one from 5 minutes ago
        expect("ses_1: working")
        XCTAssertEqual(store.unread, [], "nothing finished")
        opencode([("ses_1", "/work/app", true, 0)]); tick()
        expect("ses_1: working")
        oc("Stop"); opencode([("ses_1", "/work/app", false, 0)]); tick()
        expect("ses_1: finished")
        XCTAssertEqual(store.unread, ["ses_1"])
    }

    // opencode asks permission (only its plugin knows); its database keeps saying busy. You answer, the turn ends, hours pass.
    func test_opencodeQuestionStaysUpThroughDatabaseSyncsUntilYouAnswer() {
        func oc(_ name: String, tool: String? = nil) { hook(.opencode, name, "ses_1", folder: "/work/app", tool: tool, configDir: OpenCode.configDir) }
        opencode([("ses_1", "/work/app", true, 0)]); tick()
        expect("ses_1: working")
        oc("PermissionRequest", tool: "bash"); tick()
        expect("ses_1: needsYou (Allow bash?)")
        tick(); tick(); restart(); tick()
        expect("ses_1: needsYou (Allow bash?)")
        opencode([("ses_1", "/work/app", true, 0)]); tick()   // the row is touched while it waits
        expect("ses_1: needsYou (Allow bash?)")
        oc("PostToolUse"); tick()   // permission.replied
        expect("ses_1: working")
        oc("Stop"); opencode([("ses_1", "/work/app", false, 0)]); tick()
        expect("ses_1: finished")
        letTimePass(hours: 3); opencode([("ses_1", "/work/app", false, 180)]); tick()
        expect("ses_1: stopped")
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    // MARK: Codex: its hooks and the app's database

    // The Codex app lists a new chat in its database a moment after the chat's first hook runs.
    func test_codexChatJoinsItsProjectEvenWhenTheAppListsItLate() {
        codexChat("early", title: "Pricing page", project: "Website")
        codex("SessionStart", "early", folder: "/work/site"); codex("UserPromptSubmit", "early", folder: "/work/site", ask: "Prices"); tick()
        expect("Pricing page: working")
        XCTAssertEqual(project(of: "early"), "Website")
        codex("SessionStart", "late", folder: "/work/blog"); tick()
        codexChat("late", title: "Launch post", project: "Marketing")
        codex("UserPromptSubmit", "late", folder: "/work/blog", ask: "Draft it"); tick()
        expect("Pricing page: working", "Launch post: working")
        XCTAssertEqual(project(of: "late"), "Marketing", "the same chat, listed a second later")
        restart(); tick()
        XCTAssertEqual(project(of: "late"), "Marketing")
    }

    // Codex starts a sub-agent thread; its first hook runs before the app's database says it is a helper.
    func test_codexHelperThreadLeavesNoCardWhenItIsListedLate() {
        codex("UserPromptSubmit", "x1", ask: "Review my diff", pid: getpid()); tick()
        expect("app: working")
        codex("SessionStart", "helper", pid: getpid()); tick()
        codexChat("helper", title: "Review diff", source: "subagent")
        codex("PreToolUse", "helper", pid: getpid()); codex("Stop", "helper", pid: getpid()); tick()
        expect("app: working", because: "a helper thread gets no card")
        codex("Stop", "x1", pid: getpid()); tick()
        expect("app: finished")
        restart(); tick()
        expect("app: finished")
    }
}
