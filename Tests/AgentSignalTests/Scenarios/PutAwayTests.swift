import XCTest
@testable import AgentSignal

/// Stories about putting cards away (hide, remove, clear, mark, snooze) and what may bring them back.
@MainActor
final class PutAwayTests: ReplayTestCase {
    let ssh = #","sshConfig":{"name":"hpc","sshHost":"hpc.edu","remoteCwd":"/work/app"}"#

    private func sync(_ sessions: Online.CloudSession...) { store.syncCloud(sessions, agent: .claude, home: Paths.home + "/.claude") }

    // MARK: Terminals

    // Hide mid-turn, the turn ends, it goes idle, the terminal closes, a restart, a day later you resume and ask.
    func test_hiddenClaudeCardStaysAwayThroughEverythingButANewRequest() {
        let agent = process()
        claude("UserPromptSubmit", ask: "Fix login", pid: agent.processIdentifier); tick()
        store.setHidden(card("s1")!, true)
        claude("PreToolUse", tool: "Bash", pid: agent.processIdentifier); tick(); expect()
        claude("Stop", pid: agent.processIdentifier); tick(); expect()
        claude("Notification", more: ["notification_type": "idle_prompt"]); tick(); expect()
        agent.terminate(); agent.waitUntilExit(); tick(); expect()
        restart(); expect()
        letTimePass(hours: 26); tick(); expect()
        claude("SessionStart", pid: getpid(), more: ["source": "resume"]); tick(); expect()
        claude("UserPromptSubmit", ask: "Go on", pid: getpid()); tick()
        expect("app: working")
    }

    // Remove a Codex card on a question, answer it, finish, restart: gone until you ask again.
    func test_removedCodexCardStaysAwayAfterItsQuestionIsAnswered() {
        codex("UserPromptSubmit", ask: "Build"); tick()
        codex("PermissionRequest", tool: "shell", input: "make"); tick()
        store.remove(card("x1")!); expect()
        codex("PostToolUse", tool: "shell"); tick(); expect()
        codex("Stop"); tick(); expect()
        restart(); expect()
        codex("Interrupt"); codex("SessionEnd"); tick(); expect()
        codex("UserPromptSubmit", ask: "Again"); tick()
        expect("app: working")
    }

    // Mark finished on a dead-looking card, the terminal closes, restart, clear: each click holds.
    func test_markedAndClearedCardsStayThatWayAfterRestart() {
        claude("UserPromptSubmit", "a", ask: "One"); codex("UserPromptSubmit", "b", folder: "/work/api", ask: "Two"); tick()
        store.setStatus(card("a")!, .finished); store.setStatus(card("b")!, .stopped)
        restart(); tick()
        expect("app: finished", "api: stopped")
        store.hideStopped(); expect("app: finished")
        codex("SessionEnd", "b", folder: "/work/api"); tick(); expect("app: finished")
        letTimePass(hours: 50); restart(); tick(); expect("app: finished")
        XCTAssertTrue(store.longStopped.isEmpty)
    }

    // You open agy, hide its Starting card, then type your first request.
    func test_firstRequestBringsBackAnAgyCardHiddenWhileStarting() {
        XCTExpectFailure("Known issue 16: A card put away before its agent was closed or had started ignores your next request")
        hook(.agy, "SessionStart", "g1", folder: "/work/app", configDir: Paths.home + "/.gemini"); tick()
        expect("app: starting")
        store.setHidden(card("g1")!, true); tick(); expect()
        hook(.agy, "PreInvocation", "g1", folder: "/work/app", ask: "Hello", configDir: Paths.home + "/.gemini"); tick()
        expect("app: working")
    }

    // Remove an agy card in the middle of a turn, restart AgentSignal, the same turn goes on.
    func test_removedAgyCardStaysAwayWhenAgentSignalRestartsMidTurn() {
        XCTExpectFailure("Known issue 15: A card put away in the middle of a turn returns after AgentSignal restarts")
        let home = Paths.home + "/.gemini"
        hook(.agy, "PreInvocation", "g1", folder: "/work/app", ask: "Big job", configDir: home); tick()
        store.remove(card("g1")!)
        hook(.agy, "PreInvocation", "g1", folder: "/work/app", configDir: home); tick(); expect()
        restart()
        hook(.agy, "PreInvocation", "g1", folder: "/work/app", configDir: home); tick()
        expect()
    }

    // MARK: opencode

    // Hide a finished opencode card, quit opencode, open it again: you asked for nothing new.
    func test_hiddenOpencodeCardStaysHiddenWhenOpencodeIsReopened() {
        XCTExpectFailure("Known issue 14: Hidden opencode cards return when opencode is reopened")
        opencode([("oc", "/work/app", false, 5)]); tick()
        expect("oc: finished")
        store.setHidden(card("oc")!, true); tick(); expect()
        OpenCode.isRunning = { false }; tick(); expect()
        restart(); expect()
        OpenCode.isRunning = { true }; tick()
        expect()
    }

    // Quit opencode, Clear the stopped cards, open opencode again.
    func test_clearedOpencodeCardsStayClearedWhenOpencodeIsReopened() {
        XCTExpectFailure("Known issue 14: Hidden opencode cards return when opencode is reopened")
        opencode([("one", "/work/app", false, 5), ("two", "/work/api", false, 9)]); tick()
        OpenCode.isRunning = { false }; tick()
        expect("one: stopped", "two: stopped")
        store.hideStopped(); expect()
        OpenCode.isRunning = { true }; tick()
        expect()
    }

    // Without the plugin: hide mid-turn, it finishes, a restart, a new turn brings it back.
    func test_opencodeWithoutPluginComesBackOnlyForANewTurn() {
        opencode([("oc", "/work/app", true, 0)]); tick()
        store.setHidden(card("oc")!, true)
        opencode([("oc", "/work/app", true, 0)]); tick(); expect()
        opencode([("oc", "/work/app", false, 0)]); tick(); expect()
        restart(); tick(); expect()
        opencode([("oc", "/work/app", true, 0)]); tick()
        expect("oc: working")
    }

    // MARK: Cloud and the Claude app

    // Hide a waiting cloud card, answer it in the browser: the turn goes on and ends.
    func test_cloudCardHiddenOnAQuestionStaysHiddenOnceYouAnswerIt() {
        XCTExpectFailure("Known issue 47: A waiting card you hid returns as soon as you answer it")
        sync(cloud("c1", .working)); sync(cloud("c1", .needsYou))
        expect("c1: needsYou")
        store.setHidden(card("c1")!, true); expect()
        sync(cloud("c1", .needsYou)); expect()
        sync(cloud("c1", .working)); expect()
        sync(cloud("c1", .finished)); expect()
    }

    // Mark a working cloud card finished; the list lags, it finishes, it stops, then a new turn.
    func test_cloudCardMarkedFinishedWaitsForANewTurn() {
        sync(cloud("c1", .working)); store.setStatus(card("c1")!, .finished)
        sync(cloud("c1", .working)); expect("c1: finished")
        sync(cloud("c1", .finished)); expect("c1: finished")
        XCTAssertEqual(store.unread, [])
        restart(); sync(cloud("c1", .working)); expect("c1: working")
        sync(cloud("c1", .finished)); XCTAssertEqual(store.unread, ["c1"])
    }

    // Hide an SSH card, it goes quiet for hours, restart, then a new turn there.
    func test_hiddenSSHCardComesBackForANewTurnAfterADay() {
        claudeApp("h1", title: "Sim", minutesAgo: 1, more: turnSummary("completed", "done") + ssh); tick()
        expect("Sim: finished")
        store.setHidden(card("h1")!, true)
        claudeApp("h1", title: "Sim", minutesAgo: 180, more: turnSummary("completed", "done") + ssh); tick(); expect()
        restart(); tick(); expect()
        claudeApp("h1", title: "Sim", minutesAgo: 0, more: ssh); tick()
        expect("Sim: working")
    }

    // Same, but you remove the whole project.
    func test_removedProjectDoesNotComeBackThroughRemoteControl() {
        XCTExpectFailure("Known issue 8: A removed session with Remote Control returns as an \"Another computer\" card")
        var copy = cloud("session_abc", .finished, title: "Fix login", repo: "acme/app"); copy.remoteControl = true
        claude("UserPromptSubmit", ask: "Fix login", pid: getpid())
        claudeSays("busy", more: #","bridgeSessionId":"cse_abc""#); tick()
        sync(copy)
        store.remove(store.data.projects[0]); restart(); tick(); sync(copy)
        expect()
        XCTAssertEqual(store.data.projects.map(\.name), [])
    }

    // The Claude app writes its record before it knows the session's own id; you remove the card in between.
    func test_removedClaudeAppCardStaysAwayUnderItsNewID() {
        let path = ClaudeApp.codeFolder + "/a/o/local_r.json", now = Date().timeIntervalSince1970 * 1000
        TestEnv.write(#"{"sessionId":"local_r","cwd":"/work/app","title":"T","lastActivityAt":\#(now)}"#, to: path); tick()
        expect("T: working")
        store.remove(card("local_r")!); tick(); expect()
        TestEnv.write(#"{"sessionId":"local_r","cliSessionId":"r","cwd":"/work/app","title":"T","lastActivityAt":\#(now)}"#, to: path); tick(); expect()
        restart(); tick(); expect()
    }

    // MARK: Projects

    // Hide a project, then start a new turn in its cloud session, as a terminal request would.
    func test_newCloudTurnShowsItsHiddenProject() {
        XCTExpectFailure("Known issue 17: A hidden project stays hidden when new work starts in it")
        sync(cloud("c1", .finished)); expect("c1: finished")
        store.setHidden(store.data.projects[0], true); expect()
        restart(); sync(cloud("c1", .finished)); expect()
        sync(cloud("c1", .working))
        expect("c1: working")
    }

    // Hide a project, then start a brand-new session over SSH in its folder.
    func test_newSSHSessionShowsItsHiddenProject() {
        XCTExpectFailure("Known issue 17: A hidden project stays hidden when new work starts in it")
        claude("UserPromptSubmit", ask: "Old"); claude("Stop"); tick()
        store.setHidden(store.data.projects[0], true); expect()
        claudeApp("h1", title: "Sim", more: ssh); tick()
        XCTAssertTrue(cards.contains("Sim: working"), "\(cards)")
    }

    // Hide the card, then its project, then show the project: the card stays hidden.
    func test_showingAProjectKeepsTheCardsYouHidOneByOne() {
        claude("Stop", "a"); codex("Stop", "b"); tick()
        store.setHidden(card("a")!, true); store.setHidden(store.data.projects[0], true); expect()
        restart(); tick(); expect()
        store.setHidden(store.data.projects[0], false)
        expect("app: finished"); XCTAssertEqual(store.sessions.map(\.id), ["b"])
    }

    // Hide a project, open Hidden in the popover and press Show on one of its cards.
    func test_showInTheHiddenListBringsBackACardOfAHiddenProject() {
        XCTExpectFailure("Known issue 18: Show does nothing on a card of a hidden project")
        claude("Stop"); tick()
        store.setHidden(store.data.projects[0], true); expect()
        XCTAssertEqual(store.hiddenSessions.count, 1)
        store.setHidden(store.hiddenSessions[0], false)   // PopoverView's Show button
        expect("app: finished")
    }

    // Remove a project mid-turn, the old session ends, then a new session starts in the same folder.
    func test_newSessionInARemovedProjectsFolderBringsOnlyItself() {
        claude("UserPromptSubmit", "old", ask: "One"); codex("Stop", "x1"); tick()
        store.remove(store.data.projects[0]); expect()
        claude("Stop", "old"); claude("SessionEnd", "old"); codex("SessionEnd", "x1"); tick(); expect()
        XCTAssertEqual(store.data.projects.count, 0)
        claude("UserPromptSubmit", "new", ask: "Two"); tick()
        expect("app: working"); XCTAssertEqual(project(of: "new"), "app")
        restart(); tick(); XCTAssertEqual(store.sessions.map(\.id), ["new"])
    }

    // MARK: Reminder, snooze, accounts

    // Hide in the 2-day reminder, restart, one of them is used again and stops for two days again.
    func test_reminderHideHoldsAndAReusedCardIsRemindedAgain() {
        claude("UserPromptSubmit", "a", ask: "1"); claude("SessionEnd", "a"); codex("UserPromptSubmit", "b", ask: "2"); codex("SessionEnd", "b"); tick()
        letTimePass(hours: 49); XCTAssertEqual(store.longStopped.count, 2)
        store.hideLongStopped(); restart(); tick(); expect()
        claude("UserPromptSubmit", "a", ask: "Back"); claude("SessionEnd", "a"); tick(); expect("app: stopped")
        letTimePass(hours: 49); tick()
        XCTAssertEqual(store.attention.filter { $0.id.hasPrefix("stopped") }.count, 1)
    }

    // Snooze a question, restart, it stays quiet; it is answered; the next question counts at once.
    func test_snoozedQuestionSurvivesARestartAndTheNextOneCounts() {
        UserDefaults.standard.removeObject(forKey: "connectedAgents")   // another test class may leave one, which is an alert
        claude("PermissionRequest", tool: "Bash", input: "ls", minutesAgo: 5); tick(); XCTAssertEqual(store.menuBarCount(), 1)
        store.snooze(Store.snoozeKey(card("s1")!), until: Date() + 3600); XCTAssertEqual(store.menuBarCount(), 0)
        restart(); tick(); XCTAssertEqual(store.menuBarCount(), 0)
        claude("PostToolUse", tool: "Bash", minutesAgo: 1); tick()
        claude("PermissionRequest", tool: "Bash", input: "ls"); tick()
        XCTAssertEqual(store.menuBarCount(), 1)
    }

    // Remove a Codex usage card; you go from Pro to Free, restart, keep working.
    func test_removedCodexAccountStaysAwayAcrossAPlanChange() {
        codexLogin("a@b.c", plan: "pro"); codexLog("one", plan: "pro", used: 20); tick()
        XCTAssertEqual(store.usageAccounts.count, 1)
        store.remove(store.data.accounts[0]); tick()
        codex("UserPromptSubmit", ask: "Hi"); tick(); XCTAssertEqual(store.usageAccounts.count, 0)
        codexLogin("a@b.c", plan: "free"); codexLog("two", plan: "free", used: 5); restart(); tick()
        codex("Stop"); tick()
        XCTAssertEqual(store.usageAccounts.count, 0); expect("app: finished")
    }

    // Hide a busy project with three cards; one asks a question. The whole project is back.
    func test_aQuestionInAHiddenProjectShowsTheWholeProjectAgain() {
        claude("Stop", "a"); codex("Stop", "b"); claude("UserPromptSubmit", "c", ask: "Go"); tick()
        store.setHidden(store.data.projects[0], true); expect()
        claude("PermissionRequest", "c", tool: "Bash", input: "ls"); tick()
        XCTAssertEqual(Set(store.sessions.map(\.id)), ["a", "b", "c"])
    }
}
