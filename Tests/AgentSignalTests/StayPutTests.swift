import XCTest
import SQLite3
@testable import AgentSignal

/// Things that went wrong in real use, each as the rule it broke: what you removed or hid stays away,
/// statuses and times are true, usage numbers don't jump back, projects don't double, saved data survives.
@MainActor
final class StayPutTests: AgentSignalTestCase {
    let now = Date()
    override func setUp() {
        super.setUp()
        UserDefaults.standard.set(false, forKey: "notifications")
        MainActor.assumeIsolated { OpenCode.isRunning = { true } }
    }

    // MARK: Things that should stay the way you left them
    func test_Y01_removedCardStaysRemovedWhenClaudeSaysItIsIdle() {
        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit"); sendEvent(.claude, "Stop"); store.processEvents()
        store.remove(store.data.sessions[0])
        sendEvent(.claude, "Notification", payload: ["notification_type": .string("idle_prompt")]); store.processEvents()
        XCTAssertEqual(store.sessions.map { "\($0.title) \($0.status)" }, [])
    }
    func test_Y02_removedCardStaysRemovedWhenYouCloseTheTerminal() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop"); store.processEvents()
        store.remove(store.data.sessions[0])
        sendEvent(.claude, "SessionEnd"); store.processEvents()
        XCTAssertEqual(store.data.sessions.map { "\($0.title) \($0.status) hidden=\($0.hidden == true)" }, [])
    }
    func test_Y03_hiddenCardStaysHiddenWhenClaudeSaysItIsIdle() {
        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit"); sendEvent(.claude, "Stop"); store.processEvents()
        store.setHidden(store.data.sessions[0], true)
        sendEvent(.claude, "Notification", payload: ["notification_type": .string("idle_prompt")]); store.processEvents()
        XCTAssertEqual(store.sessions.count, 0)
    }
    func test_Y04_hiddenProjectStaysHiddenWhenYouQuitItsSession() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop"); store.processEvents()
        store.setHidden(store.data.projects[0], true)
        sendEvent(.claude, "SessionEnd"); store.processEvents()
        XCTAssertEqual(store.data.projects[0].hidden, true)
    }
    func test_Y05_removedOpencodeCardStaysRemoved() throws {
        try database([("a", now.addingTimeInterval(-60), now.addingTimeInterval(-60))])
        let store = Store(live: false); store.syncOpenCode()
        store.remove(store.data.sessions[0]); store.syncOpenCode()
        XCTAssertEqual(store.data.sessions.count, 0)
    }
    func test_Y06_opencodeCardYouMarkedStaysThatWay() throws {
        try database([("a", now.addingTimeInterval(-60), now.addingTimeInterval(-60))])
        let store = Store(live: false); store.syncOpenCode()
        store.setStatus(store.data.sessions[0], .stopped); store.syncOpenCode()
        XCTAssertEqual(store.data.sessions[0].status, .stopped)
    }
    func test_Y07_handTrackedOpencodeSessionKeepsItsStatus() throws {
        try database([("a", now.addingTimeInterval(-60), now.addingTimeInterval(-60))])
        let store = Store(live: false)
        store.addManualSession(title: "Remote job", agent: .opencode, projectID: nil, machine: "hpc", folder: "/scratch", status: .working, note: "")
        store.syncOpenCode()
        XCTAssertEqual(store.data.sessions.first { $0.manual == true }?.status, .working)
    }
    func test_Y08_removedUsageCardStaysRemoved() {
        try? FileManager.default.createDirectory(atPath: Paths.home + "/.claude", withIntermediateDirectories: true)
        let store = Store(live: false); store.discoverAccounts()
        XCTAssertEqual(store.data.accounts.count, 1)
        store.remove(store.data.accounts[0])
        sendEvent(.claude, "Stop", configDir: Paths.home + "/.claude"); store.processEvents()
        XCTAssertEqual(store.data.accounts.count, 0)
    }
    func test_Y09_hiddenAlertStaysHiddenWhenTheResetTimeWobbles() {
        defer { UserDefaults.standard.removeObject(forKey: "hiddenAttention") }
        let store = Store(live: false)
        var a = Account(agent: .claude, configDir: "/c")
        let hour = (now.timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 7200
        a.usage = [UsageWindow(name: "Weekly", usedPercent: 95, resetsAt: Date(timeIntervalSince1970: hour - 0.06))]
        store.data.accounts = [a]
        let item = store.attention.first { $0.text.contains("Weekly") }!
        store.hideAttention(item)
        store.data.accounts[0].usage[0].resetsAt = Date(timeIntervalSince1970: hour + 0.04)   // next answer from Anthropic
        XCTAssertNil(store.attention.first { $0.text.contains("Weekly") })
    }
    func test_Y10_limitPopupIsSentOnceWhenTheResetTimeWobbles() {
        UserDefaults.standard.removeObject(forKey: "limitAlertsSent")
        defer { UserDefaults.standard.removeObject(forKey: "limitAlertsSent") }
        let store = Store(live: false)
        var a = Account(agent: .claude, configDir: "/c")
        let hour = (now.timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 7200
        for wobble in [-0.06, 0.04] {
            a.usage = [UsageWindow(name: "Weekly", usedPercent: 95, resetsAt: Date(timeIntervalSince1970: hour + wobble))]
            store.data.accounts = [a]; store.checkLimitAlerts()
        }
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 1)
    }

    // MARK: Status that is wrong or stuck
    func test_Y11_claudeAppCardDoesNotStayWorkingAfterADayAway() {
        let store = Store(live: false)
        appRecord("x", hoursAgo: 0.05); store.syncClaudeApp()
        XCTAssertEqual(store.data.sessions.first?.status, .working)
        appRecord("x", hoursAgo: 30)      // the Mac was off for a day; the session went quiet soon after
        let again = reopened(store); again.syncClaudeApp(); again.settleOldClaudeAppCards()
        XCTAssertNotEqual(again.data.sessions.first?.status, .working)
    }
    func test_Y12_deletedClaudeAppSessionDoesNotStayWorking() {
        let store = Store(live: false)
        appRecord("x", hoursAgo: 0.05); store.syncClaudeApp()
        appRecord("y", hoursAgo: 0.05)
        try? FileManager.default.removeItem(atPath: ClaudeApp.codeFolder + "/a/o/local_x.json"); store.syncClaudeApp(); store.settleOldClaudeAppCards()
        XCTAssertNotEqual(store.data.sessions.first { $0.id == "x" }?.status, .working)
    }
    func test_Y13_cloudCardDoesNotStayWorkingAfterADayAway() {
        let store = Store(live: false)
        store.syncCloud([cloud("c", .working, hoursAgo: 0)], agent: .claude, home: "/c")
        store.syncCloud([cloud("c", .finished, hoursAgo: 30)], agent: .claude, home: "/c")
        XCTAssertNotEqual(store.data.sessions[0].status, .working)
    }
    func test_Y14_escOnAPermissionPromptClearsNeedsYou() {
        let store = Store(live: false)
        sendEvent(.claude, "PermissionRequest", payload: ["tool_name": .string("Bash")], pid: getpid()); store.processEvents()
        running("s1", "idle", at: Date().addingTimeInterval(5))
        store.mergeDuplicates()
        XCTAssertNotEqual(store.data.sessions[0].status, .needsYou)
    }
    func test_Y15_compactDoesNotLeaveAnIdleSessionStarting() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop"); sendEvent(.claude, "PreCompact", payload: ["trigger": .string("manual")])
        sendEvent(.claude, "SessionStart", payload: ["source": .string("compact")]); store.processEvents()
        running("s1", "idle", at: Date().addingTimeInterval(5)); store.mergeDuplicates()
        XCTAssertEqual(store.data.sessions[0].status, .finished)
    }
    func test_Y16_autoCompactInTheMiddleStaysWorking() {
        let store = Store(live: false)
        sendEvent(.claude, "PreToolUse"); sendEvent(.claude, "PreCompact", payload: ["trigger": .string("auto")])
        sendEvent(.claude, "SessionStart", payload: ["source": .string("compact")]); store.processEvents()
        XCTAssertEqual(store.data.sessions[0].status, .working)
    }
    func test_Y17_permissionCardKeepsItsCommandAndButtons() {
        let store = Store(live: false)
        let id = UUID().uuidString
        sendEvent(.claude, "PermissionRequest", payload: ["tool_name": .string("Bash"), "tool_input": .object(["command": .string("rm -r build")])], decisionID: id)
        store.processEvents()
        let text = store.data.sessions[0].waitingFor
        sendEvent(.claude, "Notification", payload: ["notification_type": .string("permission_prompt"), "message": .string("Claude needs your permission to use Bash")])
        store.processEvents()
        XCTAssertEqual(store.data.sessions[0].waitingFor, text)
        XCTAssertEqual(store.data.sessions[0].pendingDecisionID, id, "Allow / Deny still there")
    }
    func test_Y18_aSecondQuestionWakesASnoozedCard() {
        let store = Store(live: false)
        sendEvent(.claude, "PermissionRequest", payload: ["tool_name": .string("Bash")]); store.processEvents()
        store.data.sessions[0].statusSince = now.addingTimeInterval(-600)
        let key = Store.snoozeKey(store.data.sessions[0]); store.snooze(key, until: now.addingTimeInterval(3600))
        defer { store.unsnooze(key) }
        sendEvent(.claude, "PermissionRequest", payload: ["tool_name": .string("Write")]); store.processEvents()
        XCTAssertNil(store.snoozedUntil(Store.snoozeKey(store.data.sessions[0])))
    }
    func test_Y19_timesAreWhenItHappenedNotWhenTheAppOpened() {
        event("Stop", at: now.addingTimeInterval(-3 * 86400)); let store = Store(live: false); store.processEvents()
        XCTAssertLessThan(store.data.sessions[0].statusSince, now.addingTimeInterval(-86400))
    }
    func test_Y20_aQuestionInAHiddenProjectShowsIt() {
        let store = Store(live: false); store.notificationsEnabled = true
        store.syncCloud([cloud("c", .working, hoursAgo: 0)], agent: .claude, home: "/c")
        store.setHidden(store.data.projects[0], true); store.unread = []
        store.syncCloud([cloud("c", .needsYou, hoursAgo: 0)], agent: .claude, home: "/c")
        XCTAssertEqual(store.sessions.count, 1, "it needs you, so the card is there to find")
    }

    // MARK: Usage numbers
    func test_Y21_fableLineSurvivesAStatusLineUpdate() {
        let store = Store(live: false)
        var a = Account(agent: .claude, configDir: "/cfg/claude")
        a.usage = ["5-hour", "Weekly", "Weekly Fable"].map { UsageWindow(name: $0, usedPercent: 50, resetsAt: now.addingTimeInterval(9000)) }
        store.data.accounts = [a]
        statusLine(fiveHour: 51); store.processEvents()
        XCTAssertEqual(store.data.accounts[0].usage.map(\.name), ["5-hour", "Weekly", "Weekly Fable"])
    }
    func test_Y22_anIdleTerminalsOldNumbersDoNotReplaceNewerOnes() {
        let store = Store(live: false)
        statusLine(fiveHour: 80); store.processEvents()
        statusLine(fiveHour: 20); store.processEvents()    // same window, from a terminal that sat idle
        XCTAssertEqual(store.data.accounts[0].usage.first?.usedPercent, 80)
    }

    // MARK: Projects
    func test_Y23_renamedProjectGetsNewCloudSessions() {
        let store = Store(live: false)
        store.syncCloud([cloud("c1", .working, hoursAgo: 0)], agent: .claude, home: "/c")
        var p = store.data.projects[0]; p.name = "My app"; store.update(p)
        store.syncCloud([cloud("c1", .working, hoursAgo: 0), cloud("c2", .working, hoursAgo: 0)], agent: .claude, home: "/c")
        XCTAssertEqual(store.data.projects.map(\.name), ["My app"])
    }
    func test_Y24_twoReposWithTheSameNameStayApart() {
        let store = Store(live: false)
        store.syncCloud([cloud("c1", .working, hoursAgo: 0, repo: "alice/app"), cloud("c2", .working, hoursAgo: 0, repo: "bob/app")], agent: .claude, home: "/c")
        XCTAssertEqual(store.data.projects.count, 2)
    }
    func test_Y25_sameFolderInAnotherCaseIsOneProject() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop", session: "a", cwd: "/Users/me/Code/App"); sendEvent(.claude, "Stop", session: "b", cwd: "/Users/me/code/app"); store.processEvents()
        XCTAssertEqual(store.data.projects.count, 1)
    }
    func test_Y26_cloudAndLocalSessionsOfARepoShareOneProject() {
        let store = Store(live: false)
        store.syncCloud([cloud("c1", .working, hoursAgo: 0, repo: "alice/app")], agent: .claude, home: "/c")
        sendEvent(.claude, "Stop", cwd: "/Users/me/code/app"); store.processEvents()
        XCTAssertEqual(store.data.projects.count, 1, "\(store.data.projects.map(\.name))")
    }
    func test_Y27_worktreeOfAProjectJoinsIt() throws {
        let home = String(cString: realpath(Paths.home, nil))   // git writes /private/var for /var
        let repo = home + "/code/app", tree = home + "/code/app-feature"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        shell("cd '\(repo)' && git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x && git worktree add -q '\(tree)'")
        let store = Store(live: false)
        for (id, folder) in [("a", repo), ("b", tree)] {   // the helper itself reads .git
            runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"Stop","session_id":"\#(id)","cwd":"\#(folder)"}"#)
        }
        store.processEvents()
        XCTAssertEqual(store.data.projects.count, 1, "\(store.data.projects.map(\.name))")
    }

    // MARK: Data safety
    func test_Y28_oneBadByteDoesNotLoseTheOtherEvents() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop", session: "a"); appendRaw(Data([0x7B, 0xFF, 0xFE])); sendEvent(.claude, "Stop", session: "b"); store.processEvents()
        XCTAssertEqual(store.data.sessions.count, 2)
    }
    func test_Y29_eventsLeftByACrashAreRead() throws {
        sendEvent(.claude, "Stop", session: "a")
        try FileManager.default.moveItem(at: Paths.events, to: Paths.support.appendingPathComponent("events.processing"))
        sendEvent(.claude, "Stop", session: "b")
        let store = Store(live: false); store.processEvents(); store.processEvents()   // the new ones a second later
        XCTAssertEqual(Set(store.data.sessions.map(\.id)), ["a", "b"])
    }
    func test_Y30_oneUnknownValueDoesNotEmptyTheWholeList() throws {
        let store = Store(live: false)
        for i in 0..<5 { sendEvent(.claude, "Stop", session: "s\(i)") }
        store.processEvents(); store.save()
        var text = try String(contentsOf: Paths.data)
        text = text.replacingOccurrences(of: "\"finished\"", with: "\"paused\"", range: text.range(of: "\"finished\""))
        try text.write(to: Paths.data, atomically: true, encoding: .utf8)
        XCTAssertEqual(Store(live: false).data.sessions.count, 4, "a newer version's status, after going back a version")
    }

    // MARK: What does bring a card back
    func test_Y31_aNewRequestBringsBackARemovedCard() {
        let store = Store(live: false)
        for agent in [AgentKind.claude, .codex, .agy] {
            let id = agent.rawValue
            sendEvent(agent, "Stop", session: id); store.processEvents()
            store.remove(store.data.sessions.first { $0.id == id }!)
            sendEvent(agent, agent == .agy ? "PreInvocation" : "UserPromptSubmit", session: id); store.processEvents()
            XCTAssertEqual(store.sessions.first { $0.id == id }?.status, .working)
            XCTAssertFalse(store.wasRemoved(id))
        }
    }
    func test_Y32_aHiddenCardComesBackWhenItNeedsYou() {
        let store = Store(live: false)
        sendEvent(.claude, "UserPromptSubmit"); store.processEvents()
        store.setHidden(store.data.sessions[0], true)
        sendEvent(.claude, "PreToolUse"); sendEvent(.claude, "Stop"); store.processEvents()
        XCTAssertEqual(store.sessions.count, 0, "the rest of that turn doesn't bring it back")
        store.setHidden(store.data.projects[0], true)
        sendEvent(.claude, "PermissionRequest", payload: ["tool_name": .string("Bash")]); store.processEvents()
        XCTAssertEqual(store.sessions.count, 1, "a question does, also out of a hidden project")
    }
    func test_Y33_agentsThatReportEveryStepStayAwayUntilTheTurnEnds() {
        let store = Store(live: false)
        for remove in [true, false] {
            let id = remove ? "removed" : "hidden"
            sendEvent(.agy, "PreInvocation", session: id); store.processEvents()
            let card = store.data.sessions.first { $0.id == id }!
            if remove { store.remove(card) } else { store.setHidden(card, true) }
            sendEvent(.agy, "PreInvocation", session: id); store.processEvents()
            XCTAssertFalse(store.sessions.contains { $0.id == id }, "the next step of the same turn")
            sendEvent(.agy, "Stop", session: id); sendEvent(.agy, "PreInvocation", session: id); store.processEvents()
            XCTAssertTrue(store.sessions.contains { $0.id == id }, "your next request")
        }
    }
    func test_Y34_aCloudCardHiddenWhileWorkingStaysHiddenWhenItFinishes() {
        let store = Store(live: false)
        store.syncCloud([cloud("c", .working, hoursAgo: 0.1)], agent: .claude, home: "/c")
        store.setHidden(store.data.sessions[0], true)
        store.syncCloud([cloud("c", .finished, hoursAgo: 0)], agent: .claude, home: "/c")
        XCTAssertEqual(store.sessions.count, 0)
        XCTAssertEqual(store.data.sessions[0].status, .finished)
        store.syncCloud([cloud("c", .working, hoursAgo: 0)], agent: .claude, home: "/c")
        XCTAssertEqual(store.sessions.count, 1, "a new turn")
    }
    func test_Y35_addingARemovedAccountByHandBringsItsUsageBack() {
        let store = Store(live: false)
        sendEvent(.claude, "Stop"); store.processEvents()
        let account = store.data.accounts[0]
        store.remove(account)
        store.update(Account(agent: .claude, configDir: account.configDir))
        sendEvent(.claude, "Stop"); store.processEvents()
        XCTAssertEqual(store.data.accounts.count, 1)
        XCTAssertEqual(store.data.sessions[0].accountID, store.data.accounts[0].id)
    }

    // MARK: Small rules
    func test_Y36_aTurnThatEndedOnAnErrorStillNeedsYouWhenIdle() {
        let store = Store(live: false)
        sendEvent(.claude, "StopFailure", pid: getpid()); store.processEvents()
        running("s1", "idle", at: Date().addingTimeInterval(5)); store.mergeDuplicates()
        XCTAssertEqual(store.data.sessions[0].status, .needsYou)
    }
    func test_Y37_aNewWindowReplacesUsageAndAnOlderOneDoesNot() {
        let store = Store(live: false)
        statusLine(fiveHour: 80); store.processEvents()
        statusLine(fiveHour: 5, resetsIn: 9000 + 5 * 3600); store.processEvents()
        XCTAssertEqual(store.data.accounts[0].usage.first?.usedPercent, 5)
        statusLine(fiveHour: 90); store.processEvents()
        XCTAssertEqual(store.data.accounts[0].usage.first?.usedPercent, 5)
    }
    func test_Y38_repoNamesAreReadFromAnyKindOfAddress() {
        for url in ["git@github.com:acme/app.git", "https://github.com/acme/app", "ssh://git@github.com/acme/app.git", "acme/app"] {
            XCTAssertEqual(GitRepo.ownerAndName(url), "acme/app")
        }
        XCTAssertNil(GitRepo(folder: TestEnv.home), "not a repo")
    }
    func test_Y39_machineNamesAreShortOnCards() {
        XCTAssertEqual(shortMachine("login1.cluster.university.edu"), "login1")
        XCTAssertEqual(shortMachine("10.0.12.7"), "10.0.12.7")
        XCTAssertEqual(shortMachine("MacBook Pro"), "MacBook Pro")
        XCTAssertEqual(shortMachine("a-very-long-machine-name-indeed").count, 22)
    }
    func test_Y40_codexFindsNodeNextToItself() {
        let path = Online.codexEnvironment(cli: "/Users/me/.nvm/versions/node/v22.1.0/bin/codex", home: "/c")["PATH"] ?? ""
        XCTAssertTrue(path.hasPrefix("/Users/me/.nvm/versions/node/v22.1.0/bin:"))
        XCTAssertTrue(path.contains("/opt/homebrew/bin"))
    }

    // MARK: Helpers
    private func reopened(_ store: Store) -> Store { store.save(); return Store(live: false) }
    private func shell(_ c: String) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", c]; try! p.run(); p.waitUntilExit() }
    private func cloud(_ id: String, _ status: SessionStatus, hoursAgo: Double, repo: String = "acme/web") -> Online.CloudSession {
        let t = Date().addingTimeInterval(-hoursAgo * 3600)
        return .init(id: id, title: id, repo: repo, status: status, created: t, lastActivity: t)
    }
    private func appRecord(_ id: String, hoursAgo: Double) {
        let t = Date().addingTimeInterval(-hoursAgo * 3600), path = ClaudeApp.codeFolder + "/a/o/local_\(id).json"
        TestEnv.write(#"{"sessionId":"local_\#(id)","cliSessionId":"\#(id)","cwd":"/w/\#(id)","title":"T","lastActivityAt":\#(t.timeIntervalSince1970 * 1000)}"#, to: path)
        try! FileManager.default.setAttributes([.modificationDate: t], ofItemAtPath: path)
    }
    private func running(_ id: String, _ status: String, at: Date) {
        TestEnv.write(#"{"pid":\#(getpid()),"sessionId":"\#(id)","status":"\#(status)","statusUpdatedAt":\#(at.timeIntervalSince1970 * 1000)}"#, to: Paths.home + "/.claude/sessions/1.json")
    }
    private func event(_ name: String, at: Date) {
        appendRaw(Data(#"{"agent":"claude","event":"\#(name)","time":\#(at.timeIntervalSince1970),"payload":{"hook_event_name":"\#(name)","session_id":"old","cwd":"/w/a"},"configDir":"/c"}"#.utf8))
    }
    private func statusLine(fiveHour: Double, resetsIn: Double = 9000) {
        let resets = (now.timeIntervalSince1970 + resetsIn).rounded()
        appendRaw(Data(#"{"agent":"claude","event":"StatusLine","time":\#(Date().timeIntervalSince1970),"payload":{"rate_limits":{"five_hour":{"used_percentage":\#(fiveHour),"resets_at":\#(resets)},"seven_day":{"used_percentage":50,"resets_at":\#(resets)}}},"configDir":"/cfg/claude"}"#.utf8))
    }
    private func database(_ rows: [(String, Date, Date?)]) throws {
        try FileManager.default.createDirectory(atPath: OpenCode.configDir, withIntermediateDirectories: true)
        var db: OpaquePointer?; sqlite3_open(OpenCode.database, &db); defer { sqlite3_close(db) }
        sqlite3_exec(db, "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER, time_idle INTEGER, time_archived INTEGER);", nil, nil, nil)
        for (id, updated, idle) in rows {
            let ms = { (d: Date) in Int64(d.timeIntervalSince1970 * 1000) }
            sqlite3_exec(db, "INSERT INTO session_v2 VALUES ('\(id)', NULL, '/work/\(id)', 'T', \(ms(updated)), \(ms(updated)), \(idle.map { String(ms($0)) } ?? "NULL"), NULL);", nil, nil, nil)
        }
    }
}
