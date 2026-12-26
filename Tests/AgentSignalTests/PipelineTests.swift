import XCTest
@testable import AgentSignal

/// Hook events in events.jsonl → sessions, projects and accounts in the Store.
@MainActor
final class PipelineTests: AgentSignalTestCase {

    func test_P01_fullClaudeSessionLifecycle() {
        let store = Store(live: false)

        sendEvent(.claude, "SessionStart")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .starting)

        sendEvent(.claude, "UserPromptSubmit")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .working)

        sendEvent(.claude, "PermissionRequest", payload: [
            "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string("npm install swiftlint")]),
        ])
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .needsYou)
        XCTAssertEqual(store.data.sessions.first?.waitingFor, "Allow Bash: npm install swiftlint?")

        sendEvent(.claude, "Stop")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .finished)
        XCTAssertNil(store.data.sessions.first?.waitingFor)

        sendEvent(.claude, "SessionEnd")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .stopped)
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    func test_P02_eventsFileIsEmptiedAfterReading() {
        let store = Store(live: false)
        sendEvent(.claude, "SessionStart")
        store.processEvents()
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.events.path))
    }

    func test_P03_dataIsSavedAndLoadsAgain() {
        let store = Store(live: false)
        sendEvent(.claude, "SessionStart", session: "keep-me")
        store.processEvents()

        let reloaded = Store(live: false)
        XCTAssertEqual(reloaded.data.sessions.map(\.id), ["keep-me"])
        XCTAssertEqual(reloaded.data.projects.count, 1)
    }

    func test_P04_projectsAreCreatedFromFoldersAndSubfoldersJoinThem() {
        let store = Store(live: false)
        sendEvent(.claude, "SessionStart", session: "a", cwd: "/work/ai-pm")
        sendEvent(.codex, "SessionStart", session: "b", cwd: "/work/ai-pm/.worktrees/popover", configDir: "/cfg/codex")
        sendEvent(.claude, "SessionStart", session: "c", cwd: "/work/thesis")
        store.processEvents()

        XCTAssertEqual(store.data.projects.map(\.name).sorted(), ["ai-pm", "thesis"])
        let a = store.data.sessions.first { $0.id == "a" }!
        let b = store.data.sessions.first { $0.id == "b" }!
        XCTAssertEqual(a.projectID, b.projectID, "a subfolder should join its parent folder's project")
    }

    func test_P05_oneAccountPerLoginFolder() {
        let store = Store(live: false)
        sendEvent(.codex, "SessionStart", session: "1", configDir: "/home/.codex")
        sendEvent(.codex, "SessionStart", session: "2", configDir: "/home/.codex-work")
        sendEvent(.codex, "Stop", session: "3", configDir: "/home/.codex")
        store.processEvents()

        XCTAssertEqual(store.data.accounts.count, 2)
        let s1 = store.data.sessions.first { $0.id == "1" }!
        let s3 = store.data.sessions.first { $0.id == "3" }!
        XCTAssertEqual(s1.accountID, s3.accountID)
    }

    func test_P06_whereItRunsAndItsProcessAreRecorded() {
        let store = Store(live: false)
        sendEvent(.claude, "SessionStart", pid: 4242, bundleID: "com.apple.Terminal")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.runsIn, .terminal)
        XCTAssertEqual(store.data.sessions.first?.pid, 4242)
    }

    func test_P15_codexWithoutTerminalOrBundleIDIsTheCodexApp() {
        let store = Store(live: false)
        sendEvent(.codex, "SessionStart", configDir: "/cfg/codex")   // the Codex app's server passes neither
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.runsIn, .codexApp)
    }

    func test_P07_antigravityPayloadUsesItsOwnFieldNames() {
        let store = Store(live: false)
        let event = HookEvent(agent: .agy, event: "PreInvocation", time: Date(), payload: [
            "hookEventName": .string("PreInvocation"),
            "conversationId": .string("conv-1"),
            "cwd": .string(""),
            "workspacePaths": .array([.string("/work/site")]),
        ], configDir: "/home/.gemini")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        appendRaw(try! encoder.encode(event))
        store.processEvents()

        let session = store.data.sessions.first
        XCTAssertEqual(session?.id, "conv-1")
        XCTAssertEqual(session?.folder, "/work/site")
        XCTAssertEqual(session?.status, .working)
    }

    func test_P08_sessionWhoseProcessExitedBecomesStopped() {
        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try! finished.run()
        finished.waitUntilExit()

        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit", pid: finished.processIdentifier)
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .working)

        store.markDeadSessions()
        XCTAssertEqual(store.data.sessions.first?.status, .stopped)
    }

    func test_P09_sessionWhoseProcessIsAliveStaysWorking() {
        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit", pid: getpid())
        store.processEvents()
        store.markDeadSessions()
        XCTAssertEqual(store.data.sessions.first?.status, .working)
    }

    func test_P21_aProcessNumberReusedBySomethingElseIsNotTheAgent() {
        // The agent quit while AgentSignal wasn't running, and macOS gave its process number to a
        // new process (here: this test, which started long after the session's last sign of life).
        let store = Store(live: false)
        var s = Session(id: "gone", agent: .claude, machine: "m", folder: "/w", title: "t")
        s.status = .working
        s.pid = getpid()
        s.lastActivity = Date().addingTimeInterval(-24 * 3600)
        store.data.sessions = [s]
        store.markDeadSessions()
        XCTAssertEqual(store.data.sessions[0].status, .stopped)
    }

    func test_P22_aSessionClosedBeforeAnythingWasAskedIsHidden() {
        let store = Store(live: false)
        for agent in [AgentKind.claude, .codex, .agy] {
            // Opened and closed: nothing was asked.
            sendEvent(agent, "SessionStart", session: "empty-\(agent.rawValue)")
            sendEvent(agent, "SessionEnd", session: "empty-\(agent.rawValue)")
            // Asked something, then closed.
            sendEvent(agent, "SessionStart", session: "used-\(agent.rawValue)")
            sendEvent(agent, agent == .agy ? "PreInvocation" : "UserPromptSubmit", session: "used-\(agent.rawValue)")
            sendEvent(agent, "SessionEnd", session: "used-\(agent.rawValue)")
        }
        store.processEvents()
        XCTAssertEqual(Set(store.sessions.map(\.id)), ["used-claude", "used-codex", "used-agy"])
        XCTAssertEqual(store.hiddenSessions.count, 3)

        // You bring one back: it stays. You start using one: it comes back by itself.
        store.setHidden(store.data.sessions.first { $0.id == "empty-codex" }!, false)
        sendEvent(.claude, "UserPromptSubmit", session: "empty-claude")
        store.processEvents()
        store.markDeadSessions()
        XCTAssertTrue(store.sessions.contains { $0.id == "empty-codex" })
        XCTAssertEqual(store.sessions.first { $0.id == "empty-claude" }?.status, .working)

        // Quitting a session you hid doesn't bring it back.
        store.setHidden(store.data.sessions.first { $0.id == "used-agy" }!, true)
        sendEvent(.agy, "SessionEnd", session: "used-agy")
        store.processEvents()
        XCTAssertFalse(store.sessions.contains { $0.id == "used-agy" })

        // A session saved by an earlier version (no record of whether it was used) is left alone.
        var old = Session(id: "old", agent: .codex, machine: "m", folder: "/w", title: "t")
        old.status = .working
        store.data.sessions.append(old)
        store.setStatus(old, .stopped)
        XCTAssertTrue(store.sessions.contains { $0.id == "old" })
    }

    func test_P23_theLatestRequestIsKeptForTheCard() {
        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit", session: "c", payload: ["prompt": .string("Run the race test\n  and explain the results")])
        sendEvent(.codex, "UserPromptSubmit", session: "x", payload: ["prompt": .string("first")])
        sendEvent(.codex, "PreToolUse", session: "x", payload: ["tool_name": .string("Bash")])
        sendEvent(.codex, "UserPromptSubmit", session: "x", payload: ["prompt": .string("Find cheaper flights")])
        sendEvent(.agy, "PreInvocation", session: "a", payload: ["prompt": .string("Draw the turbine")])
        sendEvent(.agy, "PreInvocation", session: "a2")   // no request in the event: nothing is made up
        // A Claude project thread gets its requests in an envelope: only the person's words are kept.
        sendEvent(.claude, "UserPromptSubmit", session: "t", payload: ["prompt": .string(
            #"<wake reason="mention"><project id="p"><message from="human" id="m1">can you also add a test?<attachment kind="image"></attachment></message></project></wake>"#)])
        sendEvent(.claude, "UserPromptSubmit", session: "long", payload: ["prompt": .string(String(repeating: "word ", count: 100))])
        store.processEvents()
        func ask(_ id: String) -> String? { store.data.sessions.first { $0.id == id }?.lastAsk }
        XCTAssertEqual(ask("c"), "Run the race test and explain the results")
        XCTAssertEqual(ask("x"), "Find cheaper flights", "the latest one")
        XCTAssertEqual(ask("a"), "Draw the turbine")
        XCTAssertNil(ask("a2"))
        XCTAssertEqual(ask("t"), "can you also add a test?")
        XCTAssertEqual(ask("long")?.count, 201, "only its start is kept")
    }

    func test_P24_stoppedSessionsAreNeverHiddenForYouOnlyOfferedAfterTwoDays() {
        let store = Store(live: false)
        func add(_ id: String, _ status: SessionStatus, daysAgo: Double) {
            var s = Session(id: id, agent: .codex, machine: "m", folder: "/w", title: id)
            s.status = status
            s.statusSince = Date().addingTimeInterval(-daysAgo * 24 * 3600)
            store.data.sessions.append(s)
        }
        add("fresh", .stopped, daysAgo: 1)
        add("finished-long-ago", .finished, daysAgo: 9)
        XCTAssertFalse(store.attention.contains { $0.id.hasPrefix("stopped") }, "nothing has been stopped for two days yet")

        add("old1", .stopped, daysAgo: 3)
        add("old2", .stopped, daysAgo: 5)
        let item = store.attention.first { $0.id.hasPrefix("stopped") }
        XCTAssertEqual(item?.text, "2 sessions stopped for 2+ days")
        XCTAssertEqual(store.sessions.count, 4, "they stay until you click")

        // Show only points them out: nothing is hidden, and only the long-stopped ones are outlined.
        store.showLongStopped()
        XCTAssertEqual(store.markedStopped, ["old1", "old2"])
        XCTAssertEqual(store.showStoppedRequest, 1)
        XCTAssertEqual(store.sessions.count, 4)
        if case .longStopped? = item?.action {} else { XCTFail("the item has Show and Hide buttons; a click on it must not hide") }

        store.hideLongStopped()
        XCTAssertTrue(store.markedStopped.isEmpty)
        XCTAssertEqual(Set(store.sessions.map(\.id)), ["fresh", "finished-long-ago"])
        XCTAssertFalse(store.attention.contains { $0.id.hasPrefix("stopped") })
    }

    func test_P25_aNameYouGiveACardStays() {
        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit", session: "c", cwd: "/w/AgentFS",
                  payload: ["transcript_path": .string(TestEnv.home + "/.claude/projects/-w-AgentFS/c.jsonl")])
        store.processEvents()
        var s = store.data.sessions[0]
        s.title = "Sync run"            // what the pencil on the card saves
        store.update(s)
        TestEnv.write(#"{"type":"ai-title","aiTitle":"Claude's own name","sessionId":"c"}"# + "\n", to: TestEnv.home + "/.claude/projects/-w-AgentFS/c.jsonl")
        store.nameClaudeSessions()
        sendEvent(.claude, "Stop", session: "c", cwd: "/w/AgentFS")
        store.processEvents()
        XCTAssertEqual(store.data.sessions[0].title, "Sync run")
        XCTAssertEqual(store.data.sessions[0].renamed, true)
    }

    func test_P26_mainWindowRowsSortByTheColumnYouClick() {
        func make(_ id: String, _ status: SessionStatus, minutesAgo: Double, machine: String) -> Session {
            var s = Session(id: id, agent: .claude, machine: machine, folder: "/w/" + id, title: id.uppercased())
            s.status = status
            s.lastActivity = Date().addingTimeInterval(-minutesAgo * 60)
            return s
        }
        let rows = [make("b", .stopped, minutesAgo: 5, machine: "Mini"), make("a", .working, minutesAgo: 60, machine: "Cloud"),
                    make("c", .needsYou, minutesAgo: 600, machine: "MacBook"), make("d", .finished, minutesAgo: 1, machine: "Another")]
        func ids(_ order: KeyPathComparator<Session>) -> [String] { rows.sorted(using: [order]).map(\.id) }
        XCTAssertEqual(ids(.init(\.lastActivity, order: .reverse)), ["d", "b", "a", "c"], "newest activity first: how the table starts")
        XCTAssertEqual(ids(.init(\.statusRank)), ["c", "a", "d", "b"], "needs you, working, finished, stopped")
        XCTAssertEqual(ids(.init(\.sortTitle)), ["a", "b", "c", "d"])
        XCTAssertEqual(ids(.init(\.machine, order: .reverse)), ["b", "c", "a", "d"])
    }

    func test_P27_projectsKeepTheOrderYouDragThemInto() {
        let store = Store(live: false)
        let made = ["Zeta", "alpha", "Mid"].map { store.newProject(named: $0) }
        func names() -> [String] { store.orderedProjects.map(\.name) }
        XCTAssertEqual(names(), ["alpha", "Mid", "Zeta"], "A to Z until you drag one")

        store.moveProject(made[0].id, before: made[1].id)   // Zeta above alpha
        XCTAssertEqual(names(), ["Zeta", "alpha", "Mid"])
        store.moveProject(made[1].id, before: nil)          // alpha to the end
        XCTAssertEqual(names(), ["Zeta", "Mid", "alpha"])

        // A project made later goes after the ones you placed; among new ones, A to Z.
        store.newProject(named: "Beta")
        store.newProject(named: "Aardvark")
        XCTAssertEqual(names(), ["Zeta", "Mid", "alpha", "Aardvark", "Beta"])

        // The order is saved.
        XCTAssertEqual(Store(live: false).orderedProjects.map(\.name), names())
    }

    func test_P10_brokenLinesAreSkipped() {
        let store = Store(live: false)
        appendRaw(Data("not json at all".utf8))
        appendRaw(Data(#"{"agent":"claude","event":"Stop"}"#.utf8))   // missing fields
        sendEvent(.claude, "SessionStart", session: "good")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.map(\.id), ["good"])
    }

    func test_P11_claudeStatusLineRecordsLimits() {
        let store = Store(live: false)
        let reset5h = Date().addingTimeInterval(3600).timeIntervalSince1970.rounded()
        let event = HookEvent(agent: .claude, event: "StatusLine", time: Date(), payload: [
            "rate_limits": .object([
                "five_hour": .object(["used_percentage": .number(23.5), "resets_at": .number(reset5h)]),
                "seven_day": .object(["used_percentage": .number(41.2), "resets_at": .number(reset5h + 86400)]),
            ]),
        ], configDir: "/home/.claude")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        appendRaw(try! encoder.encode(event))
        store.processEvents()

        let usage = store.data.accounts.first?.usage ?? []
        XCTAssertEqual(usage.map(\.name), ["5-hour", "Weekly"])
        XCTAssertEqual(usage.first?.usedPercent, 23.5)
        XCTAssertEqual(usage.first?.resetsAt?.timeIntervalSince1970, reset5h)
        XCTAssertTrue(store.data.sessions.isEmpty, "a status line update is not a session")
    }

    func test_P12_allowFromThePopoverWritesTheDecision() throws {
        let store = Store(live: false)
        sendEvent(.claude, "PermissionRequest", payload: ["tool_name": .string("Bash")], decisionID: "3C966348-B7D3-4FE2-841A-CF97797982DA")
        store.processEvents()
        let session = try XCTUnwrap(store.data.sessions.first)
        XCTAssertEqual(session.pendingDecisionID, "3C966348-B7D3-4FE2-841A-CF97797982DA")

        store.answer(session, allow: true)
        let written = try String(contentsOf: Paths.decisions.appendingPathComponent("3C966348-B7D3-4FE2-841A-CF97797982DA"))
        XCTAssertEqual(written, "allow")
        XCTAssertEqual(store.data.sessions.first?.status, .working)
        XCTAssertNil(store.data.sessions.first?.pendingDecisionID)
    }

    func test_P13_removingAProjectRemovesItsSessions() {
        let store = Store(live: false)
        sendEvent(.claude, "SessionStart", session: "a", cwd: "/work/one")
        sendEvent(.claude, "SessionStart", session: "b", cwd: "/work/two")
        store.processEvents()
        let one = store.data.projects.first { $0.name == "one" }!
        store.remove(one)
        XCTAssertEqual(store.data.sessions.map(\.id), ["b"])
        XCTAssertEqual(store.data.projects.map(\.name), ["two"])
    }

    func test_P14_olderSavedFilesStillLoad() throws {
        // A data.json written before the optional "plan" and "usageAsOf" fields existed.
        let old = """
        {"projects":[],"sessions":[],"accounts":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","agent":"claude",
        "label":"Personal","email":"a@b.c","configDir":"/x","usage":[]}]}
        """
        try old.write(to: Paths.data, atomically: true, encoding: .utf8)
        let store = Store(live: false)
        XCTAssertEqual(store.data.accounts.first?.email, "a@b.c")
    }

    func test_P16_codexAppChatsWithoutAProjectShareOneProject() {
        let store = Store(live: false)
        sendEvent(.codex, "SessionStart", session: "a", cwd: TestEnv.home + "/Documents/Codex/2026-12-05/is-x20", configDir: "/cfg/codex")
        sendEvent(.codex, "SessionStart", session: "b", cwd: TestEnv.home + "/Documents/Codex/2026-12-06/fix-the-thing", configDir: "/cfg/codex")
        sendEvent(.codex, "SessionStart", session: "c", cwd: "/", configDir: "/cfg/codex")   // a Codex helper thread
        store.processEvents()

        XCTAssertEqual(store.data.sessions.count, 2, "the helper in / gets no card")
        XCTAssertEqual(Set(store.data.sessions.map(\.projectID)).count, 1)
        XCTAssertEqual(store.project(store.data.sessions.first?.projectID)?.name, "Codex chats")
    }

    func test_P17_hiddenSessionComesBackWhenActiveAgain() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop", session: "h")
        store.processEvents()
        store.setHidden(store.data.sessions[0], true)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.hiddenSessions.count, 1)

        sendEvent(.claude, "UserPromptSubmit", session: "h")
        store.processEvents()
        XCTAssertEqual(store.sessions.count, 1)
    }

    func test_P18_hidingAProjectHidesItsSessions() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop", session: "p")
        store.processEvents()
        store.setHidden(store.project(store.data.sessions[0].projectID)!, true)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func test_P19_sessionTrackedByHandKeepsTheStatusYouSet() {
        let store = Store(live: false)
        store.addManualSession(title: "Training run", agent: .codex, projectID: nil, machine: "hpc-login1",
                               folder: "/scratch/me/run", status: .working, note: "over ssh")
        store.markDeadSessions()
        store.refreshCodexSessions()
        let s = store.data.sessions[0]
        XCTAssertEqual(s.status, .working)
        XCTAssertEqual(s.machine, "hpc-login1")
        XCTAssertEqual(s.manual, true)
        XCTAssertNotEqual(s.hidden, true)
        store.setStatus(s, .finished)
        XCTAssertEqual(store.data.sessions[0].status, .finished)
    }

    func test_P20_aLongQuietWorkingSessionStaysWorking() {
        let store = Store(live: false)
        var quiet = Session(id: "quiet", agent: .agy, machine: "m", folder: "/w", title: "t")
        quiet.status = .working
        quiet.lastActivity = Date().addingTimeInterval(-5 * 3600)
        store.data.sessions = [quiet]
        store.markDeadSessions()
        XCTAssertEqual(store.data.sessions[0].status, .working, "only a real signal changes Working, never a timer")
    }

    func test_P21_attentionListsLowLimitsExpiredLoginsAndMissingHooks() throws {
        UserDefaults.standard.removeObject(forKey: "connectedAgents")
        defer { UserDefaults.standard.removeObject(forKey: "connectedAgents") }
        try FileManager.default.createDirectory(atPath: TestEnv.home + "/.claude", withIntermediateDirectories: true)
        let store = Store(live: false)
        var account = Account(agent: .claude, configDir: TestEnv.home + "/.claude")
        account.usage = [UsageWindow(name: "Weekly", usedPercent: 99, resetsAt: nil), UsageWindow(name: "5-hour", usedPercent: 20, resetsAt: nil)]
        store.data.accounts = [account]
        store.signInNeeded = [TestEnv.home + "/.codex-work"]
        let texts = store.attention.map(\.text)
        XCTAssertTrue(texts.contains { $0.contains("Weekly 99%") })
        XCTAssertFalse(texts.contains { $0.contains("5-hour") }, "limits with room left aren't listed")
        XCTAssertTrue(texts.contains { $0.contains("~/.codex-work") && $0.contains("expired") })
        XCTAssertFalse(texts.contains { $0.contains("isn't connected") }, "an agent the user never connected gets no alert")

        HookInstaller.setConnected(.claude, true)   // connected once, hooks gone since
        XCTAssertTrue(store.attention.map(\.text).contains("Claude isn't connected to AgentSignal anymore"))
    }

    func test_P22_opencodePluginPermissionShowsNeedsYou() {
        sendEvent(.opencode, "PermissionRequest", session: "ses_1", payload: ["tool_name": .string("bash")])
        let store = Store(live: false)
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first?.status, .needsYou)
        XCTAssertEqual(store.data.sessions.first?.waitingFor, "Allow bash?")
    }

    func test_P23_hiddenAttentionStaysHiddenUntilItChanges() {
        UserDefaults.standard.removeObject(forKey: "hiddenAttention")
        defer { UserDefaults.standard.removeObject(forKey: "hiddenAttention") }
        let store = Store(live: false)
        var account = Account(agent: .codex, configDir: "/x")
        account.usage = [UsageWindow(name: "Weekly", usedPercent: 100, resetsAt: Date().addingTimeInterval(1000))]
        store.data.accounts = [account]
        let item = store.attention.first { $0.text.contains("Weekly 100%") }!
        store.hideAttention(item)
        XCTAssertFalse(store.attention.contains { $0.text.contains("Weekly 100%") })
        store.data.accounts[0].usage[0].resetsAt = Date().addingTimeInterval(1000 + 5 * 3600)   // the next 5-hour window
        XCTAssertTrue(store.attention.contains { $0.text.contains("Weekly 100%") }, "a new window brings it back")
        store.data.accounts[0].usage[0].resetsAt = Date().addingTimeInterval(-60)
        XCTAssertFalse(store.attention.contains { $0.text.contains("Weekly 100%") }, "a limit that has reset is no longer an alert")
    }

    func test_P24_anExpiredCodexLoginIsNotAlsoAskedToApproveHooks() throws {
        let home = TestEnv.home + "/.codex-old"
        TestEnv.write("{}", to: home + "/auth.json")
        try HookInstaller.install(.codex)
        let store = Store(live: false)
        XCTAssertTrue(store.attention.contains { $0.text.contains("aren't approved") })
        store.signInNeeded = [home]
        XCTAssertFalse(store.attention.contains { $0.text.contains("aren't approved") })
        XCTAssertTrue(store.attention.contains { $0.text.contains("expired") })
    }

    func test_P25_aSessionThatStopsWorkingIsMarkedUnread() {
        UserDefaults.standard.set(false, forKey: "notifications")   // no real pop-ups from a test
        defer { UserDefaults.standard.removeObject(forKey: "notifications") }
        let store = Store(live: false)
        store.notificationsEnabled = true

        sendEvent(.claude, "UserPromptSubmit", session: "a")
        store.processEvents()
        XCTAssertTrue(store.unread.isEmpty, "starting to work is not news")

        sendEvent(.claude, "Stop", session: "a")
        store.processEvents()
        XCTAssertEqual(store.unread, ["a"], "working → finished gets a blue dot")

        store.unread = []   // you opened the popover
        sendEvent(.claude, "SessionEnd", session: "a")
        store.processEvents()
        XCTAssertTrue(store.unread.isEmpty, "finished → stopped is not news: it wasn't working")

        sendEvent(.claude, "UserPromptSubmit", session: "b")
        sendEvent(.claude, "PermissionRequest", session: "b", payload: ["tool_name": .string("Bash")])
        store.processEvents()
        XCTAssertEqual(store.unread, ["b"], "waiting for you always gets a dot")
    }


    func test_staleAnswerCannotApproveAnotherPrompt() throws {
        let store = Store(live: false)
        let first = UUID().uuidString, second = UUID().uuidString
        sendEvent(.claude, "PermissionRequest", decisionID: first)
        store.processEvents()
        let old = try XCTUnwrap(store.data.sessions.first)
        sendEvent(.claude, "PermissionRequest", decisionID: second)
        sendEvent(.claude, "PermissionResolved", decisionID: first)
        store.processEvents()
        store.answer(old, allow: true)
        XCTAssertEqual(store.data.sessions.first?.pendingDecisionID, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.decisions.appendingPathComponent(first).path))
        sendEvent(.claude, "PostToolUse")
        store.processEvents()
        XCTAssertNil(store.data.sessions.first?.pendingDecisionID)
    }

    func test_P26_unreadableDataIsKeptAsideNotOverwritten() throws {
        TestEnv.write("{ not json", to: Paths.data.path)
        let store = Store(live: false)
        store.save()
        let files = try FileManager.default.contentsOfDirectory(atPath: Paths.support.path)
        let aside = try XCTUnwrap(files.first { $0.hasPrefix("data-unreadable-") })
        XCTAssertEqual(try String(contentsOf: Paths.support.appendingPathComponent(aside)), "{ not json")
    }

    func test_P27_demoNeverReplacesYourRealData() {
        TestEnv.write("{ your data", to: Paths.data.path)
        var environment = ProcessInfo.processInfo.environment
        environment["AGENTSIGNAL_SUPPORT"] = nil   // as when you run it plainly
        XCTAssertEqual(runBinary(["demo"], environment: environment).code, 1)
        XCTAssertEqual(try String(contentsOf: Paths.data), "{ your data")

        // With its own folder it works, and writes only there.
        let demo = TestEnv.root.appendingPathComponent("demo")
        environment["AGENTSIGNAL_SUPPORT"] = demo.path
        XCTAssertEqual(runBinary(["demo"], environment: environment).code, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: demo.appendingPathComponent("data.json").path))
        XCTAssertEqual(try String(contentsOf: Paths.data), "{ your data")
    }
}
