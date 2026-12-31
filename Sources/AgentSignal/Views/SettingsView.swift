import SwiftUI
import UserNotifications
import ServiceManagement

struct SettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage("terminal") private var terminal = "terminal"
    @AppStorage("notifications") private var notifications = true
    @State private var notificationStatus = ""
    @AppStorage("liveClaudeUsageOptIn") private var liveClaudeUsage = true
    @AppStorage("cloudSessions") private var cloudSessions = true
    @AppStorage("codexCloudSessions") private var codexCloudSessions = false
    @AppStorage("liveCodexUsage") private var liveCodexUsage = true
    @AppStorage("agyUsage") private var agyUsage = false
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("limitAlerts") private var limitAlerts = true
    @AppStorage("updateCheck") private var updateCheck = true
    @State private var answerFromMenuBar = FileManager.default.fileExists(atPath: Paths.answerPermissions.path)
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var message = ""
    @State private var trustError = ""   // shown under Trust hooks, not at the bottom with `message`
    @State private var refresh = 0   // bumps the view after installing hooks

    var body: some View {
        Form {
            Section(header: Text("Agents").capsLabel()) {
                if HookInstaller.runsFromTemporaryPlace {
                    Text(HookInstaller.moveAppFirst).font(.callout).foregroundStyle(Theme.amber)
                }
                hookRow(.claude, detail: "Adds hooks to \(HookInstaller.claudeHomes.map { tildePath($0) + "/settings.json" }.joined(separator: " and "))")
                hookRow(.codex, detail: "Adds hooks.json to \(HookInstaller.codexHomes.isEmpty ? "~/.codex" : HookInstaller.codexHomes.map(tildePath).joined(separator: ", ")). Then trust them (below, or in Codex: Settings → Hooks → Trust all), and start a new chat.")
                hookRow(.opencode, detail: "Adds a small plugin file to ~/.config/opencode/plugins/agentsignal.js (opencode's official plugin folder). It gives exact Working, Needs you and Finished states. Restart opencode after installing.")
                hookRow(.agy, detail: "Adds Antigravity's official local hooks to ~/.gemini/config/hooks.json, and a status line command to ~/.gemini/antigravity-cli/settings.json so the agy CLI hands over its quota. AgentSignal never contacts Google and never reads Antigravity's login.")
                HStack {
                    VStack(alignment: .leading) {
                        Text("Claude usage from Claude Code's status line")
                        Text("Only runs in Claude Code in a terminal, not in the Claude app. Any status line you already have keeps working.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let on = HookInstaller.statuslineInstalled
                    Button(on ? "Remove" : "Install") {
                        run { on ? try HookInstaller.uninstallStatusline() : try HookInstaller.installStatusline() }
                    }
                }
            }
            .id(refresh)

            Section(header: Text("Accounts").capsLabel()) { LoginsView() }

            Section(header: Text("Usage and cloud sessions").capsLabel()) {
                Toggle(isOn: $liveClaudeUsage) {
                    VStack(alignment: .leading) {
                        Text("Live Claude usage")
                        Text("Every 10 minutes (or when you click ↻), asks Anthropic for your current limits with your Claude Code login, the same read-only request Claude Code's /usage makes. Anthropic's policy says a Pro/Max login shouldn't be used by other tools, so there is a small risk to your account. Without it, AgentSignal shows the limits Claude Code last saved on your Mac. Only this and the checks below go online. macOS may ask once to let it read each login's \"Claude Code-credentials\" keychain item.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: liveClaudeUsage) { _, on in if on { store.fetchLiveClaudeUsage(now: true) } }
                Toggle(isOn: $liveCodexUsage) {
                    VStack(alignment: .leading) {
                        Text("Live Codex usage")
                        Text("Every 10 minutes (or ↻), asks Codex's own app server (`codex app-server`) for your current limits, the way the Codex app does. This check doesn't use Codex's login itself. Without it, Codex numbers update only after you send Codex a message.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: liveCodexUsage) { _, on in if on { store.fetchLiveCodexUsage(now: true) } }
                Toggle(isOn: $agyUsage) {
                    VStack(alignment: .leading) {
                        Text("Antigravity usage when you click ↻")
                        Text("Runs `agy -p /usage`, exactly as you'd type it, only when you click ↻ and at most once a minute. agy asks Google itself; AgentSignal never reads its sign-in. A Google reply says wrapping agy in other apps isn't supported on consumer plans, so there is some risk. Off by default. Numbers still fill in by themselves while you use agy in a terminal.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $cloudSessions) {
                    VStack(alignment: .leading) {
                        Text("Cloud sessions")
                        Text("Every 2 minutes, lists your Claude Code sessions on the web (the same read-only request the Claude app's Code tab makes, with your Claude Code login). If that login runs out while one is working or waiting for you, runs `claude -p /usage` so Claude Code renews it, at most every 8 hours. Same small account risk as above.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: cloudSessions) { _, on in if on { store.fetchCloudSessions(now: true) } }
                Toggle(isOn: $codexCloudSessions) {
                    VStack(alignment: .leading) {
                        Text("Codex cloud sessions")
                        Text("Every 2 minutes, lists your Codex cloud sessions and checks whether a running one is waiting for you. Codex has no command for this any more, so AgentSignal reads your Codex login and sends it to OpenAI's own Codex server. It only listens and never answers for you. If that login runs out while one is working or waiting for you, asks Codex to renew it, at most every 8 hours. OpenAI doesn't document this, so it can stop working, and there may be some account risk. Off by default.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !cloudSessions { Text("Turn on Cloud sessions first.").font(.caption).foregroundStyle(Theme.amber) }
                    }
                }
                .disabled(!cloudSessions)
                .onChange(of: codexCloudSessions) { _, on in if on { store.fetchCloudSessions(now: true) } }
            }

            Section(header: Text("Behaviour").capsLabel()) {
                Picker("Appearance", selection: $appearance) {
                    Text("Dark").tag("dark")
                    Text("Light").tag("light")
                    Text("Match macOS").tag("system")
                }
                .onChange(of: appearance) { Appearance.apply() }
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        run { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                    }
                Toggle("Notify when an agent needs you, finishes or stops", isOn: $notifications)
                if notifications {
                    HStack {
                        Text(notificationStatus).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("macOS Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.agentsignal.AgentSignal")!)
                        }
                        Button("Send a test") { sendTestNotification() }
                    }
                    .onAppear { checkNotifications() }
                }
                Toggle(isOn: $limitAlerts) {
                    VStack(alignment: .leading) {
                        Text("Notify when a limit is nearly used up or going fast")
                        Text("Once per limit window: at 85% used, and when your pace so far would use it up before it resets.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $answerFromMenuBar) {
                    VStack(alignment: .leading) {
                        Text("Answer permission prompts from the menu bar")
                        Text("Claude Code and Codex wait up to 30 seconds for your Allow or Deny here before showing their own prompt.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: answerFromMenuBar) { _, on in
                    if on { try? "30".write(to: Paths.answerPermissions, atomically: true, encoding: .utf8) }
                    else { try? FileManager.default.removeItem(at: Paths.answerPermissions) }
                }
                Picker("Terminal for new and resumed sessions", selection: $terminal) {
                    Text("Terminal").tag("terminal")
                    Text("Ghostty").tag("ghostty")
                }
            }

            Section(header: Text("Updates").capsLabel()) {
                Toggle(isOn: $updateCheck) {
                    VStack(alignment: .leading) {
                        Text("Check for updates")
                        Text("Every hour, asks GitHub for AgentSignal's latest release. Nothing about you is sent. A newer one shows an \"Update available\" badge; it's only downloaded and installed when you click it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: updateCheck) { _, on in if on { Updater.shared.check(now: true) } else { Updater.shared.release = nil } }
                HStack {
                    if Updater.version == "0.0.0" {
                        Text("You built this copy yourself, so it isn't updated.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Version \(Updater.version)")
                        UpdateBadge()
                        Spacer()
                        if let checked = Updater.shared.lastCheck {
                            Text("Checked \(checked.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Check now") { Updater.shared.check(now: true) }.disabled(!updateCheck)
                    }
                }
            }

            Section(header: Text("Data").capsLabel()) {
                LabeledContent("Stored in", value: tildePath(Paths.support.path))
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.open(Paths.support) }
                    Button("Find accounts on this Mac") { store.discoverAccounts() }
                    Button("Show setup again") { NotificationCenter.default.post(name: .openSetupWindow, object: nil) }
                }
            }

            if !message.isEmpty { Text(message).foregroundStyle(.red).font(.caption) }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
    }

    private func hookRow(_ agent: AgentKind, detail: String) -> some View {
        // A login that appeared later needs Install once more.
        let missing = agent == .codex ? HookInstaller.codexHomesNotConnected : agent == .claude ? HookInstaller.claudeHomesNotConnected : []
        let installed = HookInstaller.isInstalled(agent) && missing.isEmpty
        let untrusted = agent == .codex && installed && !HookInstaller.codexHomesAwaitingApproval.isEmpty
        return HStack(alignment: .top, spacing: 10) {
            AgentIcon(agent: agent, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                // Codex hooks that aren't trusted yet don't run, so it isn't connected (the setup window says the same).
                Text(agent.displayName + (untrusted ? "  · waiting for your approval in Codex" : installed ? "  ✓ connected" : ""))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if untrusted {
                    Text("Installed, not trusted yet in \(HookInstaller.codexHomesAwaitingApproval.map(tildePath).joined(separator: ", ")). Click Trust hooks (or in Codex: Settings → Hooks → Trust all, or /hooks), then start a new chat.")
                        .font(.caption).foregroundStyle(Theme.amber)
                    Button("Trust hooks") {
                        HookInstaller.trustCodexHooks { error in trustError = error ?? ""; refresh += 1 }
                    }
                    .padding(.top, 2)
                    if !trustError.isEmpty { Text(trustError).font(.caption).foregroundStyle(Theme.red) }
                }
            }
            Spacer()
            Button(installed ? "Remove" : "Install") {
                run { installed ? try HookInstaller.uninstall(agent) : try HookInstaller.install(agent) }
            }
            .disabled(!installed && HookInstaller.runsFromTemporaryPlace)
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); message = "" } catch { message = error.localizedDescription }
        refresh += 1
    }
}

// MARK: Notifications check

extension SettingsView {
    /// Says whether macOS lets AgentSignal show pop-ups, so a silent one can be explained.
    func checkNotifications() {
        guard Store.inAppBundle else { notificationStatus = "Only the installed app can show pop-ups."; return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let text = switch settings.authorizationStatus {
            case .authorized, .provisional:
                settings.alertStyle == .none ? "Allowed, but the style is None: pick Banners or Alerts in macOS Settings."
                    : "Allowed by macOS."
            case .denied: "Turned off for AgentSignal in macOS Settings → Notifications."
            default: "macOS hasn't asked yet. Send a test to get the question."
            }
            DispatchQueue.main.async { notificationStatus = text }
        }
    }

    func sendTestNotification() {
        guard Store.inAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            let content = UNMutableNotificationContent()
            content.title = "AgentSignal"
            content.body = "Test notification. This is how you'll hear about your agents."
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "test", content: content, trigger: nil))
            checkNotifications()
        }
    }
}
