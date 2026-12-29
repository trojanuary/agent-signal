import Foundation
import SQLite3

/// `AgentSignal check`: runs each online and on-disk check once, using your real logins, and prints
/// pass or fail with counts only. It never prints tokens, emails or account ids.
/// It's for your own Mac (scripts/test-live.sh); CI can't run it because it has no logins.
@MainActor
enum LiveCheck {
    static var failures = 0

    static func run() -> Never {
        print("AgentSignal live checks (your real logins; nothing secret is printed)\n")

        // Claude, once per login folder
        for (index, home) in HookInstaller.claudeHomes.enumerated() {
            let name = "login \(index + 1)"
            if let problem = Online.claudeLoginProblem(home: home) {
                report("Claude live usage and cloud sessions, \(name)", false, problem)
                continue
            }
            wait("Claude live usage, \(name)") { finish in
                Online.fetchClaudeUsage(home: home, now: true, refused: { finish(false, "Anthropic refused the sign-in") }) { windows in
                    finish(!windows.isEmpty, "\(windows.count) usage windows")
                }
            }
            wait("Claude cloud sessions, \(name)") { finish in
                Online.fetchClaudeCloudSessions(home: home, now: true) { sessions in
                    finish(true, "\(sessions.count) sessions")
                }
            }
            wait("Claude projects, \(name)") { finish in
                Online.fetchClaudeProjects(home: home, following: [], now: true) { projects in
                    finish(true, "\(projects.count) projects")
                } threads: { _, _, _ in }
            }
        }
        let appSessions = ClaudeApp.recentSessions(hours: 24 * 7)
        report("Claude app records (last 7 days)", true, "\(appSessions.count) sessions read")

        // Codex, once per login folder
        if Online.codexCLI == nil { report("Codex CLI", false, "not found") }
        // Folders are numbered, not named: a folder name like ~/.codex-<you> can hold your name.
        for (index, home) in HookInstaller.codexHomes.enumerated() {
            let name = "login \(index + 1)"
            wait("Codex live usage, \(name)") { finish in
                Online.fetchCodexLimits(home: home, now: true, done: { windows, plan in
                    finish(!windows.isEmpty, "\(windows.count) usage windows, plan \(Store.prettyPlan(plan))")
                })
            }
            wait("Codex cloud sessions, \(name)") { finish in
                Online.fetchCodexCloudSessions(home: home, waiting: [], now: true) { sessions, signInNeeded in
                    let count = { (status: SessionStatus) in sessions?.filter { $0.status == status }.count ?? 0 }
                    finish(sessions != nil, sessions == nil ? (signInNeeded ? "login refused" : "no answer")
                           : "\(sessions!.count) sessions, \(count(.working)) working, \(count(.needsYou)) waiting for you")
                }
            }
        }

        // Hooks and opencode
        for agent in AgentKind.allCases {
            report("\(agent.rawValue) hooks installed", HookInstaller.isInstalled(agent), "")
        }
        report("opencode database", true, "\(OpenCode.recentSessions(hours: 24 * 7)?.count ?? 0) sessions in the last 7 days")

        checkFileFormats()

        print(failures == 0 ? "\nAll checks passed." : "\n\(failures) checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    /// AgentSignal reads files that Claude Code, the Claude app, Codex and opencode write for themselves,
    /// with no promise they stay the same. These checks read your real files and fail when a field or
    /// table AgentSignal relies on is gone or has a value it doesn't know, so an update that changes
    /// them shows up here instead of as quietly wrong cards. Counts and field names only.
    private static func checkFileFormats() {
        print("\nFile formats AgentSignal reads")
        func json(_ path: String) -> [String: Any]? {
            FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        func files(_ dir: String, depth: Int, prefix: String = "", suffix: String = ".json") -> [String] {
            var paths = [dir]
            for _ in 0..<depth {
                paths = paths.flatMap { d in ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).map { d + "/" + $0 } }
            }
            return paths.filter { ($0 as NSString).lastPathComponent.hasPrefix(prefix) && $0.hasSuffix(suffix) }
        }

        // ~/.claude/sessions/<pid>.json: Remote Control copies, Esc, background jobs, session names.
        let running = files(Paths.home + "/.claude/sessions", depth: 1).compactMap { json($0) }
        let knownStatus: Set<String> = ["busy", "idle", "shell", "waiting"]
        let missing = running.filter { $0["sessionId"] as? String == nil || $0["pid"] as? Int == nil }.count
        let oddStatus = Set(running.compactMap { $0["status"] as? String }).subtracting(knownStatus)
        report("Claude Code session files (~/.claude/sessions)", missing == 0 && oddStatus.isEmpty,
               "\(running.count) files" + (missing > 0 ? ", \(missing) without sessionId or pid" : "")
               + (oddStatus.isEmpty ? "" : ", unknown status \(oddStatus.sorted())"))

        // The Claude app's Code tab records.
        let records = files(ClaudeApp.codeFolder, depth: 3, prefix: "local_").suffix(50).compactMap { json($0) }
        let noFields = records.filter { $0["sessionId"] == nil || $0["lastActivityAt"] == nil || ($0["cwd"] == nil && $0["sshConfig"] == nil) }.count
        report("Claude app Code tab records", noFields == 0,
               "\(records.count) read" + (noFields > 0 ? ", \(noFields) missing sessionId, lastActivityAt or cwd" : ""))
        let withoutCLI = records.filter { $0["cliSessionId"] == nil }.count
        if !records.isEmpty, withoutCLI == records.count { report("Claude app records name their Claude Code session", false, "none has cliSessionId") }

        // The Claude app's project list.
        let spaces = files(ClaudeApp.coworkFolder, depth: 3, suffix: "remote-session-spaces.json")   // <account>/<org>/file
        let spacesOK = spaces.allSatisfy { (json($0)?["entries"] as? [[String: Any]])?.allSatisfy { $0["sessionId"] is String } ?? false }
        report("Claude app project list", spacesOK, "\(spaces.count) files")

        // ~/.claude.json: Claude Code's saved copy of your limits.
        if let raw = FileManager.default.contents(atPath: Paths.home + "/.claude.json") {
            let hasCache = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any])?["cachedUsageUtilization"] != nil
            report("Claude Code's saved limits (~/.claude.json)", !hasCache || Store.parseClaudeCachedUsage(raw) != nil,
                   hasCache ? "read" : "none saved yet")
        }

        // Codex: its chat database and the limits in its logs.
        for (index, home) in HookInstaller.codexHomes.enumerated() {
            let db = files(home, depth: 1, prefix: "state_", suffix: ".sqlite").max()
            report("Codex chat database, login \(index + 1)", db.map { prepares($0, CodexThreads.query) } ?? false,
                   db == nil ? "no state_*.sqlite" : "")
            // Logs sit in sessions/<year>/<month>/<day>/, so the last names are the newest. A brand-new one
            // may not have limits yet, so any of the newest five counts.
            let newest = (FileManager.default.enumerator(atPath: home + "/sessions")?.compactMap { $0 as? String } ?? [])
                .filter { $0.hasSuffix(".jsonl") }.sorted().suffix(5)
            if !newest.isEmpty {
                let found = newest.contains { name in
                    (try? String(contentsOfFile: home + "/sessions/" + name, encoding: .utf8)).flatMap { Store.parseCodexLimits($0, now: .distantPast) } != nil
                }
                report("Codex limits in its newest logs, login \(index + 1)", found, found ? "" : "no rate_limits in the newest 5")
            }
        }

        // opencode's database.
        if FileManager.default.fileExists(atPath: OpenCode.database) {
            report("opencode database tables", prepares(OpenCode.database, OpenCode.query), "")
        }

        // Claude hooks include every event AgentSignal listens to (they update themselves at launch).
        if let settings = json(Paths.home + "/.claude/settings.json"), HookInstaller.isInstalled(.claude) {
            let hooks = settings["hooks"] as? [String: Any] ?? [:]
            let absent = HookInstaller.claudeEvents.filter { hooks[$0] == nil }
            report("Claude hooks cover every event", absent.isEmpty, absent.isEmpty ? "" : "missing \(absent)")
        }
    }

    /// True if the database still has the tables and columns the query needs.
    private static func prepares(_ path: String, _ query: String) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        return sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK
    }

    /// Starts a check and waits up to 25 seconds for its answer.
    private static func wait(_ name: String, _ start: (@escaping @MainActor (Bool, String) -> Void) -> Void) {
        var result: (Bool, String)?
        start { ok, detail in result = (ok, detail) }
        let deadline = Date().addingTimeInterval(25)
        while result == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let (ok, detail) = result ?? (false, "no answer in 25 seconds")
        report(name, ok, detail)
    }

    private static func report(_ name: String, _ ok: Bool, _ detail: String) {
        if !ok { failures += 1 }
        print("\(ok ? "✅" : "❌") \(name)\(detail.isEmpty ? "" : ": " + detail)")
    }
}
