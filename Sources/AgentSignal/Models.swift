import Foundation

// Everything the app knows lives in these few types. They are saved as one JSON file
// (see Store.swift). A field added later must be Optional, so older saved files still load.

enum AgentKind: String, Codable, CaseIterable, Identifiable {
    case claude, codex, agy, opencode
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "Antigravity"
        case .opencode: "opencode"
        }
    }
}

enum SessionStatus: String, Codable, CaseIterable {
    case starting, working, needsYou, finished, stopped
    case untracked   // a Claude app project: it runs in the cloud and nothing reports its status

    var label: String {
        switch self {
        case .starting: "Starting"
        case .working: "Working"
        case .needsYou: "Needs you"
        case .finished: "Finished"
        case .stopped: "Stopped"
        case .untracked: "Untracked"
        }
    }
}

/// Where the session is running, so "Open" can bring the right thing to the front.
enum RunsIn: String, Codable {
    case terminal, iterm, ghostty, warp, vscode, cursor, claudeApp, codexApp, antigravityApp, cloud, other

    var label: String {
        switch self {
        case .terminal: "Terminal"
        case .iterm: "iTerm2"
        case .ghostty: "Ghostty"
        case .warp: "Warp"
        case .vscode: "VS Code"
        case .cursor: "Cursor"
        case .claudeApp: "Claude app"
        case .codexApp: "Codex app"
        case .antigravityApp: "Antigravity app"
        case .cloud: "Cloud"
        case .other: "Unknown"
        }
    }

    var bundleID: String? {
        switch self {
        case .terminal: "com.apple.Terminal"
        case .iterm: "com.googlecode.iterm2"
        case .ghostty: "com.mitchellh.ghostty"
        case .warp: "dev.warp.Warp-Stable"
        case .vscode: "com.microsoft.VSCode"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .claudeApp: "com.anthropic.claudefordesktop"
        case .codexApp: "com.openai.codex"
        case .antigravityApp: "com.google.antigravity"
        case .cloud, .other: nil
        }
    }

    /// The agent's own desktop app, if it has one.
    static func desktopApp(of agent: AgentKind) -> RunsIn? {
        switch agent {
        case .claude: .claudeApp
        case .codex: .codexApp
        case .agy: .antigravityApp
        case .opencode: nil
        }
    }

    static func from(bundleID: String?, termProgram: String?) -> RunsIn {
        let id = (bundleID ?? "").lowercased()
        let term = (termProgram ?? "").lowercased()
        if id.contains("anthropic") { return .claudeApp }
        if id.contains("openai") || id.contains("codex") { return .codexApp }
        if id.contains("antigravity") { return .antigravityApp }
        if id == "com.apple.terminal" || term == "apple_terminal" { return .terminal }
        if id.contains("iterm") || term == "iterm.app" { return .iterm }
        if id.contains("ghostty") || term == "ghostty" { return .ghostty }
        if id.contains("warp") || term == "warpterminal" { return .warp }
        if id.contains("todesktop") || id.contains("cursor") { return .cursor }
        if id.contains("vscode") || term == "vscode" { return .vscode }
        return .other
    }
}

struct Project: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Sessions whose folder is inside one of these folders belong to this project.
    var folders: [String] = []
    var note: String = ""
    var created = Date()
    /// Hidden from the lists until one of its sessions does something again.
    var hidden: Bool?
    /// A Claude app project (it runs on Anthropic's servers). The app keeps only its name on
    /// this Mac, so it has no live status; sessions it starts on this Mac join it.
    var claudeProject: Bool?
    /// The GitHub repo its sessions work in ("owner/name"), when known. Tells two repos of the same name apart.
    var repo: String?
    /// The name it was found under, kept when you rename it, so new sessions still find it.
    var originalName: String?
    /// Its place in the project lists once you have dragged projects into your own order.
    /// Projects without one (new ones) follow, A to Z.
    var order: Int?
    /// Made for its folder on purpose (by you, or as a Codex project), so repos inside that folder belong to it too.
    var ownsFolder: Bool?

    /// Whether sessions of a repo, Claude app project or Codex project called `name` belong here.
    func matches(_ name: String, repo other: String? = nil) -> Bool {
        if let repo, let other { return repo.lowercased() == other.lowercased() }
        return [self.name, originalName].contains { $0?.caseInsensitiveCompare(name) == .orderedSame }
    }
}

struct Session: Codable, Identifiable, Hashable {
    /// The agent's own session id (Claude/Codex session_id, Antigravity conversationId).
    var id: String
    var agent: AgentKind
    var projectID: UUID?
    var accountID: UUID?
    var machine: String
    var folder: String
    var title: String
    /// True once you rename it, so the agent's own title no longer replaces yours.
    var renamed: Bool?
    /// True once you pick its project yourself, so nothing moves it to another one.
    var moved: Bool?
    /// True once you pick its account yourself.
    var pickedAccount: Bool?
    /// True once you bring it back with Show, so AgentSignal's own cleanups don't hide it again.
    var keepShown: Bool?
    /// The agent's config folder it was started with (~/.codex-work …). Two folders can share one account.
    var configDir: String?
    /// The title the Claude app last gave it, and the Codex project it was last in. Only a change there reaches the card.
    var appTitle: String?
    var codexProject: String?
    /// The title is our guess (a Claude project thread's first request), so the app's own title
    /// replaces it when one comes.
    var guessedTitle: Bool?
    /// Its title online: its Remote Control copy's (see bridgeID), or that of the Claude project thread it works for.
    var cloudTitle: String?
    /// The cloud session of the Claude project thread that started this one on this Mac, without the prefix.
    var threadID: String?
    /// The start of the latest request you sent it, shown as the card's small second line.
    var lastAsk: String?
    /// The Claude app's one-line note on where the session stands after its latest turn. Shown
    /// instead of your request while it is current.
    var lastReport: String?
    /// Which note that is, and the one that was there when you sent your latest request: that one is about an older turn.
    var noteID: String?
    var oldNoteID: String?
    /// On a grey cloud card: when one of its cloud sessions last ran a command on this Mac.
    var lastCommand: Date?
    /// false from a session's first hook event until the agent is asked something. A session that
    /// stops while this is still false was opened and closed without any work, and is hidden.
    /// nil for sessions from before this existed, and for ones that don't come from hooks.
    var didWork: Bool?
    /// Its Remote Control copy in Anthropic's session list, without the prefix (cse_X and session_X are
    /// the same session), so that copy isn't shown as a second card.
    var bridgeID: String?
    /// The Claude project (chan_…) whose list of threads this cloud card comes from (see Store.syncProject).
    var claudeProjectID: String?
    /// The Claude app's own id for this session (local_…). It stays when the Claude Code id behind it changes.
    var appRecordID: String?
    var runsIn: RunsIn = .other
    var status: SessionStatus = .starting
    var statusSince = Date()
    var lastActivity = Date()
    var started = Date()
    var pid: Int32?
    var tty: String?
    var transcriptPath: String?
    /// What the agent is waiting on, oldest first. An agent's helpers can each ask something at the same
    /// time: the card shows the oldest, and the next one once that is answered.
    var requests: [Request]?
    struct Request: Codable, Hashable {
        /// The question or permission, as the card shows it.
        var text: String
        /// Set while a permission hook is waiting for Allow/Deny from the app.
        var decisionID: String?
        /// Which helper (sub-agent) asked. nil: the agent itself.
        var helper: String?
        /// opencode's own id of the request, which its answer names again.
        var id: String?
        /// The tool call it is about (see HookCLI.toolCall).
        var toolCall: String?
        /// The hook helper that waits for your answer. Once it is gone, Allow and Deny do nothing.
        var helperPid: Int32?
    }
    var waitingFor: String? { requests?.first?.text }
    var pendingDecisionID: String? { requests?.first?.decisionID }
    /// The turn ended on an error, so the agent is idle but the card still needs you.
    var endedOnError: Bool?
    /// Needs you because the Claude app's or the cloud's record says so, not because of a hook event.
    var waitsInApp: Bool { status == .needsYou && requests == nil && endedOnError != true }
    var note: String = ""
    /// Hidden from the lists until the agent does something again in this session.
    var hidden: Bool?
    /// Set when you mark it finished or stopped, or hide it. The Claude app's and the cloud's records
    /// still say what they said when you did, so they don't bring the card back until the session
    /// does something new there: a status other than `was`, or a new note on where it stands
    /// (see Store.follow). Their activity times alone don't count: they move without a new turn.
    var dismissed: Dismissal?
    struct Dismissal: Codable, Hashable { var was: SessionStatus; var report: String? }
    /// Added by hand (for something AgentSignal can't see, like an agent on another machine).
    /// You set its status yourself; nothing changes it automatically.
    var manual: Bool?
}

struct UsageWindow: Codable, Hashable {
    var name: String          // "5-hour", "Weekly" or "Monthly"
    var usedPercent: Double
    /// The number shown everywhere, so an alert and its bar always agree.
    var percent: Int { Int(usedPercent.rounded()) }
    /// From here on the bar turns orange, Attention lists it and a pop-up is sent.
    var nearlyFull: Bool { percent >= 85 }
    var resetsAt: Date?

    /// The reset time to the nearest minute. Two answers about one window can differ by a fraction of a second.
    var resetMinute: Double { ((resetsAt?.timeIntervalSince1970 ?? 0) / 60).rounded() * 60 }

    /// Two sources can read the reset time of one window a few minutes apart.
    func isSameWindow(as other: UsageWindow) -> Bool { name == other.name && abs(resetMinute - other.resetMinute) <= 600 }

    /// How long the window lasts, from its name ("5-hour", "Weekly", "Weekly Fable", "Monthly"). Nil for others.
    var length: TimeInterval? {
        name.hasPrefix("5-hour") ? 5 * 3600 : name.hasPrefix("Weekly") ? 7 * 86400 : name.hasPrefix("Monthly") ? 30 * 86400 : nil
    }

    /// The pace mark: how far through the window we are (0 to 1), which is where usage would be if
    /// you spread the limit evenly. Nil when the window has no known length or reset time.
    func evenPace(now: Date = Date()) -> Double? {
        guard let length, let resetsAt else { return nil }
        let left = resetsAt.timeIntervalSince(now)
        guard left > 0, left <= length else { return nil }
        return 1 - left / length
    }

    /// When the limit runs out if you keep the pace you've had so far in this window, but only if
    /// that's before it resets. Quiet in the first tenth of a window, when one prompt looks like a lot.
    func runsOut(now: Date = Date()) -> Date? {
        guard let pace = evenPace(now: now), let length, let resetsAt,
              pace >= 0.1, usedPercent >= 10, usedPercent < 100 else { return nil }
        let percentPerSecond = usedPercent / (pace * length)
        let out = now.addingTimeInterval((100 - usedPercent) / percentPerSecond)
        return out < resetsAt ? out : nil
    }
}

struct Account: Codable, Identifiable, Hashable {
    var id = UUID()
    var agent: AgentKind
    var label: String = "Personal"   // Personal, Business, or anything you like
    /// True once you type the label yourself, so a new plan no longer changes it.
    var renamed: Bool?
    var email: String = ""
    /// The agent's config folder that identifies this login (~/.claude, ~/.codex, ~/.codex-work …).
    var configDir: String
    var usage: [UsageWindow] = []
    var usageUpdated: Date?
    /// When the agent last reported these limits (Codex only reports them when you send a message).
    var usageAsOf: Date?
    /// Plan name as the agent's own logs report it, e.g. "Business Pro Lite".
    var plan: String?
    /// Codex only: one login can switch between workspaces (Personal, Business) inside the app,
    /// each with its own limits, so each gets its own account. This is the plan in its latest reading
    /// ("plan:self_serve_business_prolite", "plan:pro"). It says whether the account is Business or
    /// Personal, and it changes when you change plans (see Store.isCodexAccount).
    /// For Claude: who the folder was signed in to at the last look, "Business you@example.com" (see Store.followClaudeLogins).
    var workspace: String?
    /// Its place in your own order, once you have dragged a usage card. Accounts without one come after, as found.
    var order: Int?

    /// The limits that still count: a window whose reset time has passed has no current number.
    var currentUsage: [UsageWindow] { usage.filter { ($0.resetsAt ?? .distantFuture) > Date() } }

    var isBusiness: Bool { label.lowercased().contains("business") || label.lowercased().contains("work") }
    var title: String { "\(agent.displayName) · \(label)" }
}

struct AppData: Codable, Equatable {
    var projects: [Project] = []
    var sessions: [Session] = []
    var accounts: [Account] = []
    /// Ids of sessions you removed, newest last, so syncing doesn't add them back (see Store.remove).
    var removedSessions: [String]?
    /// Claude app project entries already seen, so only new ones add a card (see Store.syncClaudeProjects).
    var knownClaudeProjects: [String]?
    /// Accounts you removed, so their usage cards don't come back (see Store.accountFor).
    var removedAccounts: [Account]?
    /// Sessions you hid or removed in the middle of a turn (see Store.putAway).
    var putAwayMidTurn: [PutAway]?
    struct PutAway: Codable, Equatable { var id: String; var agent: AgentKind; var pid: Int32?; var at = Date() }
}

extension AppData {
    /// Leaves out a session, project or account this version can't read, instead of losing the whole list.
    init(from decoder: Decoder) throws {
        struct Readable<T: Decodable>: Decodable {
            let value: T?
            init(from decoder: Decoder) { value = try? T(from: decoder) }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = try c.decode([Readable<Project>].self, forKey: .projects).compactMap(\.value)
        sessions = try c.decode([Readable<Session>].self, forKey: .sessions).compactMap(\.value)
        accounts = try c.decode([Readable<Account>].self, forKey: .accounts).compactMap(\.value)
        removedSessions = try c.decodeIfPresent([String].self, forKey: .removedSessions)
        knownClaudeProjects = try c.decodeIfPresent([String].self, forKey: .knownClaudeProjects)
        removedAccounts = try c.decodeIfPresent([Account].self, forKey: .removedAccounts)
        putAwayMidTurn = try c.decodeIfPresent([PutAway].self, forKey: .putAwayMidTurn)
    }
}

/// One line written by the hook helper (see HookCLI.swift) into events.jsonl.
struct HookEvent: Codable {
    var agent: AgentKind
    var event: String
    var time: Date
    var payload: [String: JSONValue]
    var agentPid: Int32?
    var tty: String?
    var bundleID: String?
    var termProgram: String?
    var configDir: String
    var decisionID: String?
    /// The hook helper itself, while it waits for that decision.
    var helperPid: Int32?
}

/// Minimal JSON value so hook payloads can be stored without knowing every field.
enum JSONValue: Codable, Hashable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var string: String? { if case .string(let v) = self { return v }; return nil }
    var number: Double? { if case .number(let v) = self { return v }; return nil }
    var array: [JSONValue]? { if case .array(let v) = self { return v }; return nil }
    subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }

    /// Short human text for tool inputs ("npm install swiftlint").
    var summary: String {
        switch self {
        case .string(let v): return v
        case .number(let v): return String(v)
        case .bool(let v): return String(v)
        case .null: return ""
        case .array(let a): return a.map(\.summary).joined(separator: " ")
        case .object(let o):
            // Claude's questions (AskUserQuestion) and plans (ExitPlanMode).
            if let question = o["questions"]?.array?.first?["question"]?.string ?? o["plan"]?.string { return question }
            for key in ["command", "file_path", "path", "url", "pattern", "description"] {
                if let v = o[key]?.string { return v }
            }
            return o.keys.sorted().joined(separator: ", ")
        }
    }
}

/// What the main window's columns sort by.
extension Session {
    /// Needs you first, then working, finished, stopped, untracked.
    var statusRank: Int {
        switch status {
        case .needsYou: 0
        case .working, .starting: 1
        case .finished: 2
        case .stopped: 3
        case .untracked: 4
        }
    }
    var sortTitle: String { title.lowercased() }
    var agentLabel: String { agent == .claude && runsIn == .claudeApp ? "Claude app" : agent.displayName + (agent == .claude ? " Code" : "") }
    /// Sessions of one account end up next to each other.
    var accountKey: String { accountID?.uuidString ?? "" }
}
