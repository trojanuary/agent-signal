import CryptoKit
import Darwin
import Foundation

// The same AgentSignal binary is also the hook helper. Agents run it as
//   AgentSignal hook claude|codex|agy|opencode
//   AgentSignal statusline
// It reads the hook JSON from stdin, adds a few facts about where the agent runs,
// appends one line to events.jsonl and exits. It never talks to the network and
// always exits 0 so it can't break the agent.

enum Paths {
    // Tests point these at a temporary folder with AGENTSIGNAL_SUPPORT and AGENTSIGNAL_HOME.
    static let support: URL = {
        let env = ProcessInfo.processInfo.environment["AGENTSIGNAL_SUPPORT"]
        let url = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentSignal")
        if env == nil { FromAgentDeck.moveDataFolder(to: url) }
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: permissions)
        if env == nil { try? FileManager.default.setAttributes(permissions, ofItemAtPath: url.path) }
        return url
    }()
    static let data = support.appendingPathComponent("data.json")
    static let events = support.appendingPathComponent("events.jsonl")
    static let decisions = support.appendingPathComponent("decisions")
    /// If this file exists it holds the seconds a permission hook waits for Allow/Deny from the app.
    static let answerPermissions = support.appendingPathComponent("answer-permissions")
    /// The user's own statusLine command (if they had one) that we keep running.
    static let statuslinePassthrough = support.appendingPathComponent("statusline-passthrough")
    /// Same, for the Antigravity CLI's status line.
    static let agyStatuslinePassthrough = support.appendingPathComponent("agy-statusline-passthrough")
    /// Same, for each other Claude login folder. Folders that share one settings file share the command too.
    static func statuslinePassthrough(_ claudeHome: String) -> URL {
        let settings = { (home: String) in URL(fileURLWithPath: home + "/settings.json").resolvingSymlinksInPath() }
        if claudeHome == claude || settings(claudeHome) == settings(claude) { return statuslinePassthrough }
        return support.appendingPathComponent("statusline-passthrough" + claudeHome.replacingOccurrences(of: "/", with: "-"))
    }
    static let home = ProcessInfo.processInfo.environment["AGENTSIGNAL_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
    /// Claude Code's normal login folder. Others are named by CLAUDE_CONFIG_DIR (see Logins.swift).
    static let claude = home + "/.claude"
    /// True in tests and demo mode. Then AgentSignal never reads your real Claude login or runs the real Codex CLI.
    static let homeIsFake = ProcessInfo.processInfo.environment["AGENTSIGNAL_HOME"] != nil
}

enum HookCLI {
    static func run(_ args: [String]) -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let payload = readPayload(input)
        let env = ProcessInfo.processInfo.environment

        if args.first == "statusline" {
            if args.dropFirst().first == "agy" { runAgyStatusline(payload: payload, input: input) }
            runStatusline(payload: payload, input: input, env: env)
        }

        guard let agent = AgentKind(rawValue: args.dropFirst().first ?? "") else { exit(0) }
        let eventName = payload["hook_event_name"]?.string ?? payload["hookEventName"]?.string ?? "Unknown"
        let agentProcess = findAgentProcess(named: agent == .agy ? "agy" : agent.rawValue)

        // Keep the queue useful while the app is closed without retaining tool results or raw prompts.
        let fields = ["session_id", "conversationId", "cwd", "workspacePaths", "transcript_path", "transcriptPath", "notification_type", "source",
                      "agent_id", "request_id"]
        var queued = payload.filter { fields.contains($0.key) }
        // Read here, not in the app: macOS would ask before letting the app look into Documents or Desktop.
        if let repo = GitRepo(folder: payload["cwd"]?.string ?? "") {
            queued["git_root"] = .string(repo.root)
            queued["git_repo"] = repo.name.map { .string($0) }
        }
        if ["UserPromptSubmit", "PreInvocation"].contains(eventName) {
            let keys = ["prompt", "user_prompt", "userPrompt", "userMessage", "user_message"]
            if let raw = keys.lazy.compactMap({ payload[$0]?.string }).first, let ask = ClaudeApp.ask(in: raw) {
                queued["askPreview"] = .string(ask)
            }
        }
        if ["PermissionRequest", "Notification", "StopFailure"].contains(eventName) {
            queued["tool_name"] = payload["tool_name"]
            // You see all of what you allow, unless it holds a whole file: then its start and its end.
            func short(_ text: String) -> JSONValue { .string(text.count > 10_000 ? text.prefix(400) + " … " + text.suffix(400) : text) }
            queued["tool_input"] = payload["tool_input"].map { short($0.summary) }
            queued["message"] = payload["message"]?.string.map(short)
            if eventName == "StopFailure" { queued["last_assistant_message"] = payload["last_assistant_message"]?.string.map(short) }
        }
        queued["tool_call"] = toolCall(payload).map { .string($0) }
        // Codex's desktop app lets its own reviewer answer most requests ("Approve for me"), but the
        // hook still runs first. Which reviewer answers is only in the session's log.
        if eventName == "PermissionRequest", agent == .codex, let log = payload["transcript_path"]?.string,
           let reviewer = codexReviewer(log: log) {
            queued["approvals_reviewer"] = .string(reviewer)
        }
        var event = HookEvent(
            agent: agent, event: eventName, time: Date(), payload: queued,
            agentPid: agentProcess?.pid, tty: agentProcess?.tty,
            bundleID: env["__CFBundleIdentifier"], termProgram: env["TERM_PROGRAM"],
            configDir: configDir(for: agent, env: env, args: args))

        // Optional: let the popover answer permission prompts. Off unless the file exists.
        let waitSeconds = (try? String(contentsOf: Paths.answerPermissions)).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        // Claude's questions and plans need more than a yes or no, so those are answered in Claude.
        if eventName == "PermissionRequest", agent == .claude || agent == .codex, waitSeconds > 0,
           queued["approvals_reviewer"]?.string != "auto_review", !openQuestions.contains(payload["tool_name"]?.string ?? "") {
            let id = UUID().uuidString
            event.decisionID = id
            event.helperPid = getpid()
            append(event)
            if let answer = waitForDecision(id: id, seconds: waitSeconds) {
                print(permissionOutput(allow: answer))
            }
            append(HookEvent(agent: agent, event: "PermissionResolved", time: Date(), payload: queued,
                             configDir: event.configDir, decisionID: id))
            exit(0)
        }

        append(event)
        exit(0)
    }

    /// Reads what the agent sent. Text that was cut off can end in half a character or half an emoji
    /// ("\ud83d"), which the decoder refuses: those are taken out, and the rest is read.
    private static func readPayload(_ input: Data) -> [String: JSONValue] {
        if let payload = try? JSONDecoder().decode([String: JSONValue].self, from: input) { return payload }
        let wholeOrOther = #"\\u[dD][89abAB]\w{2}\\u[dD][c-fC-F]\w{2}|\\(?!u[dD][89a-fA-F])[\s\S]"#
        let text = String(decoding: input, as: UTF8.self)
            .replacingOccurrences(of: "(" + wholeOrOther + #")|\\u[dD][89a-fA-F]\w{2}"#, with: "$1", options: .regularExpression)
        return (try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))) ?? [:]
    }

    /// Claude's tools that ask you something Allow or Deny can't answer.
    static let openQuestions = ["AskUserQuestion", "ExitPlanMode"]

    /// A fingerprint of a tool and its input, to tell which call a later event is about without keeping what it says.
    private static func toolCall(_ payload: [String: JSONValue]) -> String? {
        guard let tool = payload["tool_name"]?.string, let input = payload["tool_input"] else { return nil }
        let text = tool + " " + input.summary
        return SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The newest approvals_reviewer setting in a Codex session log ("user" or "auto_review").
    /// The logs grow to hundreds of MB, so it reads back from the end, a little more each time.
    static func codexReviewer(log: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: log) else { return nil }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        let key = #""approvals_reviewer""#
        for span: UInt64 in [256 << 10, 4 << 20, 32 << 20] {
            let start = size > span ? size - span : 0
            try? file.seek(toOffset: start)
            let text = String(decoding: (try? file.readToEnd()) ?? Data(), as: UTF8.self)
            if let found = text.range(of: key, options: .backwards) {
                // "approvals_reviewer":"auto_review" or "approvals_reviewer": "auto_review"
                let value = text[found.upperBound...].drop { $0 == ":" || $0 == " " || $0 == "\"" }.prefix { $0 != "\"" }
                return value.isEmpty ? nil : String(value)
            }
            if start == 0 { break }
        }
        return nil
    }

    // MARK: Claude status line: records the 5-hour and weekly limits, then runs the user's own status line.

    private static func runStatusline(payload: [String: JSONValue], input: Data, env: [String: String]) -> Never {
        let home = configDir(for: .claude, env: env, args: [])
        if let limits = payload["rate_limits"] {
            let slim: [String: JSONValue] = ["rate_limits": limits, "session_id": payload["session_id"] ?? .null]
            append(HookEvent(agent: .claude, event: "StatusLine", time: Date(), payload: slim,
                             configDir: home))
        }
        runPassthrough(Paths.statuslinePassthrough(home), input: input)
        exit(0)
    }

    // MARK: Antigravity CLI status line: agy hands its own quota to its status line command.
    // AgentSignal keeps only the quota and plan (not the email or anything else), then runs
    // the user's own status line. Nothing here contacts Google or reads a login.

    private static func runAgyStatusline(payload: [String: JSONValue], input: Data) -> Never {
        if let quota = payload["quota"] {
            let slim: [String: JSONValue] = ["quota": quota, "plan_tier": payload["plan_tier"] ?? .null]
            append(HookEvent(agent: .agy, event: "StatusLine", time: Date(), payload: slim, configDir: Paths.home + "/.gemini"))
        }
        runPassthrough(Paths.agyStatuslinePassthrough, input: input)
        exit(0)
    }

    /// Runs the user's own status line command (saved when we installed ours), with the same input.
    private static func runPassthrough(_ file: URL, input: Data) {
        guard let command = try? String(contentsOf: file), !command.isEmpty else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let stdin = Pipe()
        process.standardInput = stdin
        try? process.run()
        stdin.fileHandleForWriting.noSigPipe()   // a command that ignores its input closes it early
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    // MARK: Helpers

    static func configDir(for agent: AgentKind, env: [String: String], args: [String]) -> String {
        if let i = args.firstIndex(of: "--home"), i + 1 < args.count { return args[i + 1] }
        switch agent {
        case .claude:
            var home = env["CLAUDE_CONFIG_DIR"] ?? ""
            while home.count > 1, home.hasSuffix("/") { home.removeLast() }   // as the shell completes it: still the same folder
            return home.isEmpty ? Paths.claude : home
        case .codex: return env["CODEX_HOME"] ?? Paths.home + "/.codex"
        case .agy: return Paths.home + "/.gemini"
        case .opencode: return Paths.home + "/.local/share/opencode"
        }
    }

    private static func append(_ event: HookEvent) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard var line = try? encoder.encode(event) else { return }
        line.append(0x0A)
        let fd = open(Paths.events.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    private static func waitForDecision(id: String, seconds: Double) -> Bool? {
        let file = Paths.decisions.appendingPathComponent(id)
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let text = try? String(contentsOf: file) {
                try? FileManager.default.removeItem(at: file)
                return text.hasPrefix("allow")
            }
            usleep(250_000)
        }
        return nil
    }

    private static func permissionOutput(allow: Bool) -> String {
        let decision = allow ? #"{"behavior":"allow"}"# : #"{"behavior":"deny","message":"Denied from AgentSignal"}"#
        return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":"# + decision + "}}"
    }

    /// Walks up from this hook process to the agent process, so the app can check if it is
    /// still alive and find its terminal tab.
    private static func findAgentProcess(named name: String) -> (pid: Int32, tty: String?)? {
        var pid = getppid()
        var fallback: (Int32, String?)?
        for _ in 0..<8 {
            guard pid > 1, let info = processInfo(pid) else { break }
            if fallback == nil, pid != getppid() { fallback = (pid, info.tty) }
            // The Claude CLI's process is named after its version ("2.1.332"), so check the executable path too.
            if info.name.lowercased().contains(name) || executablePath(pid).contains("/\(name)/") { return (pid, info.tty) }
            pid = info.parent
        }
        return fallback
    }

    private static func executablePath(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer).lowercased()
    }

    private static func processInfo(_ pid: Int32) -> (name: String, parent: Int32, tty: String?)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let dev = info.kp_eproc.e_tdev
        var tty: String?
        if dev != -1, let cName = devname(dev, S_IFCHR) { tty = "/dev/" + String(cString: cName) }
        return (name, info.kp_eproc.e_ppid, tty)
    }
}
