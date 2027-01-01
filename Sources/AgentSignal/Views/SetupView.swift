import SwiftUI
import ServiceManagement

/// The first-run window: which agents are on this Mac and connected, how to sign in to agy,
/// what goes online (with the account risks spelled out), and notifications. Shown once at the
/// first launch, and again from Settings → Data → Show setup again.
struct SetupView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("setupDone") private var setupDone = false
    @AppStorage("cloudSessions") private var cloudSessions = true
    @AppStorage("codexCloudSessions") private var codexCloudSessions = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var agyStepsOpen = false
    @State private var message = ""
    @State private var trustError = ""   // shown under Trust hooks: the window is long, and `message` is at its bottom
    /// Bumped after each button, and by a timer when an agent's state changed, so the agent rows
    /// notice hooks installed or approved meanwhile (Codex's Trust all, for example).
    /// Each bump rebuilds the whole window, which costs memory AppKit never gives back, so the
    /// timer only bumps on a real change, and only while the window is open (closed, it stays alive).
    @State private var refresh = 0
    @State private var lastSeen: [AgentState] = []
    @State private var visible = false
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        let agents = AgentKind.allCases.map { (agent: $0, state: state(of: $0)) }
        let ready = agents.filter { $0.state == .ready }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(ready: ready, found: agents.filter { $0.state != .notFound }.count)
                    .padding(.bottom, 28)
                if HookInstaller.runsFromTemporaryPlace {
                    note(HookInstaller.moveAppFirst, color: Theme.amber).padding(.bottom, 28)
                }

                section("Agents") {
                    ForEach(agents, id: \.agent) { agentRow($0.agent, state: $0.state) }
                }
                section("Accounts") { LoginsView() }
                section("Usage") { usageRows }
                section("Privacy") { privacyRows }
                section("Alerts") { alertRows }

                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.red).padding(.top, 8) }

                HStack {
                    Text("You can change all of this later in Settings.")
                        .font(.callout).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Button("Start") { finish() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 24)
            }
            .id(refresh)
            .padding(.horizontal, 56)
            .padding(.vertical, 44)
        }
        .frame(width: 820, height: 760)
        .glassWash()
        .removingWindowTitle()
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onReceive(tick) { _ in
            guard visible else { return }
            let seen = AgentKind.allCases.map(state(of:))
            if seen != lastSeen { lastSeen = seen; refresh += 1 }
        }
    }

    // MARK: Header

    private func header(ready: Int, found: Int) -> some View {
        let allSet = ready > 0 && ready == found
        return VStack(alignment: .leading, spacing: 8) {
            (Text(allSet ? "You're set. " : "Welcome to AgentSignal. ").foregroundStyle(Theme.text)
             + Text(ready == 0 ? "Connect an agent to begin." : "\(ready) agent\(ready == 1 ? "" : "s") ready.")
                .foregroundStyle(Theme.secondaryText))
                .font(.system(size: 30, weight: .bold))
            Text("AgentSignal listens to your coding agents through their own official hooks, so you can see which ones are working, waiting for you or finished.")
                .font(.callout).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A section as in the design: its name on the left, rows on the right, a line above.
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: 0) {
                Text(title).font(.title3).foregroundStyle(Theme.secondaryText)
                    .frame(width: 140, alignment: .leading)
                VStack(alignment: .leading, spacing: 16) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 20)
        }
    }

    // MARK: Agents

    enum AgentState { case notFound, notConnected, awaitingApproval, ready }

    /// Found means the agent's own folder (or CLI) is on this Mac. Ready means AgentSignal's hooks are in.
    private func state(of agent: AgentKind) -> AgentState {
        if HookInstaller.isInstalled(agent) {
            return agent == .codex && !HookInstaller.codexHomesAwaitingApproval.isEmpty ? .awaitingApproval : .ready
        }
        let fm = FileManager.default
        let found = switch agent {
        case .claude: HookInstaller.claudeHomes.contains(where: fm.fileExists)
        case .codex: !HookInstaller.codexHomes.isEmpty || Online.codexCLI != nil
        case .agy: fm.fileExists(atPath: Paths.home + "/.gemini") || fm.fileExists(atPath: "/Applications/Antigravity.app")
        case .opencode: fm.fileExists(atPath: Paths.home + "/.config/opencode")
        }
        return found ? .notConnected : .notFound
    }

    /// The plan or email AgentSignal already knows for this agent, shown after "Ready" like "Claude Max".
    private func accountText(_ agent: AgentKind) -> String? {
        let accounts = store.data.accounts.filter { $0.agent == agent }
        if agent == .agy { return "Your Google account, through agy" }
        guard let first = accounts.first else { return nil }
        let name = first.plan ?? (first.email.isEmpty ? first.label : first.email)
        return accounts.count > 1 ? "\(name) and \(accounts.count - 1) more" : name
    }

    private func agentRow(_ agent: AgentKind, state: AgentState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                AgentIcon(agent: agent, size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.displayName).font(.headline).foregroundStyle(Theme.text)
                    statusLine(agent, state: state)
                }
                Spacer()
                switch state {
                case .notConnected:
                    Button("Connect") { run { try HookInstaller.install(agent) } }
                        .disabled(HookInstaller.runsFromTemporaryPlace)
                case .ready, .awaitingApproval:
                    Button("Remove") { run { try HookInstaller.uninstall(agent) } }
                        .buttonStyle(.borderless).foregroundStyle(Theme.secondaryText)
                case .notFound:
                    EmptyView()
                }
            }
            if agent == .codex, state == .awaitingApproval {
                HStack(alignment: .center, spacing: 12) {
                    note("Codex runs hooks only after you trust them. Click Trust hooks (or in Codex: Settings → Hooks → Trust all, or /hooks in the CLI), then start a new chat.", color: Theme.amber)
                    Button("Trust hooks") {
                        HookInstaller.trustCodexHooks { error in trustError = error ?? ""; refresh += 1 }
                    }
                }
                .padding(.leading, 40)
                if !trustError.isEmpty { note(trustError, color: Theme.red).padding(.leading, 40) }
            }
            if agent == .agy, state != .notFound { agySignIn }
        }
        .opacity(state == .notFound ? 0.55 : 1)
    }

    private func statusLine(_ agent: AgentKind, state: AgentState) -> some View {
        HStack(spacing: 6) {
            switch state {
            case .ready:
                Label("Ready", systemImage: "checkmark").foregroundStyle(Theme.green).fontWeight(.medium)
                if let account = accountText(agent) { Text("· " + account).foregroundStyle(Theme.secondaryText) }
            case .awaitingApproval:
                Label("Waiting for your approval in Codex", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
            case .notConnected:
                Text("Found on this Mac, not connected yet").foregroundStyle(Theme.secondaryText)
            case .notFound:
                Text("Not on this Mac").foregroundStyle(Theme.secondaryText)
            }
        }
        .font(.callout)
        .labelStyle(.titleAndIcon)
    }

    /// agy's own sign-in, step by step. You paste the code into agy, never into AgentSignal.
    private var agySignIn: some View {
        DisclosureGroup(isExpanded: $agyStepsOpen) {
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Click Open agy below (or type agy in any terminal).")
                step(2, "Pick Google OAuth. agy opens Google's sign-in page in your browser. Choose your account and allow access.")
                step(3, "Google Antigravity shows \"Paste this code into your application\". Click Copy to clipboard.")
                step(4, "Go back to the terminal where agy is waiting, paste the code (⌘V) and press Return.")
                HStack {
                    Button("Open agy in Terminal") { Actions.runInTerminal("agy", folder: Paths.home, account: nil) }
                    Spacer()
                }
                .padding(.top, 4)
                note("The code goes to agy, not to AgentSignal. AgentSignal never reads Antigravity's sign-in and never contacts Google: usage reaches it through agy's own status line.", color: Theme.secondaryText)
            }
            .padding(.top, 8)
        } label: {
            Text("How to sign in to Antigravity's CLI (agy)").font(.callout).foregroundStyle(Theme.blue)
                .onTapGesture { withAnimation { agyStepsOpen.toggle() } }
        }
        .padding(.leading, 40)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(Theme.text)
                .frame(width: 18, height: 18).background(Circle().fill(Theme.button))
            Text(text).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Usage, with the account risks

    @ViewBuilder private var usageRows: some View {
        Text("Show agent usage? Pick which agents AgentSignal may ask for their limits.")
            .font(.callout).foregroundStyle(Theme.secondaryText)
        ForEach(UsageAccess.agents, id: \.self) { UsageAccessRow(agent: $0) }
        consent($cloudSessions, "Cloud sessions",
                "Every 2 minutes, lists your Claude Code sessions on the web. If Claude Code's login runs out while one is going, has Claude Code renew it. Same small account risk as live Claude usage.")
            .onChange(of: cloudSessions) { _, on in if on { store.fetchCloudSessions(now: true) } }
        if state(of: .codex) != .notFound {
            consent($codexCloudSessions, "Codex cloud sessions (off unless you turn it on)",
                    "Without this, Codex sessions that run in the cloud don't show up. Every 2 minutes, sends your Codex login to OpenAI's own Codex server to list them and see if one is waiting for you. It never answers for you. OpenAI doesn't document this, so it can stop working, and there may be some account risk.")
                .disabled(!cloudSessions)
                .onChange(of: codexCloudSessions) { _, on in if on { store.fetchCloudSessions(now: true) } }
        }
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Claude usage from Claude Code's status line").foregroundStyle(Theme.text)
                Text("Works offline, but only while Claude Code runs in a terminal. A status line you already have keeps working.")
                    .font(.callout).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            let on = HookInstaller.statuslineInstalled
            Button(on ? "Remove" : "Install") { run { on ? try HookInstaller.uninstallStatusline() : try HookInstaller.installStatusline() } }
        }
    }

    private func consent(_ isOn: Binding<Bool>, _ title: String, _ detail: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(Theme.text)
                Text(detail).font(.callout).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }

    // MARK: Privacy

    @ViewBuilder private var privacyRows: some View {
        promise("lock", "Everything stays on this Mac, in \(tildePath(Paths.support.path)). There's no account and no analytics.")
        promise("hand.raised", "Only the checks above go online, each is read-only, and each can be turned off. Sign-ins are read at the moment of a request and never saved.")
        promise("exclamationmark.shield", "Antigravity: Google has suspended accounts used through tools that reuse its sign-in. AgentSignal never reads that sign-in and never contacts Google. It runs agy -p /usage only when you click ↻, which a Google reply says isn't supported on consumer plans, so leave it alone if you'd rather not take that risk.")
        promise("arrow.uturn.backward", "Connecting adds entries tagged AgentSignal to each agent's settings and backs the file up first. Remove takes out only those entries.")
    }

    private func promise(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.secondaryText).frame(width: 18)
            Text(text).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Alerts

    @ViewBuilder private var alertRows: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Notifications").foregroundStyle(Theme.text)
                Text(store.notificationsBlocked ? "Turned off for AgentSignal in macOS Settings → Notifications."
                     : "A pop-up when an agent needs you, finishes or stops.")
                    .font(.callout).foregroundStyle(store.notificationsBlocked ? Theme.amber : Theme.secondaryText)
            }
            Spacer()
            if store.notificationsAllowed {
                Label("Allowed", systemImage: "checkmark").foregroundStyle(Theme.green).fontWeight(.medium)
            } else {
                Button(store.notificationsBlocked ? "macOS Settings…" : "Allow") {
                    if store.notificationsBlocked {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.agentsignal.AgentSignal")!)
                    } else {
                        store.askForNotifications()
                    }
                }
            }
        }
        Toggle("Launch AgentSignal at login", isOn: $launchAtLogin)
            .toggleStyle(.checkbox)
            .onChange(of: launchAtLogin) { _, on in
                run { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text).font(.callout).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private func run(_ action: () throws -> Void) {
        do { try action(); message = "" } catch { message = error.localizedDescription }
        refresh += 1
    }

    private func finish() {
        setupDone = !HookInstaller.runsFromTemporaryPlace   // shown again once the app is moved
        store.discoverAccounts()   // picks up sign-ins made during setup
        if setupDone {   // the first online checks, with the choices made above (see Store.setupDone)
            store.fetchLiveClaudeUsage(now: true)
            store.fetchLiveCodexUsage(now: true)
            store.fetchCloudSessions(now: true)
            Updater.shared.check(now: true)
            store.checkSignInEnds()
            store.askForNotifications()
        }
        dismissWindow(id: "setup")
        openWindow(id: "main")
    }
}

// MARK: Usage access

/// Which check fetches each agent's limits, its setting, and what allowing it means.
/// Used by the setup window and by the "Allow…" button on a usage card.
enum UsageAccess {
    static let agents: [AgentKind] = [.claude, .codex, .agy]

    static func key(_ agent: AgentKind) -> String {
        switch agent {
        case .claude: "liveClaudeUsageOptIn"
        case .codex: "liveCodexUsage"
        default: "agyUsage"
        }
    }

    /// Claude and Codex were on before this prompt existed, so they stay on by default; agy is off.
    static func isOn(_ agent: AgentKind) -> Bool {
        UserDefaults.standard.object(forKey: key(agent)) as? Bool ?? (agent != .agy)
    }

    static func detail(_ agent: AgentKind) -> String {
        switch agent {
        case .claude: "Every 10 minutes, asks Anthropic for your limits with your Claude Code sign-in, the same read-only request /usage makes. Anthropic's terms say a Pro or Max sign-in shouldn't be used by other tools, so there is a small risk to your account. macOS may ask once to let AgentSignal read Claude Code's saved sign-in."
        case .codex: "Every 10 minutes, asks Codex's own app server for your limits, the way the Codex app does. AgentSignal never reads Codex's sign-in."
        default: "Runs agy -p /usage, exactly as you'd type it, only when you click ↻. agy asks Google itself and AgentSignal never sees its sign-in, but a Google reply says this isn't supported on consumer plans, so there is some risk. Numbers still fill in by themselves while you use agy in a terminal."
        }
    }

    @MainActor
    static func set(_ agent: AgentKind, _ on: Bool, store: Store) {
        UserDefaults.standard.set(on, forKey: key(agent))
        if on { store.refreshUsageNow(agent) }
    }
}

/// One agent with its usage switch.
struct UsageAccessRow: View {
    @Environment(Store.self) private var store
    let agent: AgentKind
    @State private var on = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AgentIcon(agent: agent, size: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(agent.displayName).foregroundStyle(Theme.text)
                Text(UsageAccess.detail(agent)).font(.callout).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("Live usage for \(agent.displayName)", isOn: Binding(get: { on }, set: { value in
                on = value
                UsageAccess.set(agent, value, store: store)
            })).toggleStyle(.switch).labelsHidden()
        }
        .onAppear { on = UsageAccess.isOn(agent) }
    }
}

/// "Show agent usage?" with a switch per agent and Allow / Don't allow, from a usage card's banner.
struct UsageAccessPrompt: View {
    @Environment(Store.self) private var store
    let agents: [AgentKind]
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Show agent usage?").font(.title2.bold())
            Text("AgentSignal can ask these agents for your limits. Pick which ones to allow.")
                .font(.callout).foregroundStyle(Theme.secondaryText)
            ForEach(agents, id: \.self) { agent in
                HStack(alignment: .top, spacing: 12) {
                    AgentIcon(agent: agent, size: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(agent.displayName).fontWeight(.medium)
                        Text(UsageAccess.detail(agent)).font(.callout).foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.cardBorder))
            }
            HStack {
                Spacer()
                Button("Don't allow") {
                    for agent in agents { UsageAccess.set(agent, false, store: store) }
                    done()
                }
                Button("Allow") {
                    for agent in agents { UsageAccess.set(agent, true, store: store) }
                    done()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

private extension View {
    /// The setup window's title said "Welcome to AgentSignal" over its own heading, and the
    /// heading scrolled under it. The window has no title text, and a clear edge at the top.
    @ViewBuilder func removingWindowTitle() -> some View {
        if #available(macOS 26, *) {
            toolbar(removing: .title).scrollEdgeEffectStyle(.hard, for: .top)
        } else if #available(macOS 15, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }
}
