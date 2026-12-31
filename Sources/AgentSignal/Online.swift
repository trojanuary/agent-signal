import CryptoKit
import Foundation

/// Everything AgentSignal sends over the network is in this file, and a test fails if networking
/// appears anywhere else. Each request only reads: all are GETs, except the one that listens to a Codex
/// cloud session, which has to be a POST. The ones to Anthropic and Codex are made
/// the same way the agent's own app or CLI makes them, with the login that app already has. The one
/// to GitHub has no login:
///
///     GET https://api.anthropic.com/api/oauth/usage    Claude limits (what Claude Code's /usage asks)
///     GET https://api.anthropic.com/v1/code/sessions   Claude cloud sessions (what the Claude app's Code tab lists)
///     GET https://api.anthropic.com/v1/code/sessions/<id>   one Claude project thread, which that list leaves out
///     GET https://api.anthropic.com/v1/code/channels        your Claude projects, and
///     GET https://api.anthropic.com/v1/code/channels/<id>/timeline   the threads of one that was busy in the last day
///     GET https://api.github.com/repos/trojanuary/agent-signal/releases/latest   is there a newer AgentSignal?
///                                                      (and that release's DMG, when you click the update badge)
///     codex app-server  (account/rateLimits/read)      Codex limits, asked through Codex's own
///                                                      app server, the way the Codex app asks
///     codex cloud list --json                          Codex cloud tasks, asked through Codex's own
///                                                      CLI. Codex 0.175 and later no longer have it
///     GET  https://codex-cloud-backend.chatgpt.com/v1/threads            Codex cloud sessions, and
///     POST https://codex-cloud-backend.chatgpt.com/…ThreadService/Attach  whether one is waiting for you.
///                                                      Only if you turn on "Codex cloud sessions" (off by
///                                                      default): these two send Codex's login to OpenAI
///
/// - The Claude Code login is read from the macOS keychain item "Claude Code-credentials" (or
///   ~/.claude/.credentials.json) for each request, and never saved, logged or sent anywhere else.
///   It is never refreshed or changed. If it has expired, we wait until Claude Code renews it.
///   A second login has its own folder and keychain item (see Logins.swift). Each login is asked on its own.
/// - A hard refresh (hold or right-click ↻) runs Claude Code and Codex once, so that they renew their own logins:
///   `claude -p /usage`, and "account/read" asked of `codex app-server`. Neither sends a message to a model.
///   At most once a minute. On its own at most every 2 hours, when a token ran out while a cloud session of
///   that login was going (see Store.renewForCloudCards).
/// - Limits: at most every 10 minutes on its own. Cloud sessions: at most every 2 minutes. Updates: every hour.
///   The ↻ button can ask sooner, but never more than every 30 seconds. After a
///   "too many requests" answer each request waits an hour.
/// - The Codex login is read from ~/.codex/auth.json in the same way, only for the two requests above.
/// - On/off switches: Settings → "Live Claude usage", "Cloud sessions", "Codex cloud sessions" and "Check for updates".
/// - Account risk: Anthropic's policy says a Pro/Max login shouldn't be used by other tools.
///   See docs/privacy.md ("Going online: exactly what it does").
enum Online {
    /// How many cloud sessions and Codex cloud tasks one list holds, newest first.
    static let claudePageSize = 50, codexPageSize = 20

    static let claudeUsageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let claudeSessionsURL = URL(string: "https://api.anthropic.com/v1/code/sessions?limit=50")!
    static let claudeSessionURL = "https://api.anthropic.com/v1/code/sessions/"
    static let claudeProjectsURL = URL(string: "https://api.anthropic.com/v1/code/channels?scope=joined&limit=200")!
    static let claudeProjectURL = "https://api.anthropic.com/v1/code/channels/"

    /// Where a cloud session opens: its web page, or the Codex app.
    static func webPage(of session: Session) -> URL? {
        switch session.agent {
        case .claude: URL(string: "https://claude.ai/code/\(session.id)")
        case .codex where session.id.hasPrefix("task_"): URL(string: "https://chatgpt.com/codex/tasks/\(session.id)")
        case .codex: URL(string: "codex://threads/\(session.id)")   // opens in the Codex app, where you can answer it
        default: nil
        }
    }

    // MARK: Updates (see Updater.swift)

    static let latestReleaseURL = URL(string: "https://api.github.com/repos/trojanuary/agent-signal/releases/latest")!

    /// A published version of AgentSignal.
    struct Release: Equatable, Sendable {
        var version: String   // "0.3.0"
        var dmg, page: URL
    }

    /// Requests to GitHub. They carry no login, so they may follow redirects, which its downloads need.
    @MainActor static var gitHub = URLSession(configuration: .ephemeral)

    /// Asks GitHub for the latest release (pre-releases don't count). Does nothing if it's too soon.
    @MainActor
    static func fetchLatestRelease(now: Bool = false, done: @escaping @MainActor (Release) -> Void) {
        guard tooSoon("update", every: now ? 30 : 3600) == false else { return }
        get(URLRequest(url: latestReleaseURL, timeoutInterval: 15), name: "update", on: gitHub) { json, _ in
            if let release = parseRelease(json) { done(release) }
        }
    }

    static func parseRelease(_ json: Any?) -> Release? {
        guard let release = json as? [String: Any], let tag = release["tag_name"] as? String,
              let page = (release["html_url"] as? String).flatMap(URL.init),
              let assets = release["assets"] as? [[String: Any]],
              let dmg = (assets.first { $0["name"] as? String == "AgentSignal.dmg" }?["browser_download_url"] as? String).flatMap(URL.init)
        else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, dmg: dmg, page: page)
    }

    /// Downloads a release's DMG to a temporary file.
    @MainActor
    static func download(_ release: Release) async throws -> URL {
        let (file, response) = try await gitHub.download(from: release.dmg)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let dmg = FileManager.default.temporaryDirectory.appendingPathComponent("AgentSignal-\(UUID().uuidString).dmg")
        try FileManager.default.moveItem(at: file, to: dmg)
        return dmg
    }

    // MARK: Claude limits

    /// Fetches the limits and hands them to `done` on the main thread. Does nothing if it's too soon.
    /// `now` is the refresh button: it may ask sooner than every 10 minutes.
    /// `paused` runs when Claude Code's access token is old. That's normal: it lasts a few hours and
    /// Claude Code renews it the next time it runs. Nothing is sent with an old token.
    /// `refused` runs when Anthropic says the sign-in is no good.
    @MainActor
    static func fetchClaudeUsage(home: String, now: Bool = false, paused: @MainActor () -> Void = {}, refused: @escaping @MainActor () -> Void = {},
                                 done: @escaping @MainActor ([UsageWindow]) -> Void) {
        guard tooSoon("usage " + home, every: now ? 30 : 10 * 60) == false else { return }
        let token: String
        switch claudeToken(home) {
        case .valid(let found): token = found
        case .old: return paused()
        case .missing: return
        }
        var request = URLRequest(url: claudeUsageURL, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        get(request, name: "usage " + home) { json, status in
            if status == 401 { refused() }
            (json as? [String: Any]).map { Store.parseClaudeWindows($0) }.map(done)
        }
    }

    // MARK: Claude cloud sessions

    /// A cloud session as AgentSignal shows it.
    struct CloudSession: Equatable {
        var id, title, repo: String
        var status: SessionStatus
        var created, lastActivity: Date
        var remoteControl = false   // Remote Control on a Claude Code running on some computer
        var report = ""             // Anthropic's one-line note on where it stands after its latest turn
    }

    /// Fetches your recent cloud sessions (the Code tab's list). Does nothing if it's too soon.
    /// `paused` runs when Claude Code's access token is old, as in fetchClaudeUsage.
    @MainActor
    static func fetchClaudeCloudSessions(home: String, now: Bool = false, paused: @MainActor () -> Void = {}, done: @escaping @MainActor ([CloudSession]) -> Void) {
        guard tooSoon("claudeCloud " + home, every: now ? 30 : 2 * 60) == false else { return }
        let token: String
        switch claudeToken(home) {
        case .valid(let found): token = found
        case .old: return paused()
        case .missing: return
        }
        get(claudeRequest(claudeSessionsURL, token: token, home: home), name: "claudeCloud " + home) { json, _ in
            if let json { done(parseClaudeCloudSessions(json)) }
        }
    }

    /// Fetches Claude project threads one by one, by id. The list above leaves them out, but each
    /// one can still be asked for by its id, which the Claude app keeps on this Mac (see
    /// ClaudeApp.projectSpaces). Same login, headers and limits as the list. `done` runs once per thread found.
    /// `quiet` ones have stopped: they are asked about at most every 10 minutes on its own.
    @MainActor
    static func fetchClaudeProjectThreads(home: String, ids: [String], quiet: [String] = [], now: Bool = false, deleted: @escaping @MainActor (String) -> Void,
                                          done: @escaping @MainActor (CloudSession) -> Void) {
        guard !(ids + quiet).isEmpty, tooSoon("claudeThreads " + home, every: now ? 30 : 2 * 60) == false,
              case .valid(let token) = claudeToken(home) else { return }
        for id in ids + (quiet.isEmpty || tooSoon("quietThreads " + home, every: now ? 30 : 10 * 60) ? [] : quiet) {
            guard let url = URL(string: claudeSessionURL + id) else { continue }
            get(claudeRequest(url, token: token, home: home), name: "claudeThreads " + home) { json, status in
                if status == 404 { deleted(id) }
                // The answer is one session, wrapped in "response_shape".
                let item = (json as? [String: Any]).map { $0["response_shape"] ?? $0 }
                guard let item, var thread = parseClaudeCloudSessions([item]).first else { return }
                thread.id = id   // as the Claude app names it, whichever prefix the answer uses
                thread.report = report(in: (item as? [String: Any])?["post_turn_summary"])
                done(thread)
            }
        }
    }

    /// The first line of Anthropic's note on where a session stands. "" if there is none.
    private static func report(in summary: Any?) -> String {
        let summary = summary as? [String: Any] ?? [:]
        // The Claude app's own records call it status_detail; other answers use needs_action / recent_action.
        let report = ["status_detail", "needs_action", "recent_action"].lazy.compactMap { summary[$0] as? String }.first { !$0.isEmpty } ?? ""
        return report.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    // MARK: Claude projects

    struct ClaudeProject: Equatable {
        var id, name: String
        var lastActivity: Date
    }

    /// Lists your Claude projects as the Claude app does, then the threads of each one that was busy in the
    /// last day or is in `following`. This finds the threads that never got a folder on this Mac.
    /// `projects` gets the whole list (it isn't called when there may be more), and `threads` one project's
    /// threads and whether those are all of them. The answers also hold messages of the threads: they are never read.
    @MainActor
    static func fetchClaudeProjects(home: String, following: Set<String>, now: Bool = false,
                                    projects: @escaping @MainActor ([ClaudeProject]) -> Void,
                                    threads: @escaping @MainActor (ClaudeProject, [CloudSession], _ all: Bool) -> Void) {
        let name = "claudeProjects " + home
        guard tooSoon(name, every: now ? 30 : 2 * 60) == false, case .valid(let token) = claudeToken(home) else { return }
        var list = claudeRequest(claudeProjectsURL, token: token, home: home)
        list.setValue("1", forHTTPHeaderField: "x-hearth-list-no-provision")   // only list: don't set anything up for the account
        get(list, name: name) { json, _ in
            guard let json else { return }
            let found = parseClaudeProjects(json)
            if isWhole(json) { projects(found) }
            for project in found where following.contains(project.id) || Date().timeIntervalSince(project.lastActivity) < 24 * 3600 {
                let path = project.id + "/timeline?limit=200&bound_only=true&omit_display_fields=true&include_bound_session_rows=true"
                guard let url = URL(string: claudeProjectURL + path) else { continue }
                get(claudeRequest(url, token: token, home: home), name: name) { json, _ in
                    if let json { threads(project, parseClaudeProjectThreads(json), isWhole(json)) }
                }
            }
        }
    }

    /// Whether an answer is the whole list, not its first page.
    private static func isWhole(_ json: Any) -> Bool {
        ((json as? [String: Any])?["next_cursor"] as? String ?? "").isEmpty
    }

    /// Your projects. Archived ones are left out.
    static func parseClaudeProjects(_ json: Any) -> [ClaudeProject] {
        let items = (json as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let id = item["id"] as? String, id.hasPrefix("chan_"), let name = item["name"] as? String, !name.isEmpty,
                  !(item["archived_at"] is String) else { return nil }
            return ClaudeProject(id: id, name: name, lastActivity: date(item["last_activity_at"]) ?? .distantPast)
        }
    }

    /// The threads in a project's answer. Each has the same row as in the cloud session list, except one that runs
    /// on a computer (Remote Control): that has only a title and a status. One you resolved counts as stopped, unless it works on.
    static func parseClaudeProjectThreads(_ json: Any, now: Date = Date()) -> [CloudSession] {
        let items = (json as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return items.flatMap { item in
            (item["bound_sessions"] as? [[String: Any]] ?? []).compactMap { bound -> CloudSession? in
                var row = bound["session"] as? [String: Any] ?? bound
                if bound["session"] == nil || bound["session"] is NSNull {
                    row["connection_status"] = bound["device_state"]
                    row["last_event_at"] = item["last_reply_at"] as? String ?? item["created_at"]
                }
                guard var thread = parseClaudeCloudSessions([row], now: now).first else { return nil }
                if thread.title.isEmpty { thread.title = bound["title"] as? String ?? "" }
                thread.remoteControl = bound["device_route"] as? String == "remote_control"
                thread.report = report(in: (row["external_metadata"] as? [String: Any])?["post_turn_summary"])
                if item["resolved_at"] is String, thread.status != .working { thread.status = .stopped }
                return thread
            }
        }
    }

    /// A GET with Claude Code's login and the headers the Claude app sends for its session list.
    private static func claudeRequest(_ url: URL, token: String, home: String) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("ccr-byoc-2025-07-29", forHTTPHeaderField: "anthropic-beta")
        request.setValue("ccr", forHTTPHeaderField: "anthropic-client-feature")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Your Claude organization, which the sessions list asks for.
        if let org = LocalLogin.read(agent: .claude, configDir: home).organization { request.setValue(org, forHTTPHeaderField: "x-organization-uuid") }
        return request
    }

    /// Reads the list answer. Status: archived or failed = stopped, waiting for you = needs you,
    /// running = working, otherwise finished (stopped after 2 quiet hours). Where Anthropic sorts the
    /// session itself (status_bucket: working, blocked, review_ready, completed, failed), that wins.
    static func parseClaudeCloudSessions(_ json: Any, now: Date = Date()) -> [CloudSession] {
        let dict = json as? [String: Any]
        let items = (json as? [[String: Any]]) ?? (dict?["data"] as? [[String: Any]]) ?? (dict?["sessions"] as? [[String: Any]]) ?? []
        return items.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let meta = item["external_metadata"] as? [String: Any] ?? [:]
            let state = "\(item["status"] ?? "")".lowercased()
            let worker = "\(item["worker_status"] ?? "")".lowercased()
            let last = date(item["last_event_at"]) ?? date(item["updated_at"]) ?? now
            let bucket = "\(item["status_bucket"] ?? "")".lowercased()
            let status: SessionStatus =
                state.contains("archived") || state.contains("failed") || bucket.hasSuffix("failed") ? .stopped
                : bucket.hasSuffix("blocked") ? .needsYou
                : bucket.hasSuffix("working") ? .working
                : bucket.hasSuffix("review_ready") ? .finished   // done, waiting for you to look
                : worker.contains("requires_action") ? .needsYou
                : worker.contains("running") ? .working
                : item["connection_status"] as? String == "connected" ? .finished   // Remote Control still attached
                : item["connection_status"] as? String == "disconnected" ? .stopped
                : now.timeIntervalSince(last) > 2 * 3600 ? .stopped : .finished
            let title = (item["title"] as? String) ?? (meta["title"] as? String) ?? ""
            // The repo ("owner/name") is in config.outcomes[].git_info, or the key of current_branches.
            let outcomes = (item["config"] as? [String: Any])?["outcomes"] as? [[String: Any]] ?? []
            let gitRepo = outcomes.compactMap { ($0["git_info"] as? [String: Any])?["repo"] as? String }.first
            let branchRepo = (meta["current_branches"] as? [String: Any])?.keys.first
            let repo = gitRepo ?? branchRepo ?? (meta["repo"] as? String) ?? ""
            return CloudSession(id: id, title: title, repo: repo, status: status,
                                created: date(item["created_at"]) ?? last, lastActivity: last,
                                remoteControl: item["environment_kind"] as? String == "bridge")
        }
    }

    // MARK: Codex cloud tasks

    /// Where the Codex CLI usually is. The app's own copy comes first.
    /// With a fake home (tests), only the fake home's ~/.local/bin/codex counts.
    static var codexCLI: String? {
        findCLI("codex", first: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"])
    }

    static var claudeCLI: String? { findCLI("claude") }

    private static func findCLI(_ name: String, first: [String] = []) -> String? {
        // npm under nvm: one folder for each version of Node, newest first.
        let versions = Paths.home + "/.nvm/versions/node"
        let nvm = ((try? FileManager.default.contentsOfDirectory(atPath: versions)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(versions)/\($0)/bin/\(name)" }
        let places = Paths.homeIsFake ? [Paths.home + "/.local/bin/\(name)"]
            : first + [Paths.home + "/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"] + nvm
        return places.first { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    /// Installed with npm, `codex` (or `claude`) is a script that needs `node`. An app opened from Finder only gets the
    /// system's own folders to look in, so add the program's own folder (nvm keeps node there) and Homebrew's.
    static func codexEnvironment(cli: String, home: String) -> [String: String] {
        environment(cli: cli).merging(["CODEX_HOME": home]) { $1 }
    }

    private static func environment(cli: String) -> [String: String] {
        let system = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let path = [(cli as NSString).deletingLastPathComponent, system, "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        return ProcessInfo.processInfo.environment.merging(["PATH": path]) { $1 }
    }

    /// Runs `codex cloud list --json` for one Codex login folder and hands back its tasks.
    @MainActor
    /// `done` gets the tasks, or nil and whether the failure was an expired login.
    static func fetchCodexCloudTasks(home: String, now: Bool = false, done: @escaping @MainActor ([CloudSession]?, _ signInNeeded: Bool) -> Void) {
        guard tooSoon("codexCloud " + home, every: now ? 30 : 2 * 60) == false, let cli = codexCLI else { return }
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["cloud", "list", "--json", "--limit", "\(codexPageSize)"]
            process.environment = codexEnvironment(cli: cli, home: home)
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            guard (try? process.run()) != nil else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).lowercased()
            process.waitUntilExit()
            let json = process.terminationStatus == 0 ? try? JSONSerialization.jsonObject(with: data) : nil
            let signIn = json == nil && (errorText.contains("401") || errorText.contains("sign in") || errorText.contains("log in"))
            Task { @MainActor in done(json.map { parseCodexCloudTasks($0) }, signIn) }
        }
    }

    /// Reads `codex cloud list --json`. Status: archived or failed = stopped, still running = working,
    /// done with a result you haven't looked at = needs you, done = finished.
    static func parseCodexCloudTasks(_ json: Any, now: Date = Date()) -> [CloudSession] {
        let dict = json as? [String: Any]
        let items = (json as? [[String: Any]]) ?? (dict?["items"] as? [[String: Any]]) ?? (dict?["tasks"] as? [[String: Any]]) ?? []
        return items.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let state = "\(item["status"] ?? "") \(item["task_status_display"] ?? "") \(item["turn_status"] ?? "")".lowercased()
            let last = date(item["updated_at"]) ?? now
            let status: SessionStatus =
                item["archived"] as? Bool == true ? .stopped
                : ["progress", "running", "pending", "queued"].contains(where: state.contains) ? .working
                : ["error", "failed"].contains(where: state.contains) ? .stopped
                : item["has_unread_turn"] as? Bool == true ? .needsYou
                : now.timeIntervalSince(last) > 2 * 3600 ? .stopped : .finished
            let repo = (item["environment_label"] as? String) ?? (item["environment"] as? String) ?? ""
            return CloudSession(id: id, title: item["title"] as? String ?? "", repo: repo, status: status,
                                created: date(item["created_at"]) ?? last, lastActivity: last)
        }
    }

    // MARK: Codex cloud sessions (off until you turn on "Codex cloud sessions" in Settings)

    static let codexThreadsURL = URL(string: "https://codex-cloud-backend.chatgpt.com/v1/threads?limit=100")!
    static let codexListenURL = URL(string: "https://codex-cloud-backend.chatgpt.com/oaiproto.codex_app_server_backend.ThreadService/Attach")!

    /// Lists one Codex login's cloud sessions, as the Codex app does. The list calls a session that waits for
    /// your approval "active", like one that is working, so each active one is also listened to for a moment.
    /// `waiting` are the sessions that waited for you at the last look: they still do if listening fails.
    /// `paused` runs when Codex's access token is old: nothing is sent with it.
    /// `done` gets the sessions, or nil and whether OpenAI refused the login.
    @MainActor
    static func fetchCodexCloudSessions(home: String, waiting: Set<String>, now: Bool = false, paused: @MainActor () -> Void = {},
                                        done: @escaping @MainActor ([CloudSession]?, _ signInNeeded: Bool) -> Void) {
        let name = "codexThreads " + home
        guard tooSoon(name, every: now ? 30 : 2 * 60) == false else { return }
        guard let login = codexLogin(home: home) else {
            if let token = codexTokens(home: home)?["access_token"] as? String, isExpired(codexToken: token) { paused() }
            return
        }
        get(codexRequest(codexThreadsURL, login: login), name: name) { json, status in
            guard let json else { return done(nil, status == 401) }
            let sessions = parseCodexCloudSessions(json)
            Task { @MainActor in
                let asking = await withTaskGroup(of: String?.self) { group in
                    for id in sessions.filter({ $0.status == .working }).map(\.id) {
                        group.addTask { await codexIsWaiting(id, login: login) ?? waiting.contains(id) ? id : nil }
                    }
                    return await group.reduce(into: Set<String>()) { if let id = $1 { $0.insert(id) } }
                }
                done(sessions.map { session in
                    guard asking.contains(session.id) else { return session }
                    var session = session
                    session.status = .needsYou
                    session.lastActivity = Date()   // the list's own time is from before it asked
                    return session
                }, false)
            }
        }
    }

    /// Reads the list. Active = working, idle = finished (stopped after 2 quiet hours), error = stopped.
    static func parseCodexCloudSessions(_ json: Any, now: Date = Date()) -> [CloudSession] {
        let threads = (json as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return threads.compactMap { thread in
            guard let id = thread["id"] as? String, !(thread["parentThreadId"] is String) else { return nil }   // not its sub-agents
            let last = date(thread["updatedAt"]) ?? now
            let status: SessionStatus = switch (thread["status"] as? [String: Any])?["type"] as? String {
                case "active": .working
                case "systemError": .stopped
                default: now.timeIntervalSince(last) > 2 * 3600 ? .stopped : .finished
            }
            // Most have no name; the preview is the start of your first message.
            let preview = (thread["preview"] as? String ?? "").split(separator: "\n").first.map { String($0.prefix(80)) }
            let origin = (thread["gitInfo"] as? [String: Any])?["originUrl"] as? String
            return CloudSession(id: id, title: thread["name"] as? String ?? preview ?? "", repo: origin.flatMap(GitRepo.ownerAndName) ?? "",
                                status: status, created: date(thread["createdAt"]) ?? last, lastActivity: last)
        }
    }

    /// Whether a session is waiting for your answer: OpenAI sends the open question as soon as you connect.
    /// This connects for 3 seconds and only listens. It can't answer, and hanging up doesn't disturb the session.
    /// What arrives is dropped; only its kind is looked at. nil when it couldn't connect.
    ///
    /// It is a gRPC call. Each message has 5 bytes in front (a flag and its length). A message that starts
    /// with 0x12 is a question for you, one that starts with 0x0A is news about the session's work.
    @MainActor
    private static func codexIsWaiting(_ id: String, login: CodexLogin) async -> Bool? {
        var request = codexRequest(codexListenURL, login: login)
        request.httpMethod = "POST"   // gRPC only knows POST; the body just names the session
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("trailers", forHTTPHeaderField: "TE")
        let body = [0x0A, UInt8(id.utf8.count)] + Array(id.utf8)
        request.httpBody = Data([0, 0, 0, 0, UInt8(body.count)] + body)

        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: "grpc-status") ?? "0" == "0" else { return nil }
        let hangUp = Task { try? await Task.sleep(for: .seconds(3)); bytes.task.cancel() }
        defer { hangUp.cancel(); bytes.task.cancel() }
        do {
            var header: [UInt8] = [], left = 0
            for try await byte in bytes {
                if left > 0 { left -= 1; continue }   // the rest of a message
                header.append(byte)
                guard header.count == 6 else { continue }
                if byte == 0x12 { return true }
                left = header[1...4].reduce(0) { $0 << 8 | Int($1) } - 1
                header = []
            }
            return nil   // they hung up first
        } catch {
            return (error as? URLError)?.code == .cancelled ? false : nil
        }
    }

    private static func codexRequest(_ url: URL, login: CodexLogin) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(login.token)", forHTTPHeaderField: "Authorization")
        request.setValue(login.account, forHTTPHeaderField: "Chatgpt-Account-Id")
        request.setValue("codex", forHTTPHeaderField: "X-Openai-Product-Sku")
        return request
    }

    private struct CodexLogin { var token, account: String }

    /// Codex's access token, read for each request and never saved. nil when it has expired: Codex renews it
    /// the next time it runs, and AgentSignal never does that itself.
    private static func codexLogin(home: String) -> CodexLogin? {
        guard let tokens = codexTokens(home: home), let token = tokens["access_token"] as? String,
              let account = tokens["account_id"] as? String, !isExpired(codexToken: token) else { return nil }
        return CodexLogin(token: token, account: account)
    }

    private static func codexTokens(home: String) -> [String: Any]? {
        guard let raw = FileManager.default.contents(atPath: home + "/auth.json"),
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return nil }
        return json["tokens"] as? [String: Any]
    }

    /// The token is a JWT: its middle part says when it expires.
    private static func isExpired(codexToken token: String) -> Bool {
        var claims = token.split(separator: ".").dropFirst().first.map(String.init) ?? ""
        claims = claims.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        claims += String(repeating: "=", count: (4 - claims.count % 4) % 4)
        if let data = Data(base64Encoded: claims), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let expires = date(json["exp"]) { return expires < Date() }
        return false
    }

    // MARK: Codex limits

    /// Asks Codex's own app server for the current limits of one Codex login folder:
    /// initialize, then the read-only "account/rateLimits/read", then closes it. `done` gets the
    /// windows and the plan (e.g. "self_serve_business_prolite"), or nothing if it didn't answer.
    @MainActor
    /// `needsNode` says whether Codex couldn't start because its `node` is missing.
    static func fetchCodexLimits(home: String, now: Bool = false, needsNode: @escaping @MainActor (Bool) -> Void = { _ in },
                                 done: @escaping @MainActor ([UsageWindow], String) -> Void) {
        guard tooSoon("codexLimits " + home, every: now ? 30 : 10 * 60) == false, let cli = codexCLI else { return }
        askCodex(#""method":"account/rateLimits/read","id":1,"params":{"excludeResetCreditDetails":true}"#, cli: cli, home: home) { answer, exitCode in
            needsNode(exitCode == 127)   // env: node: No such file or directory
            guard let result = answer?["result"], let parsed = parseCodexLimits(result) else { return }
            done(parsed.windows, parsed.plan)
        }
    }

    /// Starts Codex's own app server, asks it one thing and closes it. `done` gets the answer (nil if none came) and the exit code.
    private static func askCodex(_ question: String, cli: String, home: String, done: @escaping @MainActor ([String: Any]?, Int32) -> Void) {
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["app-server"]
            process.environment = codexEnvironment(cli: cli, home: home)
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = Pipe()
            guard (try? process.run()) != nil else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if process.isRunning { process.terminate() } }
            let requests = [
                #"{"method":"initialize","id":0,"params":{"clientInfo":{"name":"agentsignal","title":"AgentSignal","version":"1.0"}}}"#,
                #"{"method":"initialized","params":{}}"#,
                "{" + question + "}",
            ]
            input.fileHandleForWriting.noSigPipe()   // it may have quit already
            try? input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))

            // Read lines until the answer to id 1 (it may send other notices first).
            var buffer = Data(), answer: [String: Any]?
            while answer == nil {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[..<newline]
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], json["id"] as? Int == 1 { answer = json }
                }
            }
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
            Task { @MainActor in done(answer, process.terminationStatus) }
        }
    }

    /// Reads the "account/rateLimits/read" answer. Each limit has up to two windows; their
    /// length names them (see Store.codexWindowName).
    static func parseCodexLimits(_ result: Any) -> (windows: [UsageWindow], plan: String)? {
        guard let result = result as? [String: Any], let main = result["rateLimits"] as? [String: Any] else { return nil }
        let byID = result["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        let snapshots = [main] + byID.values.filter { ($0["limitId"] as? String) != (main["limitId"] as? String) }
        var windows: [UsageWindow] = []
        for (n, snapshot) in snapshots.enumerated() {
            let suffix = n == 0 ? "" : " " + ((snapshot["limitName"] as? String) ?? (snapshot["limitId"] as? String) ?? "")
            for key in ["primary", "secondary"] {
                guard let w = snapshot[key] as? [String: Any], let used = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
                let name = Store.codexWindowName(minutes: (w["windowDurationMins"] as? NSNumber)?.intValue ?? 0)
                windows.append(UsageWindow(name: name + suffix, usedPercent: used,
                                           resetsAt: (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }))
            }
        }
        return (windows, main["planType"] as? String ?? "")
    }

    // MARK: Hard refresh: Claude Code and Codex renew their own logins

    private static let justRenewed = "A hard refresh just ran. Try again in a minute."

    /// Without a click a login is renewed at most this often, also when that fails. It only happens
    /// once a token has run out: Claude's lasts a few hours, Codex's some days.
    private static let renewOnItsOwnEvery: TimeInterval = 2 * 3600

    /// `claude -p /usage` shows your limits. To ask for them, Claude Code first renews an access token that has run
    /// out, and saves it where it keeps it. It sends no message to Claude. (`claude auth status` renews nothing: it
    /// only reads the saved login.) The options keep this run from becoming a card or a saved session, and from
    /// starting your hooks and MCP servers.
    static let renewClaude = ["-p", "/usage", "--no-session-persistence", "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]

    /// Has Claude Code renew its own login, with the command above.
    /// `done` gets what went wrong, or nil. `onItsOwn` is when you didn't click (see renewOnItsOwnEvery).
    @MainActor
    static func renewClaudeLogin(home: String, onItsOwn: Bool = false, done: @escaping @MainActor (String?) -> Void) {
        guard tooSoon("renewClaude " + home, every: onItsOwn ? renewOnItsOwnEvery : 60) == false else { return done(justRenewed) }
        guard let cli = claudeCLI else { return done("Hard refresh needs Claude Code's claude command, and AgentSignal can't find it.") }
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = renewClaude
            process.environment = environment(cli: cli)
            process.environment?["CLAUDE_CONFIG_DIR"] = home == Paths.claude ? nil : home
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice   // your limits are asked for again below
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil {
                DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
                process.waitUntilExit()
            }
            Task { @MainActor in
                askClaudeAgain(home: home)
                if case .valid = claudeToken(home) { return done(nil) }
                done("Claude Code couldn't renew its login. If you're online, run \(Logins.command("claude auth login", .claude, home: home)) in Terminal.")
            }
        }
    }

    /// This folder's login is new, so the next check needn't wait its usual minutes.
    @MainActor static func askClaudeAgain(home: String) {
        ["usage ", "claudeCloud ", "claudeThreads ", "quietThreads ", "claudeProjects "].forEach { lastRequest[$0 + home] = nil }
    }

    /// Has Codex's own app server renew the login of one Codex login folder. It sends no message to a model.
    /// `done` gets what went wrong, or nil.
    @MainActor
    static func renewCodexLogin(home: String, onItsOwn: Bool = false, done: @escaping @MainActor (String?) -> Void) {
        guard tooSoon("renewCodex " + home, every: onItsOwn ? renewOnItsOwnEvery : 60) == false else { return done(justRenewed) }
        guard let cli = codexCLI else { return done("Hard refresh needs Codex's codex command, and AgentSignal can't find it.") }
        askCodex(#""method":"account/read","id":1,"params":{"refreshToken":true}"#, cli: cli, home: home) { _, _ in
            ["codexLimits ", "codexCloud ", "codexThreads "].forEach { lastRequest[$0 + home] = nil }   // ask again right away
            // The answer doesn't say whether it worked, but the saved token does. (An API key has none and never runs out.)
            let token = codexTokens(home: home)?["access_token"] as? String
            let command = Logins.command("codex login", .codex, home: home)
            done(token.map(isExpired) != true ? nil : "Codex couldn't renew its login. If you're online, run \(command) in Terminal.")
        }
    }

    // MARK: Antigravity quota, only when you click refresh

    /// Runs `agy -p /usage`, exactly as you would in a terminal, and hands back the Gemini models'
    /// windows. Only the refresh buttons call this (never a timer), at most once a minute.
    /// agy itself asks Google; AgentSignal never reads its login.
    @MainActor
    static func fetchAgyUsage(done: @escaping @MainActor ([UsageWindow]) -> Void) {
        let places = Paths.homeIsFake ? [Paths.home + "/.local/bin/agy"]
            : [Paths.home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        guard tooSoon("agyUsage", every: 60) == false,
              let agy = places.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: agy)
            process.arguments = ["-p", "/usage"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let windows = parseAgyUsage(text)
            if !windows.isEmpty { Task { @MainActor in done(windows) } }
        }
    }

    /// Reads lines like "Gemini Models<tab>Weekly Limit Remaining<tab>93%<tab>2026-12-13T17:56:22Z"
    /// (what agy prints without a terminal; in a terminal it aligns with spaces and shows local time
    /// like "2026-12-13 08:52 PST", which is read too). Only the Gemini models count. A window at
    /// 100% hasn't started, so its reset time (which just moves with the clock) is left out.
    static func parseAgyUsage(_ text: String) -> [UsageWindow] {
        let line = try! NSRegularExpression(pattern: #"^\s*Gemini.*?(Weekly|Five Hour) Limit Remaining\s+(\d+)%\s+(\d{4}-\d\d-\d\d[T ]\d\d:\d\d(?::\d\d)?Z?)"#,
                                            options: [.anchorsMatchLines])
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm"     // agy prints your local time
        var windows: [UsageWindow] = []
        for m in line.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let part = { (i: Int) in String(text[Range(m.range(at: i), in: text)!]) }
            let left = Double(part(2)) ?? 100
            let reset = part(3).hasSuffix("Z") ? ISO8601DateFormatter().date(from: part(3)) : format.date(from: part(3))
            windows.append(UsageWindow(name: part(1) == "Weekly" ? "Weekly" : "5-hour", usedPercent: 100 - left,
                                       resetsAt: left >= 100 ? nil : reset))
        }
        return windows.sorted { $0.name < $1.name }   // "5-hour" before "Weekly"
    }

    // MARK: Shared

    @MainActor static var lastRequest: [String: Date] = [:]
    @MainActor static var backoffUntil: [String: Date] = [:]

    /// True if the request named `name` ran less than `every` seconds ago, or is backing off.
    /// Otherwise records that it runs now.
    /// AGENTSIGNAL_OFFLINE=1 turns every check in this file off (used for demo screenshots).
    nonisolated(unsafe) static var offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil

    @MainActor private static func tooSoon(_ name: String, every: TimeInterval) -> Bool {
        if offline { return true }
        if Date() < backoffUntil[name, default: .distantPast] { return true }
        if Date().timeIntervalSince(lastRequest[name, default: .distantPast]) < every { return true }
        lastRequest[name] = Date()
        return false
    }

    // Authenticated requests must stay on the original endpoint and leave no disk cache.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func makeSession(protocols: [AnyClass]? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        if let protocols { config.protocolClasses = protocols }
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    @MainActor static var session = makeSession()

    /// Runs a GET and hands the JSON (nil unless the answer was 200) and the HTTP status to `done` on the main thread.
    @MainActor private static func get(_ request: URLRequest, name: String, on other: URLSession? = nil, done: @escaping @MainActor (Any?, Int) -> Void) {
        (other ?? session).dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = status == 200 ? data.flatMap { try? JSONSerialization.jsonObject(with: $0) } : nil
            Task { @MainActor in
                if status == 429 { backoffUntil[name] = Date().addingTimeInterval(3600) }
                done(json, status)
            }
        }.resume()
    }

    private static func date(_ value: Any?) -> Date? {
        if let ms = value as? Double { return Date(timeIntervalSince1970: ms > 1e12 ? ms / 1000 : ms) }
        guard let text = value as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    private enum ClaudeToken { case valid(String), old, missing }

    /// The access token of one Claude Code login folder. Old means that its few hours have run out.
    private static func claudeToken(_ home: String) -> ClaudeToken {
        guard let oauth = claudeOAuth(home), let token = oauth["accessToken"] as? String else { return .missing }
        if let expiresMs = oauth["expiresAt"] as? Double, Date(timeIntervalSince1970: expiresMs / 1000) < Date() { return .old }
        return .valid(token)
    }

    /// Why nothing can be asked with Claude Code's login right now, or nil if it can (for LiveCheck).
    static func claudeLoginProblem(home: String) -> String? {
        switch claudeToken(home) {
        case .valid: nil
        case .old: "not asked: Claude Code's access token has expired. Run claude once in Terminal to renew it"
        case .missing: "not asked: no Claude Code login found"
        }
    }

    /// When Claude Code's sign-in itself ends and `claude auth login` is needed. This is the refresh
    /// token's end, which renewing doesn't move; the short access token renews itself and doesn't count.
    /// Read from the same place as the token, on this Mac only. Nothing is sent anywhere.
    static func claudeSignInEnds(home: String) -> Date? {
        (claudeOAuth(home)?["refreshTokenExpiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    /// Claude Code's saved sign-in (`claudeAiOauth`) for one login folder: the keychain, or <folder>/.credentials.json.
    /// With a fake home (tests), only the fake home's file is read, never the keychain.
    private static func claudeOAuth(_ home: String) -> [String: Any]? {
        let saved = Paths.homeIsFake ? nil : keychainNames(claudeHome: home).lazy.compactMap(keychainItem).first
        let raw = saved ?? FileManager.default.contents(atPath: home + "/.credentials.json")
        guard let raw, let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return nil }
        return json["claudeAiOauth"] as? [String: Any]
    }

    /// ~/.claude's item has the plain name. For another folder Claude Code adds the start of a hash of
    /// CLAUDE_CONFIG_DIR, exactly as you typed it, so with a slash at the end it is another item.
    static func keychainNames(claudeHome home: String) -> [String] {
        let name = "Claude Code-credentials"
        if home == Paths.claude { return [name] }
        return [home, home + "/"].map { folder in
            name + "-" + SHA256.hash(data: Data(folder.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Reads a keychain item with Apple's `security` tool. macOS asks you once to allow each.
    private static func keychainItem(_ name: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", name, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && !data.isEmpty ? data : nil
    }
}
