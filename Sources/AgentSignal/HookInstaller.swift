import Foundation

/// Adds (or removes) AgentSignal's hook to each agent's own hook settings file.
/// Our entries are recognised by the executable and hook arguments. Other commands in
/// those files is left as it is. A one-time backup is written next to each file.
enum HookInstaller {
    /// Use the absolute path so hooks do not depend on the shell’s PATH.
    /// When this code runs inside another program (the test runner), point at the installed app.
    static var executable: String {
        if let path = runningExecutable, path.hasSuffix("/AgentSignal") { return path }
        return "/Applications/AgentSignal.app/Contents/MacOS/AgentSignal"
    }
    static var runningExecutable = Bundle.main.executablePath   // tests change it

    /// True when the app runs from a place that goes away when it quits: the open disk image, or the
    /// read-only copy macOS makes of a downloaded app nobody moved in Finder ("App Translocation").
    /// Hooks must never point there, so nothing is connected until the app is moved.
    static var runsFromTemporaryPlace: Bool {
        executable.contains("/AppTranslocation/")
            || (try? URL(fileURLWithPath: executable).resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    static let moveAppFirst = "AgentSignal is running from a temporary place, so agents can't be connected yet. Quit it, drag AgentSignal into Applications in Finder, and open it from there."

    private static func requireLastingPlace() throws {
        if runsFromTemporaryPlace { throw InstallError(errorDescription: moveAppFirst) }
    }

    static let codexSignInFirst = "Codex isn't signed in on this Mac yet. Run codex in Terminal, sign in, then click Connect again."

    struct InstallError: LocalizedError {
        let errorDescription: String?
    }

    // StopFailure: a turn that ends on an API error (rate limit, sign-in, server) sends it instead of Stop.
    static let claudeEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                               "Notification", "PermissionRequest", "Stop", "StopFailure", "SessionEnd"]
    static let codexEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                              "PermissionRequest", "Stop", "Interrupt", "SessionEnd"]
    // Antigravity's official hook events. Hooks run locally; nothing here contacts Google.
    static let agyEvents = ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "PostInvocation", "Stop"]

    // MARK: Files

    static var claudeSettings: String { claudeSettings(Paths.claude) }
    static func claudeSettings(_ home: String) -> String { home + "/settings.json" }
    static var agyHooks: String { Paths.home + "/.gemini/config/hooks.json" }
    /// The Antigravity CLI's settings. AgentSignal only sets its documented `statusLine` there.
    static var agyCLISettings: String { Paths.home + "/.gemini/antigravity-cli/settings.json" }
    static func codexHooks(_ home: String) -> String { home + "/hooks.json" }
    static var opencodePlugin: String { Paths.home + "/.config/opencode/plugins/agentsignal.js" }

    /// opencode's official plugin hook: a small file opencode loads at start. On opencode's own
    /// events (busy, idle, error, permission or question asked/answered, session deleted) it runs
    /// `AgentSignal hook opencode`, like the other agents' hooks. It never changes anything in opencode.
    static var opencodePluginSource: String {
        """
        // AgentSignal: tells the AgentSignal menu bar app what opencode is doing.
        // It only reports status to AgentSignal on this Mac and never changes anything in opencode.
        // Remove it from AgentSignal's Settings, or delete this file.
        const AGENT_SIGNAL = \(jsonString(executable));
        const EVENTS = {
          "session.created": "SessionStart",
          "session.idle": "Stop",
          "session.error": "StopFailure",
          "session.deleted": "SessionEnd",
          "permission.asked": "PermissionRequest",
          "permission.updated": "PermissionRequest",
          "permission.replied": "PostToolUse",
          "question.asked": "PermissionRequest",
          "question.replied": "PostToolUse",
          "question.rejected": "PostToolUse",
        };

        export const AgentSignal = async ({ directory }) => ({
          event: async ({ event }) => {
            const p = event.properties ?? {};
            let name = EVENTS[event.type];
            if (event.type === "session.status") name = p.status?.type === "idle" ? "Stop" : "UserPromptSubmit";
            if (p.error?.name === "MessageAbortedError") name = "Stop";  // you pressed Esc
            const session = p.sessionID ?? p.info?.id;
            if (!name || !session) return;
            const payload = {
              hook_event_name: name, session_id: session, cwd: p.info?.directory ?? directory,
              tool_name: p.permission ?? p.type, message: p.title ?? p.questions?.[0]?.question,
              request_id: p.requestID ?? p.permissionID ?? p.id,
              last_assistant_message: p.error?.data?.message ?? p.error?.name,
            };
            try {
              Bun.spawn([AGENT_SIGNAL, "hook", "opencode"], {
                stdin: new Blob([JSON.stringify(payload)]), stdout: "ignore", stderr: "ignore",
              });
            } catch {}
          },
        });

        """
    }

    private static func jsonString(_ s: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: [s]), as: UTF8.self).dropFirst().dropLast().description
    }

    /// ~/.claude, and any ~/.claude-* folder that is signed in to an account of its own (see Logins.swift).
    static var claudeHomes: [String] {
        let others = claudeFolders.filter {
            // Only looks whether the account is there: this file can be big, and the views ask often.
            FileManager.default.contents(atPath: $0 + "/.claude.json")?.range(of: Data("\"oauthAccount\"".utf8)) != nil
        }
        return others.isEmpty || FileManager.default.fileExists(atPath: Paths.claude) ? [Paths.claude] + others : others
    }

    /// The ~/.claude-* folders, signed in or not.
    private static var claudeFolders: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: Paths.home)) ?? [])
            .filter { $0.hasPrefix(".claude-") }.sorted().map { Paths.home + "/" + $0 }
    }

    /// Claude folders AgentSignal is connected to. A folder you signed out of keeps its hooks, so those count too.
    private static var connectedClaudeFolders: [String] {
        ([Paths.claude] + claudeFolders).filter { hasHook(claudeSettings($0), agent: .claude) }
    }

    /// Claude logins without our hooks while another one has them: their sessions aren't seen until you connect again.
    static var claudeHomesNotConnected: [String] {
        let missing = claudeHomes.filter { FileManager.default.fileExists(atPath: $0) && !hasHook(claudeSettings($0), agent: .claude) }
        return missing.isEmpty || !isInstalled(.claude) ? [] : missing
    }

    static var codexHomes: [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: Paths.home)) ?? []
        return items.filter { $0 == ".codex" || $0.hasPrefix(".codex-") }
            .map { Paths.home + "/" + $0 }
            .filter { FileManager.default.fileExists(atPath: $0 + "/auth.json") }
            .sorted()
    }

    /// Codex logins that appeared after you connected Codex: their chats aren't seen until you connect again.
    static var codexHomesNotConnected: [String] { codexHomes.filter { !hasHook(codexHooks($0), agent: .codex) } }

    // MARK: Status

    static func isInstalled(_ agent: AgentKind) -> Bool {
        switch agent {
        case .claude: return claudeHomes.contains { hasHook(claudeSettings($0), agent: .claude) }
        case .codex: return codexHomes.contains { hasHook(codexHooks($0), agent: .codex) }
        case .agy: return (try? readJSON(agyHooks))?["agentsignal"] != nil && ownsStatusLine(agyCLISettings, suffix: "statusline agy")
        case .opencode: return ownsPlugin
        }
    }

    /// Agents the user connected through AgentSignal. Only these get a "not connected" alert when
    /// their hooks go missing (an agent update can wipe them). An agent nobody connected is left alone.
    static func wasConnected(_ agent: AgentKind) -> Bool {
        (UserDefaults.standard.stringArray(forKey: "connectedAgents") ?? []).contains(agent.rawValue)
    }

    static func setConnected(_ agent: AgentKind, _ on: Bool) {
        var list = Set(UserDefaults.standard.stringArray(forKey: "connectedAgents") ?? [])
        if on { list.insert(agent.rawValue) } else { list.remove(agent.rawValue) }
        UserDefaults.standard.set(list.sorted(), forKey: "connectedAgents")
    }

    /// Codex only runs hooks after you approve them with /hooks; it then writes
    /// `[hooks.state."…"] trusted_hash = …` into that home's config.toml.
    /// Returns the Codex homes where our hooks are installed but not approved, or changed since.
    /// An approval covers one exact hook. Codex leaves the old one in place when a hook changes, so
    /// an approval that was given to a different hook (see rememberCodexApprovals) doesn't count.
    static var codexHomesAwaitingApproval: [String] {
        let remembered = UserDefaults.standard.dictionary(forKey: codexApprovalsKey) as? [String: String] ?? [:]
        return codexHomes.filter { home in
            guard hasHook(codexHooks(home), agent: .codex) else { return false }
            let approvals = codexApprovals(home)
            // Not every event needs one: an older Codex may not know them all.
            return approvals.isEmpty || approvals.contains { remembered[$0.hash] != nil && remembered[$0.hash] != $0.hook }
        }
    }

    private static let codexApprovalsKey = "codexApprovals"

    /// Notes which hook each approval was given to. Called before our Codex hooks are changed or
    /// removed, so the approval isn't mistaken for one of the new hooks.
    private static func rememberCodexApprovals(_ home: String) {
        var remembered = UserDefaults.standard.dictionary(forKey: codexApprovalsKey) as? [String: String] ?? [:]
        for approval in codexApprovals(home) where remembered[approval.hash] == nil { remembered[approval.hash] = approval.hook }
        UserDefaults.standard.set(remembered, forKey: codexApprovalsKey)
    }

    /// The approvals config.toml holds for our hooks in one Codex home, each with the hook now in its
    /// place. Codex files them under "<hooks.json>:<event>:<group>:<handler>", like "…:pre_tool_use:0:0".
    private static func codexApprovals(_ home: String) -> [(hash: String, hook: String)] {
        guard let config = try? String(contentsOfFile: home + "/config.toml", encoding: .utf8),
              let hooks = (try? readJSON(codexHooks(home)))?["hooks"] as? [String: Any] else { return [] }
        let files = Set([codexHooks(home), URL(fileURLWithPath: codexHooks(home)).resolvingSymlinksInPath().path])
        var found: [(hash: String, hook: String)] = []
        for (event, value) in hooks {
            let name = event.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased()
            for (g, group) in (value as? [[String: Any]] ?? []).enumerated() {
                for (h, handler) in (group["hooks"] as? [[String: Any]] ?? []).enumerated() {
                    guard let command = handler["command"] as? String, ourHook(command) else { continue }
                    let hook = "\(name) \(group["matcher"] ?? "") \(handler["timeout"] ?? "") \(command)"
                    for file in files {
                        if let hash = trustedHash(in: config, key: "\(file):\(name):\(g):\(h)") { found.append((hash, hook)); break }
                    }
                }
            }
        }
        return found
    }

    /// The `trusted_hash` that follows a quoted key in config.toml, before the next table starts.
    private static func trustedHash(in config: String, key: String) -> String? {
        guard let start = config.range(of: key + "\"") ?? config.range(of: key + "'") else { return nil }
        let rest = config[start.upperBound...]
        let entry = rest[..<(rest.range(of: "\n[")?.lowerBound ?? rest.endIndex)]
        guard let match = entry.range(of: "trusted_hash\\s*=\\s*\"[^\"]+\"", options: .regularExpression) else { return nil }
        return entry[match].split(separator: "\"").last.map(String.init)
    }

    /// Codex's Settings → Hooks page lists hooks only for projects open in the app, so on a fresh Mac
    /// it says "No hooks found" and there is no Trust all to click. This asks Codex's own app server
    /// to trust AgentSignal's hooks in each Codex home that waits for approval: `hooks/list`, then
    /// `config/batchWrite` with the same `trusted_hash` entries Trust all writes. Other hooks are left
    /// for you to review. `done` gets an error message, or nil when it worked.
    static func trustCodexHooks(done: @escaping @MainActor (String?) -> Void) {
        let homes = codexHomesAwaitingApproval
        DispatchQueue.global().async {
            var failure: String?
            if let cli = Online.codexCLI {
                for home in homes {
                    do {
                        try withCodexAppServer(cli: cli, home: home) { call in
                            let edits = codexTrustEdits(try call("hooks/list", [:]))
                            if !edits.isEmpty { _ = try call("config/batchWrite", ["edits": edits, "reloadUserConfig": true]) }
                        }
                    } catch {
                        failure = "Couldn't approve the hooks in \(home): \(error.localizedDescription)"
                    }
                }
            } else {
                failure = "Codex's command line tool wasn't found. In Codex, open a project, then Settings → Hooks → Trust all."
            }
            let message = failure
            Task { @MainActor in done(message) }
        }
    }

    /// From a `hooks/list` answer, the config edits that trust AgentSignal's own hooks not trusted yet.
    static func codexTrustEdits(_ hooksList: Any) -> [[String: Any]] {
        let entries = (hooksList as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return entries.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.compactMap { hook in
            guard ourHook(hook["command"] as? String), ["untrusted", "modified"].contains(hook["trustStatus"] as? String),
                  let key = hook["key"] as? String, let hash = hook["currentHash"] as? String else { return nil }
            let escaped = key.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return ["keyPath": "hooks.state.\"\(escaped)\".trusted_hash", "value": hash, "mergeStrategy": "replace"]
        }
    }

    struct CodexError: LocalizedError {
        let errorDescription: String?
    }

    /// Starts `codex app-server` for one Codex home and lets `talk` send requests to it, each
    /// waiting for its answer. Closes it afterwards, or after 20 seconds if it hangs.
    private static func withCodexAppServer(cli: String, home: String,
                                           _ talk: ((String, [String: Any]) throws -> Any) throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["app-server"]
        process.environment = ProcessInfo.processInfo.environment.merging(["CODEX_HOME": home]) { $1 }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }

        var buffer = Data(), lastID = 0
        func send(_ message: [String: Any]) throws {
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) + Data([0x0A]))
        }
        func call(_ method: String, _ params: [String: Any]) throws -> Any {
            lastID += 1
            try send(["id": lastID, "method": method, "params": params])
            // Read lines until the answer to this request (Codex may send other notices first).
            while true {
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[..<newline]
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          json["id"] as? Int == lastID else { continue }
                    if let result = json["result"] { return result }
                    throw CodexError(errorDescription: (json["error"] as? [String: Any])?["message"] as? String ?? "Codex refused \(method).")
                }
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { throw CodexError(errorDescription: "Codex stopped before answering.") }
                buffer.append(chunk)
            }
        }

        _ = try call("initialize", ["clientInfo": ["name": "agentsignal", "title": "AgentSignal", "version": "1.0"]])
        try send(["method": "initialized", "params": [:] as [String: Any]])
        try talk(call)
    }

    /// Brings what is installed up to date at launch, when AgentSignal listens to a new event or the app moved.
    static func updateHooksIfNeeded() {
        guard !runsFromTemporaryPlace else { return }
        updateClaudeHooks()
        for home in statuslineFolders where !mentionsThisApp(claudeSettings(home), "statusline\"") { try? installStatusline(in: home) }
        if ownsPlugin, (try? String(contentsOfFile: opencodePlugin, encoding: .utf8)) != opencodePluginSource { try? install(.opencode) }
        if isInstalled(.agy), !mentionsThisApp(agyHooks, "hook agy") { try? install(.agy) }
        // Codex asks you to approve changed hooks again, so only when the old ones can't run anymore: the app they run is gone.
        if isInstalled(.codex), codexHomes.contains(where: { runsMissingApp(codexHooks($0)) }) { try? install(.codex) }
    }

    /// Whether a settings file runs this copy of the app with these arguments.
    private static func mentionsThisApp(_ path: String, _ arguments: String) -> Bool {
        (try? String(contentsOfFile: path, encoding: .utf8))?.replacingOccurrences(of: "\\/", with: "/")
            .contains("\(quote(executable)) \(arguments)") == true
    }

    /// Whether our Codex hooks run an AgentSignal that isn't there anymore.
    private static func runsMissingApp(_ hooksFile: String) -> Bool {
        let hooks = (try? readJSON(hooksFile))?["hooks"] as? [String: Any] ?? [:]
        let commands = hooks.values.flatMap { $0 as? [[String: Any]] ?? [] }.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.compactMap { $0["command"] as? String }
        guard let ours = commands.first(where: ourHook), let end = ours.range(of: "' hook codex") else { return false }
        let app = String(ours[..<end.lowerBound].dropFirst()).replacingOccurrences(of: "'\\''", with: "'")
        return app != executable && !FileManager.default.fileExists(atPath: app)
    }

    /// Claude Code runs new hooks without asking, so there is nothing for you to do.
    private static func updateClaudeHooks() {
        for home in connectedClaudeFolders {
            guard let json = try? readJSON(claudeSettings(home)) else { continue }
            let hooks = json["hooks"] as? [String: Any] ?? [:]
            let command = "\(quote(executable)) hook claude"
            let upToDate = claudeEvents.allSatisfy { event in
                (hooks[event] as? [[String: Any]] ?? []).contains { group in
                    (group["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
                }
            }
            if !upToDate { try? addClaudeHooks(to: json, in: home) }
        }
    }

    private static func addClaudeHooks(to settings: [String: Any], in home: String) throws {
        var json = settings
        json["hooks"] = addingOurs(to: json["hooks"] as? [String: Any] ?? [:], events: claudeEvents, command: "\(quote(executable)) hook claude")
        try writeJSON(json, to: claudeSettings(home))
    }

    // MARK: Install / remove

    static func install(_ agent: AgentKind) throws {
        try requireLastingPlace()
        switch agent {
        case .claude:
            // Every file is read before any is written, so a broken one leaves them all as they were.
            let files = try claudeHomes.map { ($0, try readJSON(claudeSettings($0))) }
            let withStatusline = statuslineInstalled
            for (home, json) in files {
                try addClaudeHooks(to: json, in: home)
                if withStatusline { try installStatusline(in: home) }   // a login you added later gets it too
            }
        case .codex:
            if codexHomes.isEmpty { throw InstallError(errorDescription: codexSignInFirst) }
            // Every file is read before any is written, so a broken one leaves them all as they were.
            let files = try codexHomes.map { ($0, try readJSON(codexHooks($0))) }
            for (home, var json) in files {
                rememberCodexApprovals(home)
                json["hooks"] = addingOurs(to: json["hooks"] as? [String: Any] ?? [:], events: codexEvents,
                                           command: "\(quote(executable)) hook codex --home \(quote(home))")
                try writeJSON(json, to: codexHooks(home))
            }
        case .agy:
            _ = try readJSON(agyCLISettings)   // a broken settings file stops it before anything is written
            var json = try readJSON(agyHooks)
            var ours: [String: Any] = [:]
            for event in agyEvents {
                let handler: [String: Any] = ["type": "command", "command": "\(quote(executable)) hook agy", "timeout": 5]
                ours[event] = event.contains("ToolUse") ? [["matcher": "*", "hooks": [handler]]] : [handler]
            }
            json["agentsignal"] = ours
            try writeJSON(json, to: agyHooks)
            try installAgyStatusline()
        case .opencode:
            try FileManager.default.createDirectory(atPath: (opencodePlugin as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: opencodePlugin), !ownsPlugin { throw CocoaError(.fileWriteFileExists) }
            try opencodePluginSource.write(toFile: opencodePlugin, atomically: true, encoding: .utf8)
        }
        setConnected(agent, true)
    }

    static func uninstall(_ agent: AgentKind) throws {
        switch agent {
        case .claude:
            for home in connectedClaudeFolders {
                var json = try readJSON(claudeSettings(home))
                json["hooks"] = removingOurs(from: json["hooks"] as? [String: Any] ?? [:])
                try writeJSON(json, to: claudeSettings(home))
            }
        case .codex:
            for home in codexHomes where FileManager.default.fileExists(atPath: codexHooks(home)) {
                var json = try readJSON(codexHooks(home))
                rememberCodexApprovals(home)
                json["hooks"] = removingOurs(from: json["hooks"] as? [String: Any] ?? [:])
                try writeJSON(json, to: codexHooks(home))
            }
        case .agy:
            var json = try readJSON(agyHooks)
            if json.removeValue(forKey: "agentsignal") != nil { try writeJSON(json, to: agyHooks) }
            try uninstallAgyStatusline()
        case .opencode:
            if ownsPlugin { try FileManager.default.removeItem(atPath: opencodePlugin) }
        }
        setConnected(agent, false)
    }

    // MARK: Claude status line (gives exact 5-hour and weekly limits)

    static var statuslineInstalled: Bool { !statuslineFolders.isEmpty }

    private static var statuslineFolders: [String] {
        ([Paths.claude] + claudeFolders).filter { ownsStatusLine(claudeSettings($0), suffix: "statusline") }
    }

    static func installStatusline() throws {
        try requireLastingPlace()
        for home in claudeHomes { try installStatusline(in: home) }
    }

    private static func installStatusline(in home: String) throws {
        let passthrough = Paths.statuslinePassthrough(home)
        var json = try readJSON(claudeSettings(home))
        // Keep the user's own status line running through ours. With none (anymore), forget the one from last time.
        let old = (json["statusLine"] as? [String: Any])?["command"] as? String
        if let old, !ours(old, suffix: "statusline") {
            try old.write(to: passthrough, atomically: true, encoding: .utf8)
        } else if old == nil { try? FileManager.default.removeItem(at: passthrough) }
        var line = json["statusLine"] as? [String: Any] ?? [:]
        line["type"] = "command"
        line["command"] = "\(quote(executable)) statusline"
        json["statusLine"] = line
        try writeJSON(json, to: claudeSettings(home))
    }

    // MARK: Antigravity CLI status line (gives its quota; see HookCLI.runAgyStatusline)

    /// Sets agy's documented `statusLine` command to ours. Your own command keeps running through
    /// ours; with none, agy's built-in status line stays (stack_with_default) and ours prints nothing.
    static func installAgyStatusline() throws {
        var json = try readJSON(agyCLISettings)
        var line = json["statusLine"] as? [String: Any] ?? ["stack_with_default": true]
        let old = line["command"] as? String
        if let old, !ours(old, suffix: "statusline agy") {
            try old.write(to: Paths.agyStatuslinePassthrough, atomically: true, encoding: .utf8)
        } else if old == nil { try? FileManager.default.removeItem(at: Paths.agyStatuslinePassthrough) }
        line["type"] = "command"
        line["command"] = "\(quote(executable)) statusline agy"
        json["statusLine"] = line
        try writeJSON(json, to: agyCLISettings)
    }

    static func uninstallAgyStatusline() throws {
        var json = try readJSON(agyCLISettings)
        guard var line = json["statusLine"] as? [String: Any], ours(line["command"] as? String, suffix: "statusline agy") else { return }
        if let old = try? String(contentsOf: Paths.agyStatuslinePassthrough), !old.isEmpty {
            line["command"] = old
            json["statusLine"] = line
        } else {
            json["statusLine"] = nil
        }
        try writeJSON(json, to: agyCLISettings)
        try? FileManager.default.removeItem(at: Paths.agyStatuslinePassthrough)
    }

    static func uninstallStatusline() throws {
        for home in statuslineFolders {
            let passthrough = Paths.statuslinePassthrough(home)
            var json = try readJSON(claudeSettings(home))
            // Two folders can share one settings file (a link): then the first time already took it out.
            guard var line = json["statusLine"] as? [String: Any], ours(line["command"] as? String, suffix: "statusline") else { continue }
            if let old = try? String(contentsOf: passthrough), !old.isEmpty {
                line["command"] = old
                json["statusLine"] = line
            } else {
                json["statusLine"] = nil
            }
            try writeJSON(json, to: claudeSettings(home))
            try? FileManager.default.removeItem(at: passthrough)
        }
    }

    // MARK: Helpers

    /// Claude and Codex share this shape: { "Event": [ { "matcher": "*", "hooks": [ {type, command} ] } ] }
    static func addingOurs(to hooks: [String: Any], events: [String], command: String) -> [String: Any] {
        var hooks = removingOurs(from: hooks)
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            // Permission hooks may wait for an answer from the popover, so give them longer.
            // Codex refuses SessionEnd and Interrupt hooks with a timeout above 3 seconds.
            let timeout = switch event {
            case "PermissionRequest": 120
            case "SessionEnd", "Interrupt": 3
            default: 5
            }
            var group: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": timeout]]]
            if event.contains("ToolUse") || event == "PermissionRequest" { group["matcher"] = "*" }
            groups.append(group)
            hooks[event] = groups
        }
        return hooks
    }

    static func removingOurs(from hooks: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { result[event] = value; continue }
            let kept = groups.compactMap { group -> [String: Any]? in
                var group = group
                guard let original = group["hooks"] as? [[String: Any]] else { return group }
                let handlers = original.filter { !ourHook($0["command"] as? String) }
                if handlers.count == original.count { return group }
                if handlers.isEmpty { return nil }
                group["hooks"] = handlers
                return group
            }
            if !kept.isEmpty { result[event] = kept }
        }
        return result
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func ours(_ command: String?, suffix: String) -> Bool {
        // Hooks added before the rename run the old AgentDeck executable; they count as ours too.
        let names = ["AgentSignal", FromAgentDeck.oldExecutableName]
        guard let command, command.hasPrefix("'/"), names.contains(where: { command.hasSuffix("/\($0)' " + suffix) }) else { return false }
        let path = String(command.dropLast(suffix.count + 1))
        return quote(String(path.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")) == path
    }

    private static func ourHook(_ command: String?) -> Bool {
        guard let command else { return false }
        if ours(command, suffix: "hook claude") { return true }
        guard let split = command.range(of: " hook codex --home ") else { return false }
        let home = String(command[split.upperBound...])
        guard home.hasPrefix("'/"), home.hasSuffix("'"),
              quote(String(home.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")) == home else { return false }
        return ours(command, suffix: "hook codex --home " + home)
    }

    private static func hasHook(_ path: String, agent: AgentKind) -> Bool {
        guard let json = try? readJSON(path), let hooks = json["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { value in
            (value as? [[String: Any]] ?? []).contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { handler in
                    guard let command = handler["command"] as? String else { return false }
                    return ourHook(command) && command.contains(" hook \(agent.rawValue)")
                }
            }
        }
    }

    private static func ownsStatusLine(_ path: String, suffix: String) -> Bool {
        guard let json = try? readJSON(path), let line = json["statusLine"] as? [String: Any] else { return false }
        return ours(line["command"] as? String, suffix: suffix)
    }

    private static var ownsPlugin: Bool {
        (try? String(contentsOfFile: opencodePlugin, encoding: .utf8))?.hasPrefix("// AgentSignal: tells the AgentSignal menu bar app what opencode is doing.") == true
    }

    private static func readJSON(_ path: String) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: path) else { return [:] }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        if data.isEmpty { return [:] }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if path.hasSuffix("/settings.json"), let line = json["statusLine"], !(line is [String: Any]) {
            throw CocoaError(.fileReadCorruptFile)
        }
        if ((path.hasSuffix("/settings.json") && path != agyCLISettings) || (path.hasSuffix("/hooks.json") && path != agyHooks)), let raw = json["hooks"] {
            guard let hooks = raw as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            for (name, groups) in hooks where claudeEvents.contains(name) || codexEvents.contains(name) {
                guard groups is [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        return json
    }

    private static func writeJSON(_ json: [String: Any], to path: String) throws {
        let fm = FileManager.default
        let backup = path + ".agentsignal-backup"
        if fm.fileExists(atPath: path), !fm.fileExists(atPath: backup) { try fm.copyItem(atPath: path, toPath: backup) }
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // The file can be a link into your dotfiles: write there, so it stays a link.
        try data.write(to: URL(fileURLWithPath: path).resolvingSymlinksInPath(), options: .atomic)
    }
}
