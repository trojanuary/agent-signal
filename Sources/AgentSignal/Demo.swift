import Foundation

/// Made-up projects, sessions and accounts for screenshots, so no real names, emails or paths
/// show. `AgentSignal demo` writes them into the data folder; then start the app with the same
/// folders and online checks off:
///
///     export AGENTSIGNAL_SUPPORT=/tmp/agentsignal-demo AGENTSIGNAL_HOME=/Users/you AGENTSIGNAL_OFFLINE=1
///     AgentSignal demo && AgentSignal
enum Demo {
    /// Extra demo state for screenshots, set by environment variables:
    /// AGENTSIGNAL_DEMO_UNREAD=1 gives the two finished sessions a blue unread dot;
    /// AGENTSIGNAL_DEMO_BLOCKED=1 shows the "macOS blocks AgentSignal's pop-ups" Attention item;
    /// AGENTSIGNAL_DEMO_DETAIL=demo-6 opens that session's details beside the popover;
    /// AGENTSIGNAL_DEMO_DROP=docs-site draws the line a dragged project shows above that project;
    /// AGENTSIGNAL_DEMO_OLD=1 makes two sessions long-stopped, for the reminder with Show and Hide;
    /// AGENTSIGNAL_DEMO_SNOOZE=1 snoozes the waiting session for an hour;
    /// AGENTSIGNAL_DEMO_UPDATE=1 shows the "Update available" badge;
    /// AGENTSIGNAL_DEMO_TTY=/dev/ttys001 makes a second session wait in that Terminal tab, so Open has a real tab to jump to;
    /// AGENTSIGNAL_DEMO_PAUSED=1 makes Claude's usage and cloud sessions wait for Claude Code to renew its login.
    @MainActor static func decorate(_ store: Store) {
        let env = ProcessInfo.processInfo.environment
        if env["AGENTSIGNAL_DEMO_UNREAD"] != nil { store.unread = ["demo-5", "demo-6"] }
        if env["AGENTSIGNAL_DEMO_BLOCKED"] != nil { store.notificationsBlocked = true }
        if env["AGENTSIGNAL_DEMO_SNOOZE"] != nil {
            for s in store.data.sessions where s.status == .needsYou { store.snooze(Store.snoozeKey(s), until: Date().addingTimeInterval(3600)) }
        }
        if env["AGENTSIGNAL_DEMO_UPDATE"] != nil {
            Updater.shared.release = Online.Release(version: "1.0.0", dmg: Online.latestReleaseURL, page: Online.latestReleaseURL)
        }
        if env["AGENTSIGNAL_DEMO_PAUSED"] != nil { store.claudeUsagePaused = [Paths.claude]; store.claudeCloudPaused = [Paths.claude] }
        if let tty = env["AGENTSIGNAL_DEMO_TTY"], let i = store.data.sessions.firstIndex(where: { $0.id == "demo-3" }) {
            store.data.sessions[i].runsIn = .terminal
            store.data.sessions[i].tty = tty
            store.data.sessions[i].status = .needsYou
            store.data.sessions[i].statusSince = Date()   // asked last, so it is listed under the one with Allow and Deny
            store.data.sessions[i].requests = [.init(text: "Delete the 3 pages nothing links to?")]
        }
        store.demoDetail = env["AGENTSIGNAL_DEMO_DETAIL"]
        store.demoDrop = env["AGENTSIGNAL_DEMO_DROP"].flatMap { name in store.data.projects.first { $0.name == name }?.id }
        if env["AGENTSIGNAL_DEMO_OLD"] != nil {
            for i in store.data.sessions.indices where store.data.sessions[i].status == .stopped {
                store.data.sessions[i].statusSince = Date().addingTimeInterval(-3 * 24 * 3600)
                store.data.sessions[i].lastActivity = store.data.sessions[i].statusSince
            }
            store.showLongStopped()
        }
    }

    static func write() {
        let home = Paths.home
        func project(_ name: String) -> Project { Project(name: name, folders: [home + "/code/" + name]) }
        let checkout = project("checkout-api"), dashboard = project("web-dashboard"), docs = project("docs-site"),
            mobile = project("mobile-app"), research = project("tokenizer-research")

        var claude = Account(agent: .claude, configDir: home + "/.claude")
        claude.email = "you@example.com"
        claude.usage = [window("5-hour", 34, hours: 3), window("Weekly", 92, hours: 70)]
        var codexWork = Account(agent: .codex, label: "Business", configDir: home + "/.codex")
        codexWork.email = "you@company.com"; codexWork.plan = "Business"; codexWork.workspace = "plan:business"
        codexWork.usage = [window("5-hour", 18, hours: 4), window("Weekly", 40, hours: 100)]
        var codexHome = Account(agent: .codex, configDir: home + "/.codex")
        codexHome.email = "you@example.com"; codexHome.plan = "Pro"; codexHome.workspace = "plan:pro"
        codexHome.usage = [window("Weekly", 55, hours: 30)]
        var agy = Account(agent: .agy, configDir: home + "/.gemini")
        agy.email = "you@example.com"
        agy.usage = [window("5-hour", 12, hours: 2), window("Weekly", 30, hours: 100)]
        let accounts = [claude, codexWork, codexHome, agy]

        func session(_ id: String, _ agent: AgentKind, _ account: Account, _ project: Project, _ title: String,
                     _ status: SessionStatus, minutesAgo: Double, runsIn: RunsIn, machine: String = "MacBook Pro") -> Session {
            var s = Session(id: id, agent: agent, accountID: account.id, machine: machine,
                            folder: project.folders[0], title: title, runsIn: runsIn)
            s.projectID = project.id
            s.status = status
            s.lastActivity = Date().addingTimeInterval(-minutesAgo * 60)
            s.statusSince = s.lastActivity
            s.started = s.lastActivity.addingTimeInterval(-40 * 60)
            return s
        }
        var waiting = session("demo-1", .claude, claude, checkout, "Add retries to the payment webhook", .needsYou, minutesAgo: 1, runsIn: .terminal)
        waiting.requests = [.init(text: "Allow Bash: npm test -- webhooks?", decisionID: UUID().uuidString)]   // with Allow and Deny
        waiting.lastAsk = "retry failed webhooks three times, with a test for each case"
        var cloud = session("demo-4", .claude, claude, checkout, "Upgrade dependencies", .working, minutesAgo: 2, runsIn: .cloud, machine: "Cloud")
        cloud.folder = ""
        /// The card's second line: where it stands (Claude app sessions), or your latest request.
        func lines(_ s: Session, ask: String? = nil, report: String? = nil) -> Session {
            var s = s
            s.lastAsk = ask
            s.lastReport = report
            return s
        }
        let sessions = [
            waiting,
            lines(session("demo-2", .codex, codexWork, dashboard, "Refactor the auth middleware", .working, minutesAgo: 0.2, runsIn: .codexApp),
                  ask: "move the token check into one place and keep the tests green"),
            { var s = session("demo-3", .opencode, codexHome, docs, "Fix broken links", .working, minutesAgo: 3, runsIn: .ghostty)
              s.accountID = nil; return s }(),
            cloud,
            lines(session("demo-5", .agy, agy, mobile, "Write onboarding tests", .finished, minutesAgo: 6, runsIn: .antigravityApp),
                  ask: "cover the sign-up screens first"),
            lines(session("demo-6", .claude, claude, research, "Train the tokenizer", .finished, minutesAgo: 14, runsIn: .ghostty, machine: "gpu-box"),
                  ask: "train on the cleaned corpus and compare with last week's run",
                  report: "run 14 done: 2.1% fewer tokens than run 13; results in eval.md"),
            lines(session("demo-7", .codex, codexHome, checkout, "Explain the retry logic", .stopped, minutesAgo: 90, runsIn: .terminal),
                  ask: "why does it retry twice on a timeout?"),
            // Two more sessions in the same folder: each has its own name, not the folder's.
            lines(session("demo-8", .claude, claude, checkout, "Webhook signature check", .stopped, minutesAgo: 200, runsIn: .ghostty),
                  ask: "check the signature before parsing the body"),
        ]
        let data = AppData(projects: [checkout, dashboard, docs, mobile, research], sessions: sessions, accounts: accounts)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(data).write(to: Paths.data, options: .atomic)
        print("Wrote demo data to \(Paths.data.path)")
    }

    private static func window(_ name: String, _ used: Double, hours: Double) -> UsageWindow {
        UsageWindow(name: name, usedPercent: used, resetsAt: Date().addingTimeInterval(hours * 3600))
    }
}
