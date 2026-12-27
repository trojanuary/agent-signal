import XCTest
@testable import AgentSignal

/// Random numbers that repeat: the same seed always tells the same story.
private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
    /// One of the names, as often as its weight says.
    mutating func roll(_ choices: [(String, Int)]) -> String {
        var n = below(choices.reduce(0) { $0 + $1.1 })
        for (name, weight) in choices { if n < weight { return name }; n -= weight }
        return choices[0].0
    }
}

/// What an agent is really doing, so the next thing it does follows its own grammar.
private struct Agent {
    enum Phase { case notStarted, idle, working, asking, ended }
    var id: String
    var kind: AgentKind
    var folder: String
    var phase = Phase.notStarted
    var toolOpen = false        // a PreToolUse without its PostToolUse yet
    var decision: String?       // the hook that waits for Allow or Deny from AgentSignal
    var answered: Bool?         // you answered in AgentSignal: allow or deny
    var pid: Int32?             // its process, in stories with real processes
    var filePid: Int32 = 0      // Claude Code's own file about it is ~/.claude/sessions/<filePid>.json
    var fileSaysIdle = false
    var replaced = false        // /clear: its process now runs another session
    var turns = 0
}

/// What its card should show, kept by simple rules that don't look at the app.
private struct Card {
    var title: String
    var project: Int
    var status = SessionStatus.starting
    var waiting: String?
    var hidden = false
    var didWork = false
    var error = false           // the turn ended on an error
    var decision: String?
    var changes = 0             // counts status changes; a snooze is for one of them
    var snoozed: (change: Int, secondsLeft: Double)?
    var changedNow = true       // the status changed in this step
    var renamed = false
    var cloud = false           // a Codex cloud task or a Claude project thread: only their lists say what it does
    var report = ""             // the list's latest note on where it stands
    var turns = 0               // how many of its turns the card has seen
    var at = Date()             // its last activity when the app last looked
    var dismissed: (was: SessionStatus, report: String)?   // what the list said when you marked or hid it
}

/// A Codex cloud task or a Claude project thread, as its list reports it.
private struct Cloud {
    var id: String
    var thread: Bool            // a Claude project thread; otherwise a Codex cloud task
    var home: String            // the task's repo, or the thread's project
    var title: String
    var status = SessionStatus.working
    var report = ""
    var at = Date()             // last activity
    var listed = true
    var turns = 1
}

private struct Proj {
    var folders: [String]
    var name: String
    var firstName = ""
    var hidden = false
    var uuid: UUID?
    var removed = false
}

/// Thousands of random but realistic stories, checked by rules instead of by hand.
///
/// Each story has a few sessions of Claude Code, Codex and Antigravity that behave by their own grammar
/// (Claude: SessionStart, then turns of UserPromptSubmit, tools, maybe a permission, then Stop, an error
/// or Esc, then SessionEnd, /clear or a closed terminal), plus Codex cloud tasks and Claude project threads
/// that only their lists report. Between their steps you hide, remove, rename, mark, snooze and answer,
/// the app restarts or is closed for a while, and time passes. After every step the rules in `check` must hold:
/// a removed card stays away until a new request, a hidden one until a new request or a question, a name you
/// gave stays, ids and project folders are unique, every card has its project and account, the status is what
/// a simple model of the agent says, alerts go out exactly when a shown card starts to need you or stops
/// working, times only move when the status does, the menu bar number is what is shown waiting, and neither
/// a restart nor reading everything a second time changes anything.
/// When a rule breaks, the failure gives the seed and the story so far, nearly as lines of a test.
@MainActor
final class RandomReplayTests: ReplayTestCase {
    private var rng = SplitMix64(state: 0)
    private var agents: [Agent] = []
    private var clouds: [Cloud] = []
    private var removedAtTurn: [String: Int] = [:]
    private var want: [String: Card] = [:]
    private var removed: Set<String> = []
    private var midTurn: Set<String> = []        // Antigravity want put away in the middle of a turn
    private var projects: [Proj] = []
    private var alerts: Set<String> = []         // want that should get an alert in this step
    private var story: [String] = []
    private var broke: String?
    private var realProcesses = false            // false: no processes, and time passes between steps
    private var running: Set<Int32> = []
    private var since: [String: Date] = [:]      // each card's statusSince after the last step
    private var counter = 0
    private var lookedIn: Store?                 // the running app that last read the cloud lists

    /// Differences between the rules and the app that are already reported as their own failing tests below.
    /// With one of these on, the model expects what the app does today, so the random run finds the next thing.
    private var known: Set<String> = []

    // MARK: The committed run

    // 200 random stories of 25 steps each; every rule holds after every step.
    func test_twoHundredRandomStoriesKeepEveryRule() {
        known = Self.allKnown
        for seed in 1...200 {
            if let failed = runStory(seed: UInt64(seed), steps: 25) { XCTFail(failed); return }
        }
    }

    /// Known issues the random stories leave out (numbers as in TESTS.md). Take one out when it is fixed, and they check it too.
    private static let allKnown: Set<String> = []

    // MARK: What the random stories found, each reduced to its shortest story

    private func agy(_ name: String, ask: String? = nil, tool: String? = nil) {
        hook(.agy, name, "g1", folder: "/work/app", ask: ask, tool: tool, terminal: "Apple_Terminal", configDir: Paths.home + "/.gemini")
    }
    private var codexHome: String { Paths.home + "/.codex" }

    // You remove a Starting Antigravity card and then use that session after all: the card returns with your request.
    func test_removedStartingAntigravityCardComesBackWithYourRequest() {
        agy("SessionStart"); tick()
        store.remove(card("g1")!)
        agy("PreInvocation", ask: "Fix the login bug"); tick()
        expect("app: working")
    }

    // You hide a project whose only card is a Starting Antigravity session, then ask that session something: the project is back.
    func test_hiddenProjectComesBackWithYourFirstAntigravityRequest() {
        agy("SessionStart"); tick()
        store.setHidden(store.data.projects[0], true)
        expect()
        agy("PreInvocation", ask: "Fix the login bug"); tick()
        expect("app: working")
    }

    // The same story with Claude Code, for comparison: a new request shows the hidden project, and you hear when it is done.
    func test_hiddenProjectComesBackWithANewClaudeRequest() {
        claude("UserPromptSubmit", ask: "Fix the login bug"); claude("Stop"); tick()
        store.setHidden(store.data.projects[0], true)
        store.unread = []
        claude("Notification", more: ["notification_type": "idle_prompt"]); restart(); tick()
        expect(because: "an idle reminder and a restart are nothing new")
        claude("UserPromptSubmit", ask: "Now the tests"); tick()
        expect("app: working")
        claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
    }

    // You remove a finished Codex cloud task's card. Later you send the task a follow-up: its card comes back, as a removed terminal session's does.
    func test_removedCloudTaskComesBackWithANewTurn() {
        store.syncCloud([cloud("t1", .finished, minutesAgo: 30)], agent: .codex, home: codexHome)
        expect("t1: finished")
        store.remove(card("t1")!)
        store.syncCloud([cloud("t1", .finished, minutesAgo: 30)], agent: .codex, home: codexHome)
        expect(because: "nothing new there: it stays removed")
        store.syncCloud([cloud("t1", .working)], agent: .codex, home: codexHome)
        expect("t1: working", because: "a new turn there is your new request")
    }

    // MARK: One story

    private func runStory(seed: UInt64, steps: Int = 40) -> String? {
        newWorld()
        rng = SplitMix64(state: seed)
        realProcesses = rng.chance(40)
        story.append(realProcesses ? "// agents have real processes" : "// no processes; 2 seconds to 15 minutes pass between steps")
        for step in 0..<steps {
            store.unread = []
            alerts = []
            for id in want.keys { want[id]!.changedNow = false }
            let started = Date()
            var appWasClosed = false
            switch rng.roll([("agent", 55), ("you", 25), ("restart", 7), ("nothing", 4), ("time", realProcesses ? 0 : 9), ("cloud", 14)]) {
            case "agent":
                appWasClosed = rng.chance(8)
                for _ in 0..<(rng.chance(25) ? 2 + rng.below(4) : 1) { advance(pickAgent()) }
            case "you": click()
            case "cloud": cloudDoes()
            case "restart": checkedRestart()
            case "time": passTime(hours: rng.pick([1, 3, 30, 50, 100]))
            default: break
            }
            if appWasClosed { say("restart()   // those happened while the app was closed"); restart() }
            say("tick()")
            tick()
            syncClouds(model: true)
            afterTick()
            check(alertsToo: !appWasClosed, stepStarted: started)
            if broke == nil, (step + Int(seed)) % 4 == 0 { checkReadingAgainChangesNothing() }
            if broke != nil { break }
            if !realProcesses { passTime(hours: Double(2 + rng.below(900)) / 3600, quietly: true) }
        }
        for pid in running { stopProcess(pid) }
        return broke.map { "seed \(seed): \($0)\n" + story.joined(separator: "\n") }
    }

    private func newWorld() {
        TestEnv.reset()
        ["hiddenAttention", "limitAlertsSent", "snoozed", "stoppedReminder", "hidEmptyClaudeSessions", "limitAlerts",
         "removedSessions", "knownClaudeProjectSessions"].forEach(UserDefaults.standard.removeObject)
        store = Store(live: false)
        store.notificationsEnabled = true
        agents = []; clouds = []; removedAtTurn = [:]; want = [:]; removed = []; midTurn = []; projects = []; alerts = []; story = []; broke = nil
        running = []; since = [:]; counter = 0
    }

    private func say(_ line: String) { story.append(line) }
    private func fail(_ what: String) { if broke == nil { broke = what } }
    private func next() -> Int { counter += 1; return counter }

    // MARK: What agents do

    private func pickAgent() -> Int {
        if !agents.isEmpty, agents.count >= 5 || !rng.chance(18) { return rng.below(agents.count) }
        let kind = AgentKind(rawValue: rng.roll([("claude", 45), ("codex", 30), ("agy", 25)]))!
        let folder = rng.pick(["/work/app", "/work/app", "/work/app/api", "/work/site", "/work/App", "/work/tools", Paths.home])
        var agent = Agent(id: "\(kind == .claude ? "c" : kind == .codex ? "x" : "g")\(next())", kind: kind, folder: folder)
        if realProcesses { agent.pid = startProcess() }
        agent.filePid = agent.pid ?? Int32(4_000_000 + counter)
        agents.append(agent)
        return agents.count - 1
    }

    /// A program that stands for an agent's process (`process()` in the kit, but quicker to start and stop).
    private func startProcess() -> Int32 {
        var pid: Int32 = 0
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("600"), nil]
        posix_spawn(&pid, "/bin/sleep", nil, nil, arguments, nil)
        arguments.forEach { free($0) }
        running.insert(pid)
        return pid
    }

    private func stopProcess(_ pid: Int32) {
        var status: Int32 = 0
        kill(pid, SIGKILL)
        waitpid(pid, &status, 0)
        running.remove(pid)
    }

    /// Sends one hook event and tells the model what it means.
    private func send(_ a: Agent, _ name: String, _ did: Did, ask: String? = nil, tool: String? = nil, input: String? = nil,
                      decision: String? = nil, resolved: String? = nil, more: [String: String] = [:]) {
        let pid = a.pid
        var line = "\(a.kind.rawValue)(\"\(name)\", \"\(a.id)\", folder: \"\(a.folder)\""
        if let ask { line += ", ask: \"\(ask)\"" }
        if let tool { line += ", tool: \"\(tool)\"" }
        if let input { line += ", input: \"\(input)\"" }
        if pid != nil { line += ", pid: its" }
        if let id = decision ?? resolved { line += ", decision: \"\(id.prefix(8))\"" }
        if !more.isEmpty { line += ", more: \(more)" }
        say(line + ")")
        switch a.kind {
        case .claude: claude(name, a.id, folder: a.folder, ask: ask, tool: tool, input: input, pid: pid, decision: decision ?? resolved, more: more)
        case .codex: codex(name, a.id, folder: a.folder, ask: ask, tool: tool, input: input, pid: pid, decision: decision ?? resolved, more: more)
        default: hook(.agy, name, a.id, folder: a.folder, ask: ask, tool: tool, input: input, pid: pid, terminal: "Apple_Terminal",
                      configDir: Paths.home + "/.gemini", more: more)
        }
        model(a, did, asksPermission: name == "PermissionRequest", endsTurn: name == "Stop" || name == "SessionEnd", decision: decision, resolved: resolved)
    }

    /// Claude Code's own file about the session: busy or idle.
    private func file(_ a: inout Agent, _ status: String?) {
        let path = Paths.home + "/.claude/sessions/\(a.filePid).json"
        if let status {
            say("claudeSays(\"\(status)\", \"\(a.id)\", pid: \(a.pid == nil ? String(a.filePid) : "its"))")
            claudeSays(status, a.id, pid: a.filePid)
        } else if FileManager.default.fileExists(atPath: path) {
            say("// Claude Code deletes its file about \(a.id)")
            try? FileManager.default.removeItem(atPath: path)
        }
        a.fileSaysIdle = status == "idle"
    }

    private func ends(_ a: inout Agent, killed: Bool) {
        if a.kind == .claude, !a.replaced { file(&a, nil) }
        a.fileSaysIdle = false
        if let pid = a.pid, !a.replaced || killed {
            say("// \(a.id)'s process ends" + (killed ? " (the terminal was closed: no SessionEnd)" : ""))
            stopProcess(pid)
        }
        if killed { midTurn.remove(a.id) }
        a.phase = .ended
        a.decision = nil; a.answered = nil; a.toolOpen = false
    }

    private func question(_ a: inout Agent, hookWaits: Bool) {
        let tool = rng.pick(["Bash", "Bash", "Edit", "Write"])
        let input = tool == "Bash" ? rng.pick(["npm test", "rm -rf build", "git push"]) : rng.pick(["src/main.swift", "README.md"])
        a.decision = hookWaits && rng.chance(40) ? UUID().uuidString : nil
        a.answered = nil
        send(a, "PermissionRequest", .question("Allow \(tool): \(input)?"), tool: tool, input: input, decision: a.decision)
        a.phase = .asking
    }

    private func advance(_ i: Int) {
        var a = agents[i]
        switch a.kind {
        case .claude: claudeDoes(&a)
        case .codex: codexDoes(&a)
        default: agyDoes(&a)
        }
        agents[i] = a
    }

    private func claudeDoes(_ a: inout Agent) {
        switch a.phase {
        case .notStarted:
            if rng.chance(85) { send(a, "SessionStart", .opened, more: ["source": "startup"]); file(&a, "idle") }
            a.phase = .idle
        case .idle:
            switch rng.roll([("ask", 62), ("quit", 8), ("kill", realProcesses ? 5 : 0), ("idle note", a.turns > 0 ? 6 : 0), ("compact", 5), ("clear", 6), ("signed in", 3)]) {
            case "quit": send(a, "SessionEnd", .closed); ends(&a, killed: false)
            case "kill": ends(&a, killed: true)
            case "idle note": send(a, "Notification", .nothing, more: ["notification_type": "idle_prompt", "message": "Claude is waiting for your input"])
            case "signed in": send(a, "Notification", .nothing, more: ["notification_type": "auth_success"])
            case "compact": send(a, "SessionStart", .nothing, more: ["source": "compact"])
            case "clear":
                // /clear: the same process carries on as a new session.
                send(a, "SessionEnd", .closed, more: ["reason": "clear"])
                var new = Agent(id: "c\(next())", kind: .claude, folder: a.folder)
                new.pid = a.pid; new.filePid = a.filePid
                send(new, "SessionStart", .opened, more: ["source": "clear"])
                file(&new, "idle")
                new.phase = .idle
                agents.append(new)
                a.replaced = true
                ends(&a, killed: false)
            default:
                send(a, "UserPromptSubmit", .asked, ask: "Request \(next())")
                file(&a, "busy")
                a.phase = .working; a.toolOpen = false
            }
        case .working:
            let choices = a.toolOpen
                ? [("tool done", 55), ("permission", 30), ("esc", 5), ("kill", realProcesses ? 4 : 0), ("question", 6)]
                : [("tool", 45), ("stop", 30), ("error", 6), ("esc", 6), ("compact", 4), ("quit", 4), ("kill", realProcesses ? 3 : 0)]
            switch rng.roll(choices) {
            case "tool": send(a, "PreToolUse", .step, tool: "Bash"); a.toolOpen = true
            case "tool done": send(a, "PostToolUse", .step, tool: "Bash"); a.toolOpen = false
            case "permission":
                question(&a, hookWaits: true)
                if rng.chance(50) { send(a, "Notification", .nothing, more: ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"]) }
            case "question":
                send(a, "Notification", .question("Pick a database"), more: ["notification_type": "elicitation_dialog", "message": "Pick a database"])
                a.phase = .asking; a.decision = nil; a.answered = nil
            case "stop": send(a, "Stop", .done); file(&a, "idle"); a.phase = .idle; a.turns += 1
            case "error":
                let message = rng.chance(50) ? "API Error: 529 Overloaded" : nil
                send(a, "StopFailure", .failed(message ?? "Stopped on an error"), more: message.map { ["last_assistant_message": $0] } ?? [:])
                file(&a, "idle"); a.phase = .idle; a.turns += 1
            case "esc": file(&a, "idle"); a.phase = .idle; a.turns += 1; a.toolOpen = false
            case "compact": send(a, "SessionStart", .nothing, more: ["source": "compact"])
            case "quit": send(a, "SessionEnd", .closed); ends(&a, killed: false)
            default: ends(&a, killed: true)
            }
        case .asking:
            if let allowed = a.answered {
                // You answered in AgentSignal: the hook returns that to Claude Code and says it is done waiting.
                send(a, "PermissionResolved", .nothing, resolved: a.decision)
                a.decision = nil; a.answered = nil; a.phase = .working
                if allowed { send(a, "PostToolUse", .step, tool: "Bash"); a.toolOpen = false }
                else if rng.chance(50) { send(a, "Stop", .done); file(&a, "idle"); a.phase = .idle; a.turns += 1 }
                else { send(a, "PreToolUse", .step, tool: "Read"); a.toolOpen = true }
                return
            }
            switch rng.roll([("allow", 45), ("deny", 25), ("esc", 10), ("hook gives up", a.decision == nil ? 0 : 10), ("kill", realProcesses ? 5 : 0), ("quit", 5)]) {
            case "allow":   // in the terminal
                send(a, "PostToolUse", .step, tool: "Bash"); a.toolOpen = false; a.phase = .working
                if let waiting = a.decision, rng.chance(50) { send(a, "PermissionResolved", .nothing, resolved: waiting) }
                a.decision = nil
            case "deny":    // in the terminal: Claude carries on with something else, or ends the turn
                a.decision = nil; a.phase = .working
                if rng.chance(50) { send(a, "Stop", .done); file(&a, "idle"); a.phase = .idle; a.turns += 1 }
                else { send(a, "PreToolUse", .step, tool: "Read"); a.toolOpen = true }
            case "esc": file(&a, "idle"); a.phase = .idle; a.turns += 1; a.toolOpen = false; a.decision = nil
            case "hook gives up": send(a, "PermissionResolved", .nothing, resolved: a.decision); a.decision = nil
            case "quit": send(a, "SessionEnd", .closed); ends(&a, killed: false)
            default: ends(&a, killed: true)
            }
        case .ended:
            // claude --resume: the same session in a new process.
            if realProcesses { a.pid = startProcess() }
            a.filePid = a.pid ?? Int32(4_000_000 + next())
            a.replaced = false
            send(a, "SessionStart", .opened, more: ["source": "resume"])
            file(&a, "idle")
            a.phase = .idle
        }
    }

    private func codexDoes(_ a: inout Agent) {
        switch a.phase {
        case .notStarted:
            if rng.chance(85) { send(a, "SessionStart", .opened) }
            a.phase = .idle
        case .idle:
            switch rng.roll([("ask", 75), ("quit", 15), ("kill", realProcesses ? 10 : 0)]) {
            case "quit": send(a, "SessionEnd", .closed); ends(&a, killed: false)
            case "kill": ends(&a, killed: true)
            default: send(a, "UserPromptSubmit", .asked, ask: "Request \(next())"); a.phase = .working; a.toolOpen = false
            }
        case .working:
            let choices = a.toolOpen
                ? [("tool done", 60), ("permission", 25), ("interrupt", 5), ("reviewed", 6), ("kill", realProcesses ? 4 : 0)]
                : [("tool", 45), ("stop", 32), ("interrupt", 8), ("permission", 6), ("quit", 5), ("kill", realProcesses ? 4 : 0)]
            switch rng.roll(choices) {
            case "tool": send(a, "PreToolUse", .step, tool: "shell"); a.toolOpen = true
            case "tool done": send(a, "PostToolUse", .step, tool: "shell"); a.toolOpen = false
            case "permission": question(&a, hookWaits: true)
            case "reviewed":   // Codex's own reviewer answers: nobody is asked
                send(a, "PermissionRequest", .nothing, tool: "shell", input: "ls", more: ["approvals_reviewer": "auto_review"])
            case "stop": send(a, "Stop", .done); a.phase = .idle; a.turns += 1
            case "interrupt": send(a, "Interrupt", .interrupted); a.phase = .idle; a.turns += 1; a.toolOpen = false
            case "quit": send(a, "SessionEnd", .closed); ends(&a, killed: false)
            default: ends(&a, killed: true)
            }
        case .asking:
            if let allowed = a.answered {
                send(a, "PermissionResolved", .nothing, resolved: a.decision)
                a.decision = nil; a.answered = nil; a.phase = .working
                if allowed { send(a, "PostToolUse", .step, tool: "shell"); a.toolOpen = false }
                else { send(a, "Stop", .done); a.phase = .idle; a.turns += 1 }
                return
            }
            switch rng.roll([("allow", 50), ("deny", 25), ("interrupt", 10), ("hook gives up", a.decision == nil ? 0 : 8), ("kill", realProcesses ? 5 : 0)]) {
            case "allow":
                send(a, "PostToolUse", .step, tool: "shell"); a.toolOpen = false; a.phase = .working
                if let waiting = a.decision, rng.chance(50) { send(a, "PermissionResolved", .nothing, resolved: waiting) }
                a.decision = nil
            case "deny": a.decision = nil; send(a, "Stop", .done); a.phase = .idle; a.turns += 1
            case "interrupt": a.decision = nil; send(a, "Interrupt", .interrupted); a.phase = .idle; a.turns += 1; a.toolOpen = false
            case "hook gives up": send(a, "PermissionResolved", .nothing, resolved: a.decision); a.decision = nil
            default: ends(&a, killed: true)
            }
        case .ended:
            if realProcesses { a.pid = startProcess() }
            send(a, "SessionStart", .opened, more: ["source": "resume"])
            a.phase = .idle
        }
    }

    /// Antigravity: a turn is one or more model calls (PreInvocation … PostInvocation) and then Stop.
    private func agyDoes(_ a: inout Agent) {
        switch a.phase {
        case .notStarted:
            if rng.chance(70) { send(a, "SessionStart", .opened) }
            a.phase = .idle
        case .idle:
            if realProcesses, rng.chance(10) { ends(&a, killed: true); return }
            send(a, "PreInvocation", .asked, ask: "Request \(next())"); a.phase = .working; a.toolOpen = false
        case .working:
            switch rng.roll(a.toolOpen ? [("tool done", 100)] : [("tool", 40), ("next call", 25), ("stop", 30), ("kill", realProcesses ? 5 : 0)]) {
            case "tool": send(a, "PreToolUse", .step, tool: "run_command"); a.toolOpen = true
            case "tool done": send(a, "PostToolUse", .step, tool: "run_command"); a.toolOpen = false
            case "next call":
                send(a, "PostInvocation", .nothing)
                send(a, "PreInvocation", .asked)
            case "stop": send(a, "PostInvocation", .nothing); send(a, "Stop", .done); a.phase = .idle; a.turns += 1
            default: ends(&a, killed: true)
            }
        default:
            if realProcesses { a.pid = startProcess() }
            send(a, "PreInvocation", .asked, ask: "Request \(next())"); a.phase = .working; a.toolOpen = false
        }
    }

    // MARK: What you do

    private func click() {
        let shown = store.sessions.sorted { $0.id < $1.id }
        let hidden = store.hiddenSessions.sorted { $0.id < $1.id }
        guard !shown.isEmpty || !hidden.isEmpty else { return }
        let waiting = shown.filter { $0.status == .needsYou }
        let answerable = waiting.filter { $0.pendingDecisionID != nil }
        let what = rng.roll([("hide", shown.isEmpty ? 0 : 16), ("remove", shown.isEmpty ? 0 : 12), ("finished", shown.isEmpty ? 0 : 12),
                             ("stopped", shown.isEmpty ? 0 : 5), ("rename", shown.isEmpty ? 0 : 10),
                             ("snooze", waiting.isEmpty || realProcesses ? 0 : 14), ("answer", answerable.isEmpty ? 0 : 25),
                             ("hide project", shown.isEmpty ? 0 : 6), ("remove project", shown.isEmpty ? 0 : 4),
                             ("rename project", shown.isEmpty ? 0 : 5), ("show", hidden.isEmpty ? 0 : 8), ("show project", hidden.isEmpty ? 0 : 5),
                             ("clear stopped", shown.contains { $0.status == .stopped } ? 4 : 0)])
        switch what {
        case "hide":
            let s = rng.pick(shown)
            say("store.setHidden(card(\"\(s.id)\")!, true)")
            store.setHidden(s, true)
            putAway(s.id); dismiss(s.id); want[s.id]?.hidden = true
        case "remove":
            let s = rng.pick(shown)
            say("store.remove(card(\"\(s.id)\")!)")
            store.remove(s)
            putAway(s.id); want[s.id] = nil; removed.insert(s.id)
            removedAtTurn[s.id] = clouds.first { $0.id == s.id }?.turns
        case "finished", "stopped":
            let s = rng.pick(shown), status = what == "finished" ? SessionStatus.finished : .stopped
            guard status == .finished ? [.working, .starting, .needsYou].contains(s.status) : s.status != .stopped else { return }
            say("store.setStatus(card(\"\(s.id)\")!, .\(status.rawValue))")
            store.setStatus(s, status)
            dismiss(s.id)
            guard var c = want[s.id] else { return }
            c.waiting = nil; c.decision = nil   // and its Allow and Deny buttons go
            set(&c, s.id, status, alert: false)
            want[s.id] = c
        case "rename":
            var s = rng.pick(shown)
            s.title = "My name \(next())"
            say("var s = card(\"\(s.id)\")!; s.title = \"\(s.title)\"; store.update(s)")
            store.update(s)
            want[s.id]?.title = s.title
            want[s.id]?.renamed = true
        case "snooze":
            let s = rng.pick(waiting), hours = rng.pick([1.0, 4, 24])
            say("store.snooze(Store.snoozeKey(card(\"\(s.id)\")!), until: Date() + \(Int(hours)) * 3600)")
            store.snooze(Store.snoozeKey(s), until: Date() + hours * 3600)
            if let c = want[s.id] { want[s.id]!.snoozed = (c.changes, hours * 3600) }
        case "answer":
            let s = rng.pick(answerable), allow = rng.chance(60)
            say("store.answer(card(\"\(s.id)\")!, allow: \(allow))")
            store.answer(s, allow: allow)
            guard var c = want[s.id] else { return }
            c.waiting = nil; c.decision = nil
            set(&c, s.id, .working, alert: false)
            want[s.id] = c
            if let i = agents.firstIndex(where: { $0.id == s.id && $0.phase == .asking }) { agents[i].answered = allow }
        case "hide project", "remove project", "rename project":
            let s = rng.pick(shown)
            guard let project = store.project(s.projectID), let i = projects.firstIndex(where: { $0.uuid == project.id && !$0.removed }) else { return }
            if what == "rename project" {
                var p = project
                p.name = "My project \(next())"
                say("var p = store.project(card(\"\(s.id)\")!.projectID)!; p.name = \"\(p.name)\"; store.update(p)")
                store.update(p)
                projects[i].name = p.name
            } else if what == "hide project" {
                say("store.setHidden(store.project(card(\"\(s.id)\")!.projectID)!, true)")
                store.setHidden(project, true)
                for (id, c) in want where c.project == i { putAway(id) }
                projects[i].hidden = true
            } else {
                say("store.remove(store.project(card(\"\(s.id)\")!.projectID)!)")
                store.remove(project)
                for (id, c) in want where c.project == i {
                    putAway(id); want[id] = nil; removed.insert(id)
                    removedAtTurn[id] = clouds.first { $0.id == id }?.turns
                }
                projects[i].removed = true
            }
        case "clear stopped":   // the popover's Clear
            say("store.hideStopped()")
            store.hideStopped()
            for (id, c) in want where c.status == .stopped { dismiss(id); want[id]!.hidden = true }
        case "show":
            let s = rng.pick(hidden)
            say("store.setHidden(card(\"\(s.id)\")!, false)")
            store.setHidden(s, false)
            want[s.id]?.hidden = false
            if let c = want[s.id] { projects[c.project].hidden = false }
        case "show project":
            let s = rng.pick(hidden)
            guard let project = store.project(s.projectID), project.hidden == true,
                  let i = projects.firstIndex(where: { $0.uuid == project.id && !$0.removed }) else { return }
            say("store.setHidden(store.project(card(\"\(s.id)\")!.projectID)!, false)")
            store.setHidden(project, false)
            projects[i].hidden = false
        default: break
        }
    }

    /// A cloud card you mark or hide remembers what its list said then.
    private func dismiss(_ id: String) {
        guard let c = want[id], c.cloud, c.dismissed == nil else { return }
        want[id]!.dismissed = (c.status, c.report)
    }

    // MARK: What cloud sessions do

    private func cloudDoes() {
        let live = clouds.indices.filter { clouds[$0].listed }
        if live.isEmpty || (live.count < 3 && rng.chance(25)) {
            let thread = rng.chance(50), n = next()
            clouds.append(Cloud(id: thread ? "p\(n)" : "t\(n)", thread: thread, home: thread ? rng.pick(["Research", "Planning"]) : rng.pick(["acme/web", "acme/docs"]),
                                title: "Task \(n)"))
            say("// cloud: \(clouds.last!.id) appears in \(clouds.last!.home), working")
            return
        }
        let i = rng.pick(live)
        var t = clouds[i]
        func note(_ text: String) { if t.thread { t.report = "\(text) \(next())" } }
        let choices: [(String, Int)]
        switch t.status {
        case .working: choices = [("finishes", 50), ("needs you", 20), ("is active", 20), ("gets a new title", 10)]
        case .needsYou: choices = [("is answered", 60), ("finishes", 40)]
        case .finished: choices = [("starts a new turn", 45), ("is active", 20), ("goes quiet", 20), ("is deleted", t.thread ? 0 : 15)]
        default: choices = [("starts a new turn", 50), ("is deleted", t.thread ? 0 : 30), ("is active", 20)]
        }
        let what = rng.roll(choices)
        switch what {
        case "finishes": t.status = .finished; note("Did")
        case "needs you": t.status = .needsYou; note("Needs")
        case "is answered": t.status = .working
        case "starts a new turn": t.status = .working; t.turns += 1
        case "goes quiet": t.status = .stopped
        case "is deleted": t.listed = false
        case "gets a new title": t.title = "Title \(next())"
        default: break
        }
        t.at = Date()
        say("// cloud: \(t.id) \(what)" + (t.report.isEmpty ? "" : " (\(t.report))"))
        clouds[i] = t
    }

    /// The app reads the cloud lists, and the model says what each card should show then.
    private func syncClouds(model: Bool) {
        func row(_ t: Cloud) -> Online.CloudSession {
            var c = cloud(t.id, t.status, title: t.title, repo: t.thread ? "" : t.home, report: t.report)
            c.created = t.at; c.lastActivity = t.at
            return c
        }
        if clouds.contains(where: { !$0.thread }) {
            store.syncCloud(clouds.filter { !$0.thread && $0.listed }.map(row), agent: .codex, home: Paths.home + "/.codex")
        }
        for t in clouds where t.thread { store.syncProjectThread(row(t), folder: t.home) }
        guard model else { return }
        let firstLook = lookedIn !== store   // since the app was opened
        lookedIn = store
        for t in clouds {
            if !t.listed {
                // Off its list: stopped, whatever you marked it.
                if var c = want[t.id], c.status != .stopped { set(&c, t.id, .stopped, alert: true); want[t.id] = c }
                continue
            }
            // A Codex task you removed comes back when it starts a new turn.
            if removed.contains(t.id) {
                guard !t.thread, t.turns > removedAtTurn[t.id] ?? 0, t.status == .working else { continue }
                removed.remove(t.id)
            }
            guard var c = want[t.id] else {
                guard t.status != .stopped else { continue }
                let name = (t.home as NSString).lastPathComponent
                let project = projects.firstIndex { !$0.removed && ($0.firstName == name || $0.name == name) } ?? {
                    projects.append(Proj(folders: [], name: name, firstName: name))
                    return projects.count - 1
                }()
                var c = Card(title: t.title, project: project)
                if !t.thread || t.status == .working { projects[project].hidden = false }   // new work in it
                c.cloud = true; c.didWork = true; c.report = t.report; c.turns = t.turns; c.at = t.at
                set(&c, t.id, t.status, alert: true)
                want[t.id] = c
                continue
            }
            if !c.renamed { c.title = t.title }
            if !t.report.isEmpty { c.report = t.report }
            // A new turn is your new request: it shows a project you hid, like a request to any other agent.
            if t.turns > c.turns { projects[c.project].hidden = false }
            c.turns = t.turns
            // Working again after hours of silence while the app was closed is a new turn too.
            let longSilence = t.at.timeIntervalSince(c.at) > 2 * 3600
            let afterSilence = firstLook && t.status == .working && longSilence
            c.at = t.at
            if let d = c.dismissed {
                // It stays as you left it until it does something new: another status, or a new note.
                let new = t.status != d.was || (!t.report.isEmpty && t.report != d.report) || afterSilence
                if new, t.status == .stopped {
                    // Going quiet isn't new: the card says stopped and stays as it is.
                    if c.status != .stopped { set(&c, t.id, .stopped, alert: false) }
                    c.dismissed!.was = .stopped
                } else if new, t.status == .working, c.hidden, t.thread, d.was == .needsYou, !longSilence {
                    // Nor is that turn going on once you answered its question.
                    set(&c, t.id, .working, alert: false)
                    c.dismissed = (.working, t.report.isEmpty ? d.report : t.report)
                } else if new, t.status == .finished, c.hidden, d.was == .working || d.was == .starting || (t.thread && d.was == .needsYou && !longSilence) {
                    // Nor is the end of the turn you hid it in.
                    set(&c, t.id, .finished, alert: false)
                    c.dismissed = (.finished, t.report.isEmpty ? d.report : t.report)
                } else if new {
                    c.dismissed = nil; c.hidden = false
                    if c.status != t.status { set(&c, t.id, t.status, alert: true) }
                }
            } else if c.status != t.status {
                set(&c, t.id, t.status, alert: true)
            }
            want[t.id] = c
        }
    }

    /// Antigravity reports every model call like a new request, so one put away mid-turn stays away until the turn ends.
    private func putAway(_ id: String) {
        guard let a = agents.first(where: { $0.id == id && $0.kind == .agy }) else { return }
        // The rule goes by the agent: is it in the middle of a turn? The app goes by what the card says.
        if a.phase == .working { midTurn.insert(id) }
    }

    private func checkedRestart() {
        let before = whatYouSee()
        say("restart()")
        restart()
        let after = whatYouSee()
        if before != after { fail("restart() changed what you see: \(before.filter { !after.contains($0) }) became \(after.filter { !before.contains($0) })") }
    }

    private func passTime(hours: Double, quietly: Bool = false) {
        if !quietly { say("letTimePass(hours: \(hours))") }
        letTimePass(hours: hours)
        for id in since.keys { since[id]! -= hours * 3600 }
        for id in want.keys { want[id]!.snoozed?.secondsLeft -= hours * 3600 }
        for i in clouds.indices { clouds[i].at -= hours * 3600 }
        for id in want.keys { want[id]!.at -= hours * 3600 }
    }

    // MARK: The model: what each card should show

    private enum Did { case opened, asked, step, question(String), done, interrupted, failed(String), closed, nothing }

    private func model(_ a: Agent, _ did: Did, asksPermission: Bool, endsTurn: Bool, decision: String?, resolved: String?) {
        var isAsk = false
        if case .asked = did { isAsk = true }
        let newRequest = isAsk && !midTurn.contains(a.id)
        if endsTurn { midTurn.remove(a.id) }
        // One you removed stays away until you send it something new, or it asks for permission.
        if removed.contains(a.id) {
            var asks = false
            if case .question = did { asks = asksPermission }
            guard newRequest || asks else { return }
            removed.remove(a.id)
        }
        var c = want[a.id] ?? Card(title: a.folder == Paths.home ? "Home folder" : (a.folder as NSString).lastPathComponent, project: project(for: a.folder))
        // One you hid comes back with a new request.
        if newRequest { c.hidden = false; projects[c.project].hidden = false }
        var new: SessionStatus?, waiting: String?, error = false
        switch did {
        case .opened: new = .starting
        case .asked, .step: new = .working
        case .question(let text): new = .needsYou; waiting = text
        case .failed(let text): new = .needsYou; waiting = text; error = true
        case .done, .interrupted: new = .finished
        case .closed: new = .stopped
        case .nothing: break
        }
        if let new {
            c.error = error
            if new != .starting, new != .stopped { c.didWork = true }
            if new != c.status || waiting != c.waiting {
                var alert = true
                if case .interrupted = did { alert = false }   // you pressed Esc yourself
                c.waiting = waiting
                set(&c, a.id, new, alert: alert)
            }
            c.decision = nil
        }
        if case .question = did { c.decision = decision }
        if let resolved, c.decision == resolved { c.decision = nil }
        want[a.id] = c
    }

    /// Every status change: a question brings a hidden card back, and an alert goes out when a shown
    /// card starts to need you or stops working.
    private func set(_ c: inout Card, _ id: String, _ status: SessionStatus, alert: Bool) {
        let old = c.status
        c.status = status
        c.changes += 1
        c.changedNow = true
        if status == .needsYou { c.hidden = false; projects[c.project].hidden = false }
        // Opened and closed without asking anything: hidden.
        if status == .stopped, !c.didWork { c.hidden = true; return }
        let stoppedWorking = (old == .working || old == .starting) && (status == .finished || status == .stopped) || old == .needsYou && status == .finished
        if alert, !c.hidden, !projects[c.project].hidden, status == .needsYou || stoppedWorking { alerts.insert(id) }
    }

    /// A folder joins the project of the folder it is in (not your home folder's); otherwise it gets its own.
    private func project(for folder: String) -> Int {
        let path = folder.lowercased(), home = Paths.home.lowercased()
        var best: (index: Int, length: Int)?
        for (i, p) in projects.enumerated() where !p.removed {
            for f in p.folders.map({ $0.lowercased() }) where path == f || (f != home && path.hasPrefix(f + "/")) {
                if f.count > (best?.length ?? -1) { best = (i, f.count) }
            }
        }
        if let best { return best.index }
        projects.append(Proj(folders: [folder], name: folder == Paths.home ? "Home folder" : (folder as NSString).lastPathComponent))
        return projects.count - 1
    }

    /// What the app learns without any event: a process that is gone, and Claude Code's file saying idle.
    private func afterTick() {
        for a in agents {
            guard var c = want[a.id] else { continue }
            // Its process is gone, or runs another session now (/clear): stopped.
            if let pid = a.pid, !running.contains(pid) || a.replaced, c.status != .stopped {
                c.decision = nil
                set(&c, a.id, .stopped, alert: !running.contains(pid))
            }
            // Esc sends no event; Claude Code's file says it is idle again. An error still needs you.
            if a.kind == .claude, a.fileSaysIdle,
               c.status == .working || (c.status == .needsYou && !c.error) || (c.status == .starting && c.didWork) {
                let wasWorking = c.status == .working
                c.waiting = nil; c.decision = nil
                set(&c, a.id, .finished, alert: wasWorking)
            }
            want[a.id] = c
        }
    }

    // MARK: The rules

    private func check(alertsToo: Bool, stepStarted: Date) {
        let all = store.data.sessions, now = Date()
        if Set(all.map(\.id)).count != all.count { fail("two want have the same id: \(all.map(\.id).sorted())") }
        if Set(store.data.projects.map(\.id)).count != store.data.projects.count { fail("two projects have the same id") }
        let folders = store.data.projects.flatMap { $0.folders.map { $0.lowercased() } }
        if Set(folders).count != folders.count { fail("two projects have the same folder: \(folders.sorted())") }
        for id in removed where card(id) != nil { fail("\(id) was removed and is back without a new request") }
        for s in all where want[s.id] == nil && !removed.contains(s.id) { fail("\(s.id) has a card nobody expects") }

        for (id, c) in want.sorted(by: { $0.key < $1.key }) {
            guard let s = card(id) else { fail("\(id)'s card is lost (should be \(c.status.rawValue))"); continue }
            let shown = store.sessions.contains { $0.id == id }
            if s.status != c.status { fail("\(id) says \(s.status.rawValue), should be \(c.status.rawValue)") }
            if s.status == .needsYou, s.waitingFor != c.waiting { fail("\(id) (\(s.status.rawValue)) waits for \(s.waitingFor ?? "nothing"), should be \(c.waiting ?? "nothing")") }
            if s.status == .needsYou, !c.cloud, (s.waitingFor ?? "").isEmpty { fail("\(id) needs you but doesn't say what for") }
            if s.title != c.title { fail("\(id) is called \(s.title), should be \(c.title)") }
            if s.title.isEmpty { fail("\(id) has no title") }
            if (s.hidden == true) != c.hidden { fail("\(id) is \(s.hidden == true ? "hidden" : "not hidden"), should be \(c.hidden ? "hidden" : "not hidden") (\(c.status.rawValue))") }
            if shown != (!c.hidden && !projects[c.project].hidden) { fail("\(id) is \(shown ? "shown" : "not shown"), and its project should be \(projects[c.project].hidden ? "hidden" : "shown")") }
            if s.pendingDecisionID != c.decision { fail("\(id) has \(s.pendingDecisionID == nil ? "no" : "an") Allow button, should have \(c.decision == nil ? "none" : "one")") }
            if store.account(s.accountID) == nil, !c.cloud, !(known.contains("codexAccountGoneAfterRestart") && s.agent == .codex) { fail("\(id) has no account") }

            // Its project exists, is the one its folder says, and stays the same one.
            if let project = store.project(s.projectID) {
                if projects[c.project].uuid == nil {
                    if projects.contains(where: { $0.uuid == project.id && !$0.removed }) { fail("\(id) joined project \(project.name), should have its own") }
                    projects[c.project].uuid = project.id
                }
                if projects[c.project].uuid != project.id { fail("\(id) is in project \(project.name), should be in \(projects[c.project].name)") }
                if project.name != projects[c.project].name { fail("\(id)'s project is called \(project.name), should be \(projects[c.project].name)") }
                if (project.hidden == true) != projects[c.project].hidden { fail("project \(project.name) is \(project.hidden == true ? "hidden" : "shown"), should be \(projects[c.project].hidden ? "hidden" : "shown")") }
            } else { fail("\(id) has no project") }

            // Times are when it happened: never in the future, and unchanged while the status is.
            if s.statusSince > now + 0.5 || s.lastActivity > now + 0.5 { fail("\(id)'s time is in the future") }
            if c.changedNow {
                if s.statusSince < stepStarted - 1.5 { fail("\(id) changed status now, but says since \(Int(now.timeIntervalSince(s.statusSince))) s ago") }
            } else if let was = since[id], abs(s.statusSince.timeIntervalSince(was)) > 1.1 {
                fail("\(id)'s status didn't change, but its time moved by \(Int(s.statusSince.timeIntervalSince(was))) s")
            }
            since[id] = s.statusSince
        }

        // The menu bar number is what is shown waiting, minus what you snoozed, plus alerts.
        let waiting = want.filter { $0.value.status == .needsYou && !$0.value.hidden && !projects[$0.value.project].hidden }
        let awake = waiting.filter { entry in
            guard let snoozed = entry.value.snoozed else { return true }
            return snoozed.change != entry.value.changes || snoozed.secondsLeft <= 0
        }
        if store.menuBarCount() != awake.count + store.attention.count {
            fail("the menu bar says \(store.menuBarCount()), should be \(awake.count) waiting (\(awake.keys.sorted())) + \(store.attention.count) alerts")
        }
        if alertsToo, store.unread != alerts {
            let extra = store.unread.subtracting(alerts).sorted(), missing = alerts.subtracting(store.unread).sorted()
            fail(extra.isEmpty ? "no alert for \(missing)" : "an alert for \(extra) that nothing called for")
        }
    }

    /// The want, hidden ones and projects, as lines that must be the same after a restart.
    private func whatYouSee() -> [String] {
        store.sessions.map { "\($0.id) \($0.title): \($0.status.rawValue) \($0.status == .needsYou ? $0.waitingFor ?? "" : "") in \(store.project($0.projectID)?.name ?? "?") button=\($0.pendingDecisionID != nil)" }.sorted()
            + store.hiddenSessions.map { "hidden \($0.id) \($0.status.rawValue)" }.sorted()
            + store.orderedProjects.map { "project \($0.name) hidden=\($0.hidden == true)" }
            + ["menu bar \(store.menuBarCount())", "alerts \(store.attention.map(\.id).sorted())"]
    }

    private func checkReadingAgainChangesNothing() {
        let before = store.data, unread = store.unread
        tick()
        syncClouds(model: false)
        guard store.data != before || store.unread != unread else { return }
        let changed = store.data.sessions.filter { s in before.sessions.first { $0.id == s.id } != s }.map(\.id)
        fail("a second tick() with nothing new changed \(changed.isEmpty ? "something" : changed.joined(separator: ", "))")
    }
}
