import AppKit

/// Everything that acts on a session outside this app: open, reveal, stop, resume, start new.
/// None of it talks to an agent's servers; it only uses local apps, terminals and signals.
enum Actions {

    // MARK: Open where it lives

    static func open(_ session: Session) {
        if let tty = session.tty, !validTTY(tty) { return }
        if let tty = session.tty, openTmux(pane: tty) { return }
        switch session.runsIn {
        case .terminal where session.tty != nil:
            focusTerminal(tty: session.tty!)
        case .iterm where session.tty != nil:
            focusITerm(tty: session.tty!)
        case .ghostty:
            if !focusGhostty(tty: session.tty) { activate(bundleID: "com.mitchellh.ghostty") }
        case .cloud:
            if let page = Online.webPage(of: session) { NSWorkspace.shared.open(page) }
        case .codexApp:
            // The Codex app opens a chat straight from its link (codex://threads/<id>).
            run("/usr/bin/open", ["codex://threads/\(session.id)"])
        case .other where session.agent == .codex && session.tty == nil:
            run("/usr/bin/open", ["codex://threads/\(session.id)"])
        default:
            // Apps and terminals without tab scripting: bring the app to the front.
            if let id = session.runsIn.bundleID { activate(bundleID: id) }
            // Unknown and no terminal tab: it came from the agent's own app.
            else if session.tty == nil, let id = RunsIn.desktopApp(of: session.agent)?.bundleID { activate(bundleID: id) }
            // opencode doesn't say where it runs: find the app its process runs under
            // (Ghostty, Terminal, the opencode app…), preferring one working in the session's folder.
            // Otherwise it's the opencode desktop app, if that's open.
            else if session.agent == .opencode {
                let desktopOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: OpenCode.desktopBundleID).isEmpty
                if let app = hostApp(ofProcess: "opencode", folder: session.folder, onlyInFolder: desktopOpen), let id = app.bundleIdentifier {
                    if id != "com.mitchellh.ghostty" || !focusGhostty(tty: session.tty) { activate(bundleID: id) }
                } else if desktopOpen {
                    activate(bundleID: OpenCode.desktopBundleID)
                } else if let url = OpenCode.webURL() {
                    // The desktop app is closed but its server still runs: open its web page.
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    /// A session in tmux: its tty is a tmux pane, not a terminal tab. Shows that pane, then the tab tmux
    /// is open in, or a new one if it isn't open anywhere. False when the tty isn't a tmux pane.
    private static func openTmux(pane tty: String) -> Bool {
        guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first(where: FileManager.default.isExecutableFile) else { return false }
        let panes = output(tmux, ["list-panes", "-a", "-F", "#{pane_tty} #{pane_id} #{session_id}"]).split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        guard let pane = panes.first(where: { $0.count == 3 && $0[0] == tty }) else { return false }
        _ = output(tmux, ["select-window", "-t", pane[1], ";", "select-pane", "-t", pane[1]])

        let clients = output(tmux, ["list-clients", "-t", pane[2], "-F", "#{client_tty} #{client_pid}"]).split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        guard let client = clients.first(where: { $0.count == 2 && validTTY($0[0]) }), let pid = Int32(client[1]), let app = hostApp(ofPID: pid) else {
            runInTerminal("\(shellQuote(tmux)) attach -t \(shellQuote(pane[2]))", folder: Paths.home, account: nil)
            return true
        }
        switch app.bundleIdentifier {
        case "com.apple.Terminal": focusTerminal(tty: client[0])
        case "com.googlecode.iterm2": focusITerm(tty: client[0])
        case "com.mitchellh.ghostty" where focusGhostty(tty: client[0]): break
        case let id?: activate(bundleID: id)
        case nil: break
        }
        return true
    }

    static func reveal(folder: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
    }

    /// Only terminal sessions can be stopped from here. Codex and Claude app sessions share one
    /// process for many chats, so a signal would stop all of them.
    static func canStop(_ session: Session) -> Bool {
        session.pid != nil && session.status != .stopped && session.tty != nil
            && ![.claudeApp, .codexApp, .antigravityApp].contains(session.runsIn)
    }

    static func stop(_ session: Session) {
        guard canStop(session), let pid = session.pid, pid > 1 else { return }
        kill(pid, SIGINT)
    }

    // MARK: Resume and start new, in a terminal

    static func canResume(_ session: Session) -> Bool {
        session.status == .stopped && (session.agent == .claude || session.agent == .codex) && session.runsIn != .cloud
    }

    static func resume(_ session: Session, account: Account?) {
        // The folder it was started with: its agent can't find it from another one.
        let account = session.configDir.map { Account(agent: session.agent, configDir: $0) } ?? account
        switch session.agent {
        case .claude: runInTerminal("claude --resume \(shellQuote(session.id))", folder: session.folder, account: account)
        case .codex: runInTerminal("codex resume \(shellQuote(session.id))", folder: session.folder, account: account)
        default: break
        }
    }

    static func newSession(agent: AgentKind, folder: String, account: Account?) {
        let command = switch agent {
        case .claude: "claude"
        case .codex: "codex"
        case .agy: "agy"
        case .opencode: "opencode"
        }
        runInTerminal(command, folder: folder, account: account)
    }

    static func canSignIn(_ agent: AgentKind) -> Bool { (agent == .claude ? Online.claudeCLI : Online.codexCLI) != nil }

    /// Opens a terminal where Claude Code or Codex signs in to the account of one login folder, through your browser.
    static func signIn(_ agent: AgentKind, home: String) {
        guard let cli = agent == .claude ? Online.claudeCLI : Online.codexCLI else { return }
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)   // Codex doesn't make it itself
        runInTerminal(shellQuote(cli) + (agent == .claude ? " auth login" : " login"), folder: Paths.home, account: Account(agent: agent, configDir: home))
    }

    /// Opens the terminal chosen in Settings and runs the command in the folder, with the
    /// account's config folder set so the right login is used.
    static func runInTerminal(_ command: String, folder: String, account: Account?) {
        var env = ""
        if let account {
            let defaultDir = Paths.home + (account.agent == .claude ? "/.claude" : "/.codex")
            if account.agent == .claude, account.configDir != defaultDir { env = "CLAUDE_CONFIG_DIR=\(shellQuote(account.configDir)) " }
            if account.agent == .codex, account.configDir != defaultDir { env = "CODEX_HOME=\(shellQuote(account.configDir)) " }
        }
        let line = "cd \(shellQuote(folder)) && \(env)\(command)"

        guard line.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        if UserDefaults.standard.string(forKey: "terminal") == "ghostty" {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", "Ghostty", "--args", "-e", "/bin/zsh", "-lic", line]
            try? process.run()
        } else {
            let escaped = line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            runAppleScript("tell application \"Terminal\"\n do script \"\(escaped)\"\n activate\nend tell")
        }
    }

    // MARK: Helpers

    /// Brings an app to the front and shows its window, like clicking it in the Dock.
    /// `open -b` is used because macOS won't let a menu bar app hand over focus with
    /// NSWorkspace.openApplication when the app is already running.
    static func activate(bundleID: String) {
        run("/usr/bin/open", ["-b", bundleID])
    }

    private static func focusTerminal(tty: String) {
        runAppleScript("""
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        set selected of t to true
                        set index of w to 1
                    end if
                end repeat
            end repeat
            activate
        end tell
        """)
    }

    private static func focusITerm(tty: String) {
        runAppleScript("""
        tell application "iTerm2"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(tty)" then
                            select t
                            select w
                        end if
                    end repeat
                end repeat
            end repeat
            activate
        end tell
        """)
    }

    /// Ghostty 1.3+ can be scripted: focus the tab whose terminal is the session's tty
    /// (e.g. /dev/ttys003). Returns false on older Ghostty or when no tab matches.
    static func focusGhostty(tty: String?) -> Bool {
        guard let tty, validTTY(tty) else { return false }
        return runAppleScript("""
        tell application "Ghostty"
            set found to (every terminal whose tty is "\(tty)")
            if (count of found) is 0 then return false
            focus (first item of found)
            activate
            return true
        end tell
        """)?.booleanValue == true
    }

    /// The app a running process lives under: walk up its parent processes until one is a
    /// regular app (a terminal, or the agent's own desktop app).
    /// `onlyInFolder`: ignore processes working in other folders.
    static func hostApp(ofProcess name: String, folder: String, onlyInFolder: Bool = false) -> NSRunningApplication? {
        let pids = output("/usr/bin/pgrep", ["-x", name]).split(separator: "\n").compactMap { Int32($0) }
        // Processes working in the session's folder first.
        let inFolder = pids.filter { cwd(of: $0) == folder }
        let ordered = onlyInFolder ? inFolder : inFolder + pids.filter { !inFolder.contains($0) }
        return ordered.lazy.compactMap(hostApp(ofPID:)).first
    }

    private static func hostApp(ofPID pid: Int32) -> NSRunningApplication? {
        var current = pid
        while current > 1 {
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy == .regular { return app }
            guard let parent = Int32(output("/bin/ps", ["-o", "ppid=", "-p", "\(current)"]).trimmingCharacters(in: .whitespacesAndNewlines)) else { break }
            current = parent
        }
        return nil
    }

    private static func cwd(of pid: Int32) -> String {
        // lsof prints "p<pid>", "fcwd", "n<path>"
        output("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"])
            .split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) } ?? ""
    }

    private static func output(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static func run(_ tool: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try? process.run()
    }

    @discardableResult
    private static func runAppleScript(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("AgentSignal AppleScript error: \(error)") }
        return error == nil ? result : nil
    }

    private static func validTTY(_ tty: String) -> Bool {
        tty.range(of: #"\A/dev/tty[A-Za-z0-9]+\z"#, options: .regularExpression) != nil
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
