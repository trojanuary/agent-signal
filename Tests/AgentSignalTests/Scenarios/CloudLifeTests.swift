import XCTest
@testable import AgentSignal

/// Cloud sessions, Claude project threads, Remote Control copies and Codex cloud tasks over many refreshes.
/// Nothing here goes online: the lists are handed to the app, or come from the FakeServer in FakeLoginTests.swift.
@MainActor
final class CloudLifeTests: ReplayTestCase {
    private var claudeHome: String { Paths.home + "/.claude" }
    private var codexHome: String { Paths.home + "/.codex" }

    override func tearDown() {
        MainActor.assumeIsolated {
            Online.session.invalidateAndCancel()
            Online.session = Online.makeSession()
            Online.lastRequest = [:]
            Online.backoffUntil = [:]
        }
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        UserDefaults.standard.removeObject(forKey: "liveClaudeUsageOptIn")
        super.tearDown()
    }

    // MARK: Lists that change

    // Two sessions run. The list changes order, a refresh fails, the app restarts, one asks and one finishes.
    func test_cloudSessionsKeepTheirCardsWhenTheListChangesOrder() {
        let a = cloud("a", .working, minutesAgo: 9), b = cloud("b", .working, minutesAgo: 8)
        store.syncCloud([a, b], agent: .claude, home: claudeHome)
        store.syncCloud([b, a], agent: .claude, home: claudeHome); tick()
        expect("a: working", "b: working")
        XCTAssertEqual(store.unread, [], "nothing happened yet")

        restart()
        expect("a: working", "b: working")
        store.syncCloud([cloud("b", .needsYou, minutesAgo: 1), a], agent: .claude, home: claudeHome)
        expect("a: working", "b: needsYou")
        XCTAssertEqual(store.unread, ["b"])

        store.unread = []
        store.syncCloud([cloud("a", .finished, minutesAgo: 0.5), cloud("b", .needsYou, minutesAgo: 1)], agent: .claude, home: claudeHome); tick()
        expect("a: finished", "b: needsYou")
        XCTAssertEqual(store.unread, ["a"], "b already told you")

        store.syncCloud([], agent: .claude, home: claudeHome); restart()
        expect("a: stopped", "b: stopped")
        store.syncCloud([cloud("b", .working)], agent: .claude, home: claudeHome)
        expect("a: stopped", "b: working")
        XCTAssertEqual(store.data.projects.count, 1)
    }

    // You are signed in to Codex twice (~/.codex and ~/.codex-work), each with its own cloud tasks.
    // Every refresh brings one list, then the other.
    func test_oneCodexLoginsListDoesNotStopTheOtherLoginsTasks() {
        XCTExpectFailure("Known issue 9: Two Codex logins stop each other's cloud tasks, with false alerts")
        codexLogin("me@example.com", plan: "pro")
        codexLogin("me@work.example.com", plan: "business", home: ".codex-work")
        let work = Paths.home + "/.codex-work"
        store.syncCloud([cloud("mine", .working)], agent: .codex, home: codexHome)
        store.syncCloud([cloud("job", .working)], agent: .codex, home: work)
        expect("job: working", "mine: working")
        store.syncCloud([cloud("mine", .working)], agent: .codex, home: codexHome)
        expect("job: working", "mine: working")
        store.syncCloud([cloud("job", .needsYou)], agent: .codex, home: work)
        store.syncCloud([cloud("mine", .working)], agent: .codex, home: codexHome); tick()
        expect("job: needsYou", "mine: working")
        XCTAssertEqual(store.unread, ["job"], "nothing stopped")
    }

    // A long task runs. You start 20 more, so it no longer fits in the 20 that AgentSignal asks for.
    func test_codexTaskPushedOffTheFirstPageIsNotCalledStopped() {
        XCTExpectFailure("Known issue 55: Codex cloud tasks: a failed one says Finished, and an older one that still runs says Stopped")
        store.syncCloud([cloud("long", .working, minutesAgo: 30)], agent: .codex, home: codexHome); tick()
        expect("long: working")
        let newer = (1...20).map { cloud("t\($0)", .working, minutesAgo: 1) }
        store.syncCloud(newer, agent: .codex, home: codexHome); tick()
        XCTAssertEqual(card("long")?.status, .working, "a full page says nothing about older tasks")
        XCTAssertFalse(store.unread.contains("long"), "no false 'Stopped' alert")
        store.syncCloud(Array(newer.prefix(19)) + [cloud("long", .finished)], agent: .codex, home: codexHome)
        XCTAssertEqual(card("long")?.status, .finished)
    }

    // A thread waits for you and you mark it finished. One refresh misses it, the next has it again, unchanged.
    func test_cardYouMarkedFinishedIsStillFinishedAfterOneListMissedIt() {
        XCTExpectFailure("Known issue 54: Cloud cards you hid, removed or marked return without anything new")
        store.syncCloud([cloud("a", .working)], agent: .claude, home: claudeHome)
        store.syncCloud([cloud("a", .needsYou)], agent: .claude, home: claudeHome)
        store.setStatus(card("a")!, .finished)
        store.syncCloud([cloud("a", .needsYou)], agent: .claude, home: claudeHome)
        expect("a: finished")
        store.syncCloud([], agent: .claude, home: claudeHome); tick()
        store.syncCloud([cloud("a", .needsYou)], agent: .claude, home: claudeHome); restart()
        expect("a: finished")
    }

    // MARK: Codex tasks

    // A task runs when you close the Mac. It is done at night; you open it in the morning, then leave it.
    func test_codexTaskDoneOvernightNeedsYouUntilYouOpenIt() {
        func list(_ state: String, unread: Bool, minutesAgo: Double) {
            store.syncCloud(Online.parseCodexCloudTasks(["tasks": [["id": "task_1", "title": "Add tests", "task_status_display": state, "has_unread_turn": unread,
                "updated_at": iso(minutesAgo), "environment_label": "acme/web"]]]), agent: .codex, home: codexHome); tick()
        }
        list("in_progress", unread: false, minutesAgo: 0)
        expect("Add tests: working")
        letTimePass(hours: 9); restart()
        expect("Add tests: working")
        list("ready", unread: true, minutesAgo: 8 * 60)
        expect("Add tests: needsYou")
        XCTAssertEqual(store.unread, ["task_1"])
        XCTAssertEqual(card("task_1")!.statusSince.timeIntervalSinceNow, -8 * 3600, accuracy: 60, "since it was done, not since you looked")
        store.snooze(Store.snoozeKey(card("task_1")!), until: Date() + 3600)
        list("ready", unread: true, minutesAgo: 8 * 60)
        XCTAssertNotNil(store.snoozedUntil(Store.snoozeKey(card("task_1")!)), "still the same wait")
        list("ready", unread: false, minutesAgo: 1)
        expect("Add tests: finished")
        letTimePass(hours: 3); list("ready", unread: false, minutesAgo: 181)
        expect("Add tests: stopped")
        XCTAssertEqual(project(of: "task_1"), "web")
    }

    // A Codex cloud task runs, then ends on an error. The CLI's own word for that is "error".
    func test_failedCodexTaskIsNotCalledFinished() {
        XCTExpectFailure("Known issue 55: Codex cloud tasks: a failed one says Finished, and an older one that still runs says Stopped")
        func list(_ status: String) {
            store.syncCloud(Online.parseCodexCloudTasks(["tasks": [["id": "task_1", "title": "Upgrade", "status": status, "updated_at": iso(0),
                "environment_label": "acme/web"]]]), agent: .codex, home: codexHome); tick()
        }
        list("pending")
        expect("Upgrade: working")
        restart(); list("pending")
        expect("Upgrade: working")
        list("error")
        XCTAssertNotEqual(card("task_1")?.status, .finished, "it failed: 'Finished, ready for review' isn't true")
        list("pending")
        expect("Upgrade: working")
    }

    // MARK: Remote Control

    // Claude Code runs in your terminal with Remote Control on. You remove its card; Anthropic still lists the copy.
    func test_removedRemoteControlSessionDoesNotReturnAsAnotherComputer() {
        XCTExpectFailure("Known issue 8: A removed session with Remote Control returns as an \"Another computer\" card")
        var copy = cloud("cse_01abc", .finished, title: "Login bug")
        copy.remoteControl = true
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid())
        claudeSays("busy", more: #","bridgeSessionId":"session_01abc""#); tick()
        store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect("app: working")
        claude("Stop", pid: getpid()); tick()
        expect("app: finished")
        store.remove(card("s1")!)
        expect()
        store.syncCloud([copy], agent: .claude, home: claudeHome); tick()
        expect(because: "you removed it; its copy is the same session")
    }

    // The same, but you hide it. It stays hidden over refreshes and a restart, and your next request brings back one card.
    func test_hiddenRemoteControlSessionStaysOneHiddenCard() {
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid())
        claudeSays("busy", more: #","bridgeSessionId":"session_01abc""#); tick()
        claude("Stop", pid: getpid()); tick()
        store.setHidden(card("s1")!, true)
        store.syncCloud([cloud("cse_01abc", .finished)], agent: .claude, home: claudeHome); tick()
        expect()
        restart()
        store.syncCloud([cloud("cse_01abc", .working)], agent: .claude, home: claudeHome); tick()
        expect()
        XCTAssertEqual(store.data.sessions.count, 1)
        claude("UserPromptSubmit", ask: "And the logout", pid: getpid()); tick()
        store.syncCloud([cloud("cse_01abc", .working)], agent: .claude, home: claudeHome); tick()
        expect("app: working")
    }

    // Claude Code with Remote Control sits idle on your other Mac. You hide it here. That Mac sleeps, then wakes.
    func test_hiddenSessionStaysHiddenWhenTheOtherComputerSleepsAndWakes() {
        XCTExpectFailure("Known issue 54: Cloud cards you hid, removed or marked return without anything new")
        func list(_ connection: String, worker: String = "idle") {
            store.syncCloud(Online.parseClaudeCloudSessions([["id": "cse_9", "title": "Mini", "status": "active", "worker_status": worker,
                "environment_kind": "bridge", "connection_status": connection, "last_event_at": iso(60)]]), agent: .claude, home: claudeHome); tick()
        }
        list("connected")
        expect("Mini: finished")
        store.setHidden(card("cse_9")!, true)
        list("connected")
        expect()
        list("disconnected"); letTimePass(hours: 8)
        expect()
        list("connected")
        expect(because: "waking up isn't a new turn")
        list("connected", worker: "running")
        expect("Mini: working")
    }

    // AgentSignal first sees a session on this Mac as its cloud copy. You name it. Then its first hook event arrives.
    func test_nameYouGaveTheCloudCopyMovesToTheCardOnThisMac() {
        XCTExpectFailure("Known issue 49: Remote Control's cleanup hides cards you brought back, and loses a name you gave")
        store.syncCloud([cloud("cse_01abc", .working, title: "web-1f")], agent: .claude, home: claudeHome)
        var c = card("cse_01abc")!; c.title = "Login bug"; c.note = "ask Sam"; store.update(c)
        store.syncCloud([cloud("cse_01abc", .working, title: "web-1f")], agent: .claude, home: claudeHome)
        expect("Login bug: working")
        claude("UserPromptSubmit", ask: "Go on", pid: getpid())
        claudeSays("busy", more: #","bridgeSessionId":"session_01abc""#); tick()
        XCTAssertEqual(store.data.sessions.map(\.id), ["s1"], "one card")
        expect("Login bug: working")
        XCTAssertEqual(card("s1")?.note, "ask Sam")
    }

    // You teleport a cloud session to this Mac: Claude Code goes on under a new id. The cloud one goes quiet and is archived.
    func test_teleportedSessionGoesOnHereAndTheCloudOneStops() {
        store.syncCloud([cloud("session_1", .working, title: "Fix login")], agent: .claude, home: claudeHome)
        store.syncCloud([cloud("session_1", .finished, title: "Fix login")], agent: .claude, home: claudeHome)
        claude("SessionStart", folder: "/code/web", pid: getpid(), more: ["source": "resume", "git_repo": "acme/web"]); tick()
        claude("UserPromptSubmit", folder: "/code/web", ask: "Now the tests", pid: getpid()); tick()
        expect("Fix login: finished", "web: working")
        XCTAssertEqual(store.data.projects.map(\.name), ["web"], "the cloud's and this Mac's are one project")
        store.setHidden(card("session_1")!, true)
        store.syncCloud([cloud("session_1", .finished, title: "Fix login")], agent: .claude, home: claudeHome); restart()
        expect("web: working")
        store.syncCloud([], agent: .claude, home: claudeHome); tick()
        expect("web: working")
        claude("Stop", folder: "/code/web", pid: getpid()); tick()
        expect("web: finished")
    }

    // MARK: Claude project threads and their grey card

    // One folder, three threads. The grey card stands for them until each has been looked up, one after the other.
    func test_greyCardTurnsIntoOneCardPerThread() {
        spaces([("cse_1", "AgentFS"), ("cse_2", "AgentFS")]); store.syncClaudeProjects()
        expect("AgentFS: untracked")
        store.syncProjectThread(cloud("cse_1", .working, title: "Mount"), folder: "AgentFS"); tick()
        expect("AgentFS: untracked", "Mount: working")
        restart()
        store.syncProjectThread(cloud("cse_2", .needsYou, title: "Cache", report: "Pick a size"), folder: "AgentFS"); tick()
        expect("Cache: needsYou", "Mount: working")
        XCTAssertEqual(card("cse_2")?.lastReport, "Pick a size")
        spaces([("cse_1", "AgentFS"), ("cse_2", "AgentFS"), ("cse_3", "AgentFS")]); tick()
        expect("AgentFS: untracked", "Cache: needsYou", "Mount: working")
        store.syncProjectThread(cloud("cse_3", .working, title: ""), folder: "AgentFS"); tick()
        expect("AgentFS: working", "Cache: needsYou", "Mount: working")
        XCTAssertEqual(store.data.projects.map(\.name), ["AgentFS"])
        XCTAssertEqual(store.data.sessions.count, 3)
    }

    // A thread starts without a name, gets a title and notes over time, then you rename it and move it.
    func test_threadsNameNotesAndPlaceFollowUntilYouChangeThem() {
        spaces([("cse_1", "Research")]); store.syncClaudeProjects()
        store.syncProjectThread(cloud("cse_1", .working, title: ""), folder: "Research")
        expect("Research: working")
        store.syncProjectThread(cloud("cse_1", .finished, title: "Mesh study", report: "Mesh is ready"), folder: "Research"); tick()
        expect("Mesh study: finished")
        XCTAssertEqual(card("cse_1")?.lastReport, "Mesh is ready")
        store.syncProjectThread(cloud("cse_1", .working, title: "Mesh and CFD"), folder: "Research")
        expect("Mesh and CFD: working")
        let other = store.newProject(named: "Paper")
        var c = card("cse_1")!; c.title = "Figure 3"; c.projectID = other.id; store.update(c)
        store.syncProjectThread(cloud("cse_1", .needsYou, title: "Mesh and CFD v2", report: "Which colours?"), folder: "Research"); tick()
        restart()
        store.syncProjectThread(cloud("cse_1", .needsYou, title: "Mesh and CFD v2", report: "Which colours?"), folder: "Research"); tick()
        expect("Figure 3: needsYou")
        XCTAssertEqual(project(of: "cse_1"), "Paper")
        XCTAssertEqual(store.unread, [], "after the restart nothing new happened")
    }

    // A thread went quiet three days ago. AgentSignal is opened for the first time and looks it up.
    func test_oldThreadBehindANewGreyCardKeepsItsRealTime() {
        XCTExpectFailure("Known issue 54: Cloud cards you hid, removed or marked return without anything new")
        spaces([("cse_1", "Thesis"), ("cse_2", "Talk")]); store.syncClaudeProjects()
        expect("Talk: untracked", "Thesis: untracked")
        store.syncProjectThread(cloud("cse_1", .stopped, title: "Chapter 2", minutesAgo: 3 * 24 * 60), folder: "Thesis")
        store.syncProjectThread(cloud("cse_2", .working, title: "Slides", minutesAgo: 1), folder: "Talk"); tick()
        expect("Chapter 2: stopped", "Slides: working")
        XCTAssertEqual(card("cse_1")!.lastActivity.timeIntervalSinceNow, -3 * 86400, accuracy: 60, "the card says 'Stopped 3d ago', not 'Stopped now'")
        restart()
        XCTAssertEqual(store.sessions.map(\.title), ["Slides", "Chapter 2"])
    }

    // You hide a grey card (the sign-in had expired, so nothing was known). Later the lookup works: it finished long ago.
    func test_hiddenGreyCardStaysHiddenWhenItsThreadIsLookedUp() {
        XCTExpectFailure("Known issue 54: Cloud cards you hid, removed or marked return without anything new")
        spaces([("cse_1", "AgentFS")]); store.syncClaudeProjects(); tick()
        expect("AgentFS: untracked")
        store.setHidden(card("cse_1")!, true); tick(); restart()
        expect()
        store.syncProjectThread(cloud("cse_1", .finished, title: "Mount", minutesAgo: 300), folder: "AgentFS"); tick()
        expect(because: "it did nothing since you hid it")
        store.syncProjectThread(cloud("cse_1", .needsYou, title: "Mount"), folder: "AgentFS"); tick()
        expect("Mount: needsYou")
    }

    // The grey card stands for two threads ("2 cloud sessions use this folder"). You remove it. Then the lookup works.
    func test_removedGreyCardDoesNotReturnAsItsOtherThread() {
        XCTExpectFailure("Known issue 54: Cloud cards you hid, removed or marked return without anything new")
        spaces([("cse_1", "AgentFS"), ("cse_2", "AgentFS")]); store.syncClaudeProjects(); tick()
        XCTAssertEqual(store.sessions.first?.lastReport, "2 cloud sessions use this folder. No names or status on this Mac")
        store.remove(store.sessions[0]); tick(); restart()
        expect()
        for id in ["cse_1", "cse_2"] { store.syncProjectThread(cloud(id, .finished, minutesAgo: 300), folder: "AgentFS") }
        tick()
        expect(because: "you removed the card that stood for both")
    }

    // You remove a whole Claude project with two threads. Refreshes don't bring it back; a new thread you start does.
    func test_removedProjectComesBackOnlyWithANewThread() {
        spaces([("cse_1", "Thesis"), ("cse_2", "Thesis")]); store.syncClaudeProjects()
        store.syncProjectThread(cloud("cse_1", .working), folder: "Thesis")
        store.syncProjectThread(cloud("cse_2", .needsYou), folder: "Thesis"); tick()
        store.remove(store.data.projects[0])
        store.syncProjectThread(cloud("cse_1", .finished), folder: "Thesis")
        store.syncProjectThread(cloud("cse_2", .working), folder: "Thesis"); tick(); restart()
        expect()
        XCTAssertEqual(store.data.projects.count, 0)
        spaces([("cse_1", "Thesis"), ("cse_2", "Thesis"), ("cse_3", "Thesis")]); tick()
        store.syncProjectThread(cloud("cse_3", .working, title: "Chapter 3"), folder: "Thesis"); tick()
        expect("Chapter 3: working")
        XCTAssertEqual(store.data.projects.map(\.name), ["Thesis"])
    }

    // A thread asks something and you snooze it. You answer on your phone, and it asks something else before the next refresh.
    func test_aThreadsSecondQuestionWakesASnoozedCard() {
        XCTExpectFailure("Known issue 51: A snoozed card stays asleep when a different question comes")
        spaces([("cse_1", "Ops")]); store.syncClaudeProjects()
        store.syncProjectThread(cloud("cse_1", .needsYou, title: "Deploy", minutesAgo: 30, report: "Approve the cache size"), folder: "Ops"); tick()
        store.snooze(Store.snoozeKey(card("cse_1")!), until: Date() + 8 * 3600)
        store.unread = []
        store.syncProjectThread(cloud("cse_1", .needsYou, title: "Deploy", minutesAgo: 30, report: "Approve the cache size"), folder: "Ops"); tick()
        XCTAssertNotNil(store.snoozedUntil(Store.snoozeKey(card("cse_1")!)), "the same question stays snoozed")
        store.syncProjectThread(cloud("cse_1", .needsYou, title: "Deploy", minutesAgo: 1, report: "Which region?"), folder: "Ops"); tick()
        XCTAssertNil(store.snoozedUntil(Store.snoozeKey(card("cse_1")!)), "a new question isn't the one you snoozed")
        XCTAssertEqual(store.unread, ["cse_1"])
    }

    // A thread finished an hour ago. You ask it more, and it finishes again before the next refresh.
    func test_aThreadsQuickSecondTurnIsNews() {
        XCTExpectFailure("Known issue 53: Cloud threads that were quiet, or behind 30 newer ones, are no longer followed")
        spaces([("cse_1", "Ops")]); store.syncClaudeProjects()
        store.syncProjectThread(cloud("cse_1", .working, title: "Deploy"), folder: "Ops")
        store.syncProjectThread(cloud("cse_1", .finished, title: "Deploy", report: "Staging is up"), folder: "Ops"); tick()
        XCTAssertEqual(store.unread, ["cse_1"])
        store.unread = []; letTimePass(hours: 1)
        store.syncProjectThread(cloud("cse_1", .finished, title: "Deploy", report: "Production is up"), folder: "Ops"); tick()
        XCTAssertEqual(card("cse_1")?.lastReport, "Production is up")
        XCTAssertEqual(card("cse_1")!.statusSince.timeIntervalSinceNow, 0, accuracy: 60, "finished just now, not an hour ago")
        XCTAssertEqual(store.unread, ["cse_1"], "you're told, as for any finished turn")
    }

    // MARK: Repos and projects

    // You move a cloud card to Unsorted. The next refresh leaves it there.
    func test_cloudCardYouMovedToUnsortedStaysThere() {
        XCTExpectFailure("Known issue 42: A card you moved to another project jumps back")
        store.syncCloud([cloud("a", .working), cloud("b", .working, repo: "")], agent: .claude, home: claudeHome)
        XCTAssertEqual(project(of: "a"), "web")
        XCTAssertEqual(project(of: "b"), "Unsorted")
        var c = card("a")!; c.projectID = card("b")!.projectID; store.update(c)
        XCTAssertEqual(project(of: "a"), "Unsorted")
        store.syncCloud([cloud("a", .finished), cloud("b", .working, repo: "")], agent: .claude, home: claudeHome); tick()
        XCTAssertEqual(project(of: "a"), "Unsorted")
    }

    // You rename a project, then its repo is renamed on GitHub, and work goes on in the cloud and on this Mac.
    func test_repoRenamedOnGitHubLosesNoCards() {
        store.syncCloud([cloud("a", .working)], agent: .claude, home: claudeHome)
        var p = store.data.projects[0]; p.name = "Shop"; store.update(p)
        claude("UserPromptSubmit", folder: "/code/web", ask: "Fix", more: ["git_repo": "acme/web"]); tick()
        XCTAssertEqual(store.data.projects.map(\.name), ["Shop"])
        store.syncCloud([cloud("a", .working, repo: "acme/shop"), cloud("b", .working, repo: "acme/shop")], agent: .claude, home: claudeHome); restart()
        expect("a: working", "b: working", "web: working")
        XCTAssertEqual(project(of: "a"), "Shop", "a card stays in its project")
        store.syncCloud([cloud("b", .finished, repo: "acme/shop"), cloud("a", .finished, repo: "acme/shop")], agent: .claude, home: claudeHome); tick()
        expect("a: finished", "b: finished", "web: working")
        XCTAssertEqual(store.data.projects.count, 2, "the new name gets one project, once")
    }

    // Two people's repos are both called "app". You rename one project; then both are worked on, here and in the cloud.
    func test_twoReposOfTheSameNameStayApartOverTime() {
        store.syncCloud([cloud("a", .working, repo: "alice/app"), cloud("b", .working, repo: "bob/app")], agent: .claude, home: claudeHome)
        let alice = card("a")!.projectID, bob = card("b")!.projectID
        XCTAssertNotEqual(alice, bob)
        var p = store.project(alice)!; p.name = "Alice's"; store.update(p); restart()
        claude("UserPromptSubmit", "s1", folder: "/code/bob/app", ask: "Fix", more: ["git_repo": "bob/app"])
        claude("UserPromptSubmit", "s2", folder: "/code/alice/app", ask: "Fix", more: ["git_repo": "alice/app"]); tick()
        store.syncCloud([cloud("b2", .working, repo: "bob/app"), cloud("a2", .working, repo: "Alice/App")], agent: .codex, home: codexHome); tick()
        XCTAssertEqual(["a", "s2", "a2"].map { card($0)?.projectID }, [alice, alice, alice])
        XCTAssertEqual(["b", "s1", "b2"].map { card($0)?.projectID }, [bob, bob, bob])
        XCTAssertEqual(store.data.projects.count, 2)
    }

    // MARK: Real refreshes, against the fake server

    // The server fails in different ways, then answers again. A failed refresh changes nothing.
    func test_failedRefreshesChangeNothing() {
        goOnline()
        list(["running"]); refresh()
        expect("Fix login: working")
        for answer in [(500, "oops"), (200, "<html>Sign in to the hotel Wi-Fi</html>"), (401, "{}"), (404, "{}")] {
            FakeServer.routes["/v1/code/sessions"] = answer; refresh()
            expect("Fix login: working")
        }
        restart()
        list(["requires_action"]); refresh()
        expect("Fix login: needsYou")
        FakeServer.routes["/v1/code/sessions"] = (429, "{}"); refresh()
        list(["running"]); refresh()
        expect("Fix login: needsYou", because: "after 'too many requests' it waits an hour")
        Online.backoffUntil = [:]; refresh()
        expect("Fix login: working")
    }

    // The sign-in runs out while a session works, and the session asks for you. Then Claude Code renews the sign-in.
    func test_cardsCatchUpWhenTheSignInComesBack() {
        goOnline()
        list(["running"]); refresh()
        signIn(expiresIn: -60); list(["requires_action"]); refresh(); restart(); refresh()
        expect("Fix login: working")
        let asked = FakeServer.requests.count
        signIn(expiresIn: 3600); refresh()
        XCTAssertGreaterThan(FakeServer.requests.count, asked)
        expect("Fix login: needsYou")
        XCTAssertEqual(store.unread, ["session_1"])
        list([]); refresh()
        expect("Fix login: stopped")
    }

    // Live Claude usage is off, Cloud sessions is on. The sign-in runs out, so the cloud cards stop updating.
    func test_expiredSignInIsShownWhenOnlyCloudSessionsIsOn() {
        XCTExpectFailure("Known issue 56: An expired sign-in is silent when only Cloud sessions is on")
        goOnline()
        UserDefaults.standard.set(false, forKey: "liveClaudeUsageOptIn")
        list(["running"]); refresh()
        expect("Fix login: working")
        signIn(expiresIn: -60); refresh(); tick()
        XCTAssertTrue(store.attention.contains { $0.id == "claude sign-in" }, "or you never learn why the card is stuck on Working")
        signIn(expiresIn: 3600); list(["idle"]); refresh()
        expect("Fix login: finished")
        XCTAssertFalse(store.attention.contains { $0.id == "claude sign-in" })
    }

    // A thread works, goes quiet for hours (Stopped), and then you reply to it on claude.ai.
    func test_stoppedThreadYouReplyToOnTheWebIsFollowedAgain() {
        XCTExpectFailure("Known issue 53: Cloud threads that were quiet, or behind 30 newer ones, are no longer followed")
        goOnline()
        spaces([("cse_1", "AgentFS")]); store.syncClaudeProjects()
        thread("cse_1", worker: "running", minutesAgo: 0); refresh()
        expect("Mount: working")
        thread("cse_1", worker: "idle", minutesAgo: 180); refresh()
        expect("Mount: stopped")
        thread("cse_1", worker: "running", minutesAgo: 0); refresh(); tick()
        expect("Mount: working")
        thread("cse_1", worker: "requires_action", minutesAgo: 0); refresh(); tick()
        expect("Mount: needsYou")
    }

    // A thread runs for a long time while you start 30 newer ones in the Claude app. Then it asks for you.
    func test_longThreadIsStillFollowedAfterThirtyNewerOnes() {
        XCTExpectFailure("Known issue 53: Cloud threads that were quiet, or behind 30 newer ones, are no longer followed")
        goOnline()
        spaces([("cse_long", "Big")]); store.syncClaudeProjects()
        thread("cse_long", worker: "running", minutesAgo: 0); refresh()
        XCTAssertEqual(card("cse_long")?.status, .working)
        spaces([("cse_long", "Big")] + (1...30).map { ("cse_n\($0)", "Big") }); tick()
        thread("cse_long", worker: "requires_action", minutesAgo: 0); refresh(); tick()
        XCTAssertEqual(card("cse_long")?.status, .needsYou)
    }

    // MARK: Fakes

    private func iso(_ minutesAgo: Double) -> String { ISO8601DateFormatter().string(from: Date() - minutesAgo * 60) }

    /// The Claude app's own list of project threads on this Mac, oldest first.
    private func spaces(_ threads: [(id: String, folder: String)]) {
        let entries = threads.map { #"{"sessionId":"\#($0.id)","folders":["/Users/me/\#($0.folder)"]}"# }
        TestEnv.write(#"{"entries":[\#(entries.joined(separator: ","))]}"#, to: ClaudeApp.coworkFolder + "/acct/org/remote-session-spaces.json")
    }

    private func goOnline() {
        UserDefaults.standard.set(true, forKey: "setupDone")
        Online.offline = false
        FakeServer.reset()
        Online.session = Online.makeSession(protocols: [FakeServer.self])
        signIn(expiresIn: 3600)
        store.discoverAccounts()
    }

    private func signIn(expiresIn seconds: Double) {
        TestEnv.write(#"{"claudeAiOauth":{"accessToken":"fake","expiresAt":\#(Int((Date().timeIntervalSince1970 + seconds) * 1000))}}"#,
                      to: Paths.home + "/.claude/.credentials.json")
    }

    /// The next answer to "which cloud sessions are there": one session for each worker status.
    private func list(_ workers: [String]) {
        let rows = workers.enumerated().map { n, worker in
            #"{"id":"session_\#(n + 1)","title":"Fix login","status":"active","worker_status":"\#(worker)","last_event_at":"\#(iso(0))"}"#
        }
        FakeServer.routes["/v1/code/sessions"] = (200, #"{"data":[\#(rows.joined(separator: ","))]}"#)
    }

    /// The next answer about one project thread.
    private func thread(_ id: String, worker: String, minutesAgo: Double) {
        FakeServer.routes["/v1/code/sessions/\(id)"] = (200, #"{"response_shape":{"id":"\#(id)","title":"Mount","status":"active","worker_status":"\#(worker)","last_event_at":"\#(iso(minutesAgo))"}}"#)
    }

    /// Two minutes later: the timer asks for usage and the cloud lists again, and the answers arrive.
    private func refresh() {
        Online.lastRequest = [:]
        store.fetchLiveClaudeUsage()
        store.fetchCloudSessions()
        RunLoop.main.run(until: Date() + 0.4)
    }
}
