import SQLite3
import XCTest
@testable import AgentSignal

/// For tests that replay a story step by step: an agent does something, AgentSignal reads it, you click
/// something, time passes, the app restarts, the agent does something else. Each step checks the cards.
///
///     claude("UserPromptSubmit", ask: "Fix the login bug"); tick()
///     expect("app: working")
///     claude("PermissionRequest", tool: "Bash", input: "npm test"); tick()
///     expect("app: needsYou (Allow Bash: npm test?)")
@MainActor
class ReplayTestCase: AgentSignalTestCase {
    var store: Store!
    private static let settings = ["hiddenAttention", "limitAlertsSent", "snoozed", "stoppedReminder", "hidEmptyClaudeSessions",
                                   "limitAlerts", "removedSessions", "knownClaudeProjectSessions", "setupDone", "connectedAgents"]

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            Self.settings.forEach(UserDefaults.standard.removeObject)
            UserDefaults.standard.set(false, forKey: "notifications")   // the test runner may not post pop-ups; `unread` shows them
            OpenCode.isRunning = { true }
            store = Store(live: false)
            store.notificationsEnabled = true
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated { Self.settings.forEach(UserDefaults.standard.removeObject) }
        super.tearDown()
    }

    // MARK: The app

    /// Everything the running app does within a minute, in the timer's order, except going online.
    func tick() {
        store.processEvents()
        store.syncOpenCode()
        store.markDeadSessions()
        store.syncClaudeApp()
        store.nameClaudeSessions()
        store.settleOldClaudeAppCards()
        store.expireSnoozes()
        store.forgetHiddenAlerts()
        store.syncClaudeProjects()
        store.checkLimitAlerts()
        store.followClaudeLogins()
        store.refreshCodexUsage()
        store.refreshCodexSessions()
        store.readClaudeCachedUsage()
    }

    /// Quits and reopens the app: what isn't saved is gone, and it does what it does at launch.
    func restart() {
        store.save()
        store = Store(live: false)
        store.moveListsFromSettings()
        store.processEvents()
        store.syncClaudeProjects()
        store.nameClaudeSessions()
        store.hideOldEmptySessions()
        store.fixHomeProject()
        store.mergeUnsorted()
        store.followClaudeLogins()
        store.refreshCodexUsage()
        store.refreshCodexSessions()
        store.readClaudeCachedUsage()
        store.notificationsEnabled = true
    }

    /// Makes everything the app remembers this much older. Fake files (Claude app records, opencode rows…)
    /// keep their times: write them again with the age you want. Limits' reset times move too.
    func letTimePass(hours: Double) {
        let by = -hours * 3600
        var data = store.data, snoozes = store.snoozes
        for i in data.sessions.indices {
            let oldKey = Store.snoozeKey(data.sessions[i])
            data.sessions[i].statusSince += by
            data.sessions[i].lastActivity += by
            data.sessions[i].started += by
            if let until = snoozes.removeValue(forKey: oldKey) { snoozes[Store.snoozeKey(data.sessions[i])] = until }
        }
        for i in data.accounts.indices {
            data.accounts[i].usageAsOf? += by
            data.accounts[i].usageUpdated? += by
            for j in data.accounts[i].usage.indices { data.accounts[i].usage[j].resetsAt? += by }
        }
        store.data = data
        store.snoozes = snoozes.mapValues { $0 + by }
    }

    // MARK: What you see

    /// The cards in the lists, A to Z: "title: status", plus what it waits for: "app: needsYou (Allow Bash: ls?)".
    var cards: [String] {
        store.sessions.map { s in "\(s.title): \(s.status.rawValue)" + (s.waitingFor.map { " (\($0))" } ?? "") }.sorted()
    }

    /// Checks the whole list of cards. No arguments: the list is empty.
    func expect(_ expected: String..., because: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(cards, expected.sorted(), because, file: file, line: line)
    }

    func card(_ id: String) -> Session? { store.data.sessions.first { $0.id == id } }
    func project(of id: String) -> String? { store.project(card(id)?.projectID)?.name }

    // MARK: What agents do

    /// One hook event, as the hook helper queues it. `ask` is your request, `tool` and `input` what it wants to run.
    func hook(_ agent: AgentKind, _ name: String, _ session: String, folder: String, ask: String? = nil, tool: String? = nil,
              input: String? = nil, minutesAgo: Double = 0, pid: Int32? = nil, app: String? = nil, terminal: String? = nil,
              configDir: String, decision: String? = nil, more: [String: String] = [:]) {
        var payload = more
        payload["hook_event_name"] = name
        payload["session_id"] = session
        payload["cwd"] = folder
        payload["askPreview"] = ask
        payload["tool_name"] = tool
        payload["tool_input"] = input
        let event = HookEvent(agent: agent, event: name, time: Date() - minutesAgo * 60, payload: payload.mapValues { .string($0) },
                              agentPid: pid, tty: terminal == nil ? nil : "/dev/ttys001", bundleID: app, termProgram: terminal,
                              configDir: configDir, decisionID: decision)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        appendRaw(try! encoder.encode(event))
    }

    func claude(_ name: String, _ session: String = "s1", folder: String = "/work/app", ask: String? = nil, tool: String? = nil,
                input: String? = nil, minutesAgo: Double = 0, pid: Int32? = nil, app: String? = nil, decision: String? = nil,
                more: [String: String] = [:]) {
        hook(.claude, name, session, folder: folder, ask: ask, tool: tool, input: input, minutesAgo: minutesAgo, pid: pid, app: app,
             terminal: app == nil ? "Apple_Terminal" : nil, configDir: Paths.home + "/.claude", decision: decision, more: more)
    }

    func codex(_ name: String, _ session: String = "x1", folder: String = "/work/app", ask: String? = nil, tool: String? = nil,
               input: String? = nil, minutesAgo: Double = 0, pid: Int32? = nil, home: String = ".codex", decision: String? = nil,
               more: [String: String] = [:]) {
        hook(.codex, name, session, folder: folder, ask: ask, tool: tool, input: input, minutesAgo: minutesAgo, pid: pid,
             terminal: "Apple_Terminal", configDir: Paths.home + "/" + home, decision: decision, more: more)
    }

    /// A program that keeps running until the test ends or you call `terminate()`. Its number stands for an agent's.
    func process() -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["600"]
        try! p.run()
        addTeardownBlock { if p.isRunning { p.terminate() } }
        return p
    }

    // MARK: Files other apps keep

    /// Claude Code's own file about a running session: "busy" or "idle", and since when.
    func claudeSays(_ status: String, _ session: String = "s1", pid: Int32 = getpid(), secondsFromNow: Double = 1, more: String = "") {
        let at = (Date().timeIntervalSince1970 + secondsFromNow) * 1000
        TestEnv.write(#"{"pid":\#(pid),"sessionId":"\#(session)","status":"\#(status)","statusUpdatedAt":\#(at)\#(more)}"#,
                      to: Paths.home + "/.claude/sessions/\(pid).json")
    }

    /// The Claude app's record of a Code tab session. `more` is extra JSON fields, starting with a comma.
    func claudeApp(_ id: String, title: String = "", folder: String = "/work/app", minutesAgo: Double = 0, more: String = "") {
        let at = Date() - minutesAgo * 60, path = ClaudeApp.codeFolder + "/a/o/local_\(id).json"
        TestEnv.write(#"{"sessionId":"local_\#(id)","cliSessionId":"\#(id)","cwd":"\#(folder)","title":"\#(title)","lastActivityAt":\#(at.timeIntervalSince1970 * 1000)\#(more)}"#,
                      to: path)
        try! FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: path)
    }
    /// For `more`: the app's note after a finished turn. category: "completed", "need_input", "blocked"…
    func turnSummary(_ category: String, _ detail: String = "") -> String {
        #","lastAssistantUuid":"u","postTurnSummaryFor":"u","postTurnSummary":{"status_category":"\#(category)","status_detail":"\#(detail)"}"#
    }

    /// opencode's database with exactly these sessions. `busy`: still working on a turn.
    func opencode(_ rows: [(id: String, folder: String, busy: Bool, minutesAgo: Double)]) {
        try? FileManager.default.createDirectory(atPath: OpenCode.configDir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: OpenCode.database)
        sql(OpenCode.database, "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER, time_idle INTEGER, time_archived INTEGER)")
        for r in rows {
            let ms = Int64((Date().timeIntervalSince1970 - r.minutesAgo * 60) * 1000)
            sql(OpenCode.database, "INSERT INTO session_v2 VALUES ('\(r.id)', NULL, '\(r.folder)', '\(r.id)', \(ms - 60_000), \(ms), \(r.busy ? "NULL" : String(ms)), NULL)")
        }
    }

    /// Codex's list of chats. source: "cli", "vscode", or one with "subagent" or "guardian" for a helper.
    func codexChat(_ id: String, title: String, project: String? = nil, source: String = "vscode", home: String = ".codex") {
        let path = Paths.home + "/\(home)/state_5.sqlite"
        try? FileManager.default.createDirectory(atPath: Paths.home + "/" + home, withIntermediateDirectories: true)
        sql(path, "CREATE TABLE IF NOT EXISTS threads (id TEXT PRIMARY KEY, title TEXT, name TEXT, source TEXT, project_id TEXT)")
        sql(path, "CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY, name TEXT)")
        if let project { sql(path, "INSERT OR REPLACE INTO projects VALUES ('p-\(project)', '\(project)')") }
        sql(path, "INSERT OR REPLACE INTO threads VALUES ('\(id)', '\(title)', NULL, '\(source)', \(project.map { "'p-\($0)'" } ?? "NULL"))")
    }

    /// A Codex login. plan: "pro", "plus", "free", "team", "business"…
    func codexLogin(_ email: String, plan: String, home: String = ".codex") {
        let claims = Data(#"{"email":"\#(email)","https://api.openai.com/auth":{"chatgpt_plan_type":"\#(plan)"}}"#.utf8).base64EncodedString()
        TestEnv.write(#"{"tokens":{"id_token":"x.\#(claims).y"}}"#, to: Paths.home + "/\(home)/auth.json")
    }

    /// A Codex session log ending in this reading of its limits. Returns its path (the hook's transcript_path).
    @discardableResult
    func codexLog(_ name: String, plan: String, used: Double, minutes: Int = 10080, resetsInHours: Double = 48,
                  readMinutesAgo: Double = 0, day: String = "2026/12/20", home: String = ".codex") -> String {
        let time = ISO8601DateFormatter.withFractions.string(from: Date() - readMinutesAgo * 60)
        let path = Paths.home + "/\(home)/sessions/\(day)/rollout-\(name).jsonl"
        TestEnv.write(#"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":\#(minutes),"resets_at":\#(Int(Date().timeIntervalSince1970 + resetsInHours * 3600))},"plan_type":"\#(plan)"}}}"# + "\n",
                      to: path)
        return path
    }

    /// One row of the list of cloud sessions, for `store.syncCloud([...], agent:home:)`.
    func cloud(_ id: String, _ status: SessionStatus, title: String? = nil, repo: String = "acme/web", minutesAgo: Double = 0,
               report: String = "") -> Online.CloudSession {
        let at = Date() - minutesAgo * 60
        var session = Online.CloudSession(id: id, title: title ?? id, repo: repo, status: status, created: at, lastActivity: at)
        session.report = report
        return session
    }

    func sql(_ database: String, _ statement: String) {
        var db: OpaquePointer?
        sqlite3_open(database, &db)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, statement, nil, nil, nil), SQLITE_OK, statement)
    }
}
