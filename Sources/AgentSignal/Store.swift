import Foundation
import Observation
import UserNotifications

/// The single source of truth. It reads hook events, keeps sessions/projects/accounts,
/// and saves everything to ~/Library/Application Support/AgentSignal/data.json.
@MainActor @Observable
final class Store {
    /// Everything that is saved. Views redraw whenever `data` is written, even with the same value,
    /// and each redraw of a window (open or not) leaves memory behind in AppKit that is never freed.
    /// The timer rewrites it every few seconds without changing anything, which grew the app to
    /// over 1 GB in a few days, so only a real change tells the views.
    @ObservationIgnored private var saved = AppData()
    var data: AppData {
        get { access(keyPath: \.data); return saved }
        set {
            guard newValue != saved else { return }
            withMutation(keyPath: \.data) { saved = newValue }
        }
    }
    let machineName = Store.cleanMachineName(Host.current().localizedName ?? "This Mac")

    /// "MacBook Pro (38)" becomes "MacBook Pro".
    nonisolated static func cleanMachineName(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
    }
    private var timer: Timer?
    private var tick = 0

    /// Tests create a Store with `live: false`: no timer, no notifications, no account discovery.
    init(live: Bool = true) {
        if live, Bundle.main.bundlePath.hasSuffix(".app") { FromAgentDeck.moveSettingsAndHooks() }
        load()
        guard live else { return }
        moveListsFromSettings()
        Store.current = self
        if Online.offline { Demo.decorate(self) }   // demo screenshots only
        if data.accounts.isEmpty { discoverAccounts() }
        // Only the installed app: a debug build would point the hooks at .build/.
        if Bundle.main.bundlePath.hasSuffix(".app") { HookInstaller.updateHooksIfNeeded() }
        // Antigravity has no login AgentSignal reads, so its card is added once it's on this Mac.
        if !data.accounts.contains(where: { $0.agent == .agy }), FileManager.default.fileExists(atPath: Paths.home + "/.gemini") {
            _ = accountFor(agent: .agy, configDir: Paths.home + "/.gemini")
        }
        processEvents()
        syncClaudeProjects()
        nameClaudeSessions()
        hideOldEmptySessions()
        fixHomeProject()
        mergeUnsorted()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.everySecond() }
        }
        followClaudeLogins()
        refreshCodexUsage()
        refreshCodexSessions()
        readClaudeCachedUsage()
        fetchLiveClaudeUsage()
        fetchLiveCodexUsage()
        fetchCloudSessions()
        Updater.shared.check()
        notificationsEnabled = true
        remindAboutStopped()
        if Store.setupDone { askForNotifications() }   // the setup window asks with its own button
        checkSignInEnds()
        checkLimitAlerts()
    }
    /// On once loading is done, so old changes never pop up. A question that came while AgentSignal was
    /// closed and still waits for you is alerted then, once.
    var notificationsEnabled = false {
        didSet {
            guard notificationsEnabled else { return }
            for session in data.sessions where askedWhileClosed.contains(session.id) && session.status == .needsYou { notify(session, from: .working) }
            askedWhileClosed = []
        }
    }
    private var askedWhileClosed: Set<Session.ID> = []
    /// Until the setup window's Start is clicked, nothing goes online, no sign-in is read and macOS
    /// isn't asked about pop-ups, so the choices made there count from the very first request.
    static var setupDone: Bool { UserDefaults.standard.bool(forKey: "setupDone") }
    /// Codex login folders whose login has expired (seen when asking for cloud tasks).
    var signInNeeded: Set<String> = [] {
        didSet { oldValue.subtracting(signInNeeded).forEach { forgetHidden("login \($0)") } }
    }
    /// Claude login folders whose sign-in Anthropic refused, so their live usage can't update until `claude` runs once.
    var claudeSignInExpired: Set<String> = [] {
        didSet { oldValue.subtracting(claudeSignInExpired).forEach { forgetHidden(claudeSignInAlert($0)) } }
    }
    /// Login folders where Claude Code hasn't run for a few hours, so its access token is old and live usage waits for it.
    /// Happens every day and fixes itself, so the usage card mentions it and Attention doesn't.
    var claudeUsagePaused: Set<String> = []
    /// The same for the cloud session lists, of Claude and Codex logins: their cloud cards keep their last status until then.
    var cloudPaused: Set<String> = []
    /// A cloud card that was going when its login ran out: it may have finished since, and nothing can tell.
    func isOutdated(_ session: Session) -> Bool {
        session.runsIn == .cloud && [.starting, .working, .needsYou].contains(session.status) && cloudPaused.contains(cloudLogin(of: session))
    }
    /// The login folder a cloud session is asked about with.
    private func cloudLogin(of session: Session) -> String {
        account(session.accountID)?.configDir ?? (session.agent == .codex ? Paths.home + "/.codex" : Paths.claude)
    }
    /// Codex was installed with npm and its `node` can't be found, so it can't start.
    var codexNeedsNode = false { didSet { if !codexNeedsNode { forgetHidden("codex needs node") } } }

    // MARK: Attention: everything that needs you, besides sessions

    struct AttentionItem: Identifiable {
        /// longStopped has its own Show and Hide buttons; a click on the row itself only shows.
        enum Action { case usage(UUID), settings, trustCodexHooks, copy(String), notificationSettings, longStopped }
        /// Includes what the alert is about (e.g. which reset), so a hidden one comes back when that changes.
        var id: String
        var symbol: String
        var text: String
        var detail: String
        var action: Action
        /// Other ids that hiding this one hides too (a limit's reset time can shift by a few minutes between readings).
        var alsoHides: [String] = []
    }

    /// Limits nearly used up, logins that expired, hooks missing or not approved. Ones you hid are left out.
    var attention: [AttentionItem] {
        _ = attentionVersion
        var items: [AttentionItem] = []
        for account in data.accounts {
            for w in account.currentUsage where w.nearlyFull {
                let resets = w.resetsAt.map { "Resets " + $0.formatted(.dateTime.weekday().hour().minute()) } ?? ""
                // Keyed by the hour it resets in: the same window reads a few minutes apart from one source to the next.
                let hour = Int((w.resetsAt?.timeIntervalSince1970 ?? 0) / 3600)
                let key = { (h: Int) in "usage \(account.id) \(w.name) h\(h)" }
                items.append(AttentionItem(id: nameKeptWhileSnoozed("usage \(account.id) \(w.name) h", hour) { abs($0 - hour) <= 1 },
                                           symbol: "gauge.with.dots.needle.100percent",
                                           text: "\(title(of: account)): \(w.name) \(w.percent)% used", detail: resets,
                                           action: .usage(account.id), alsoHides: [key(hour - 1), key(hour), key(hour + 1)]))
            }
        }
        for (home, end) in claudeSignInEnds.sorted(by: { $0.key < $1.key }) where end.timeIntervalSinceNow < Store.signInWarning {
            let when = end.formatted(.dateTime.weekday().month().day().hour().minute())
            let command = Logins.command("claude auth login", .claude, home: home)
            items.append(AttentionItem(id: "\(claudeSignInAlert(home)) ends \(Int(end.timeIntervalSince1970))", symbol: "clock.badge.exclamationmark",
                                       text: "\(claudeSignInName(home)) " + (end < Date() ? "has ended" : "ends \(when)"),
                                       detail: "Run \(command) in Terminal. Click to copy it", action: .copy(command)))
        }
        if notificationsBlocked, UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true {
            items.append(AttentionItem(id: "notifications off", symbol: "bell.slash",
                                       text: "macOS blocks AgentSignal's pop-ups",
                                       detail: "Click to open Notifications, then turn on AgentSignal", action: .notificationSettings))
        }
        // A sign-in that has ended already has its own line above.
        for home in claudeSignInExpired.sorted() where claudeSignInEnds[home].map({ $0 > Date() }) ?? true {
            let command = Logins.command("claude", .claude, home: home)
            items.append(AttentionItem(id: claudeSignInAlert(home), symbol: "person.crop.circle.badge.exclamationmark",
                                       text: "\(claudeSignInName(home)) has expired",
                                       detail: "Right-click ↻ in Usage for a hard refresh, or run claude. Click to copy: \(command)", action: .copy(command)))
        }
        if codexNeedsNode {
            items.append(AttentionItem(id: "codex needs node", symbol: "exclamationmark.triangle",
                                       text: "Codex limits and cloud tasks can't update",
                                       detail: "Codex needs Node.js, and AgentSignal can't find it. Click to copy: brew install node",
                                       action: .copy("brew install node")))
        }
        for home in signInNeeded.sorted() {
            let command = Logins.command("codex login", .codex, home: home)
            items.append(AttentionItem(id: "login \(home)", symbol: "person.crop.circle.badge.exclamationmark",
                                       text: "Codex login in \(home.replacingOccurrences(of: Paths.home, with: "~")) has expired",
                                       detail: "Click to copy: \(command)", action: .copy(command)))
        }
        // An expired login can't run hooks anyway; its "expired" line says what to do.
        for home in HookInstaller.codexHomesAwaitingApproval where !signInNeeded.contains(home) {
            items.append(AttentionItem(id: "approve \(home)", symbol: "checkmark.shield",
                                       text: "Codex hooks in \(home.replacingOccurrences(of: Paths.home, with: "~")) aren't approved",
                                       detail: "Click to trust them", action: .trustCodexHooks))
        }
        if HookInstaller.isInstalled(.codex) {
            for home in HookInstaller.codexHomesNotConnected {
                items.append(AttentionItem(id: "new codex login \(home)", symbol: "link.badge.plus",
                                           text: "New Codex login in \(home.replacingOccurrences(of: Paths.home, with: "~")) isn't connected yet",
                                           detail: "Click Install next to Codex in Settings", action: .settings))
            }
        }
        for home in HookInstaller.claudeHomesNotConnected where !isRemovedClaude(home) {
            items.append(AttentionItem(id: "new claude login \(home)", symbol: "link.badge.plus",
                                       text: "Claude login in \(home.replacingOccurrences(of: Paths.home, with: "~")) isn't connected yet",
                                       detail: "Click Install next to Claude in Settings", action: .settings))
        }
        // Only agents the user connected. Hooks that were installed before this list existed count too.
        for agent in AgentKind.allCases {
            if HookInstaller.isInstalled(agent) {
                if !HookInstaller.wasConnected(agent) { HookInstaller.setConnected(agent, true) }
            } else if HookInstaller.wasConnected(agent) {
                items.append(AttentionItem(id: "connect \(agent.rawValue)", symbol: "link.badge.plus",
                                           text: "\(agent.displayName) isn't connected to AgentSignal anymore",
                                           detail: "Reinstall its hooks in Settings", action: .settings))
            }
        }
        let old = longStopped
        if let newest = old.map({ Int($0.statusSince.timeIntervalSince1970) }).max() {
            // One card less is nothing new, so a snooze holds until a session that stopped later joins.
            items.append(AttentionItem(id: nameKeptWhileSnoozed("stopped ", newest) { $0 >= newest }, symbol: "stop.circle",
                                       text: old.count == 1 ? "1 session stopped for 2+ days" : "\(old.count) sessions stopped for 2+ days",
                                       detail: "Still needed?", action: .longStopped))
        }
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "hiddenAttention") ?? [])
        return items.filter { item in
            // The stopped-sessions line comes back only when a session that wasn't there when you hid it joins.
            if case .longStopped = item.action { return !old.allSatisfy { hidden.contains("stopped \($0.id)") } }
            return !hidden.contains(item.id)
        }
    }

    /// The alert about one Claude login's sign-in, and how it is called there. With ~/.claude there's no need to name it.
    private func claudeSignInAlert(_ home: String) -> String { home == Paths.claude ? "claude sign-in" : "claude sign-in \(home)" }
    private func claudeSignInName(_ home: String) -> String {
        "Claude Code's sign-in" + (home == Paths.claude ? "" : " in \(home.replacingOccurrences(of: Paths.home, with: "~"))")
    }

    /// An account's title, with its email when another account has the same title (two Personal ones).
    func title(of account: Account) -> String {
        let isShared = data.accounts.contains { $0.id != account.id && $0.title == account.title }
        return isShared && !account.email.isEmpty ? "\(account.title) (\(account.email))" : account.title
    }

    func hideAttention(_ item: AttentionItem) {
        var hidden = UserDefaults.standard.stringArray(forKey: "hiddenAttention") ?? []
        if case .longStopped = item.action { hidden += longStopped.map { "stopped \($0.id)" } }
        else { hidden += [item.id] + item.alsoHides }
        UserDefaults.standard.set(Array(hidden.suffix(500)), forKey: "hiddenAttention")
        attentionVersion += 1
    }
    /// An alert you hid is about that one time. Once its cause is gone, the next time shows again.
    private func forgetHidden(_ id: String) {
        guard var hidden = UserDefaults.standard.stringArray(forKey: "hiddenAttention"), hidden.contains(id) else { return }
        hidden.removeAll { $0 == id }
        UserDefaults.standard.set(hidden, forKey: "hiddenAttention")
        attentionVersion += 1
    }
    /// The same for alerts whose cause isn't kept in the store: hooks, and sessions that no longer are stopped.
    func forgetHiddenAlerts() {
        let waiting = HookInstaller.codexHomesAwaitingApproval
        for home in HookInstaller.codexHomes where !waiting.contains(home) { forgetHidden("approve \(home)") }
        for agent in AgentKind.allCases where HookInstaller.isInstalled(agent) { forgetHidden("connect \(agent.rawValue)") }
        for session in data.sessions where session.status != .stopped { forgetHidden("stopped \(session.id)") }
    }
    /// Bumped when an alert is hidden, so the views redraw.
    var attentionVersion = 0

    /// Accounts that get a usage card. opencode has no plan limits, so it gets none.
    var usageAccounts: [Account] { orderedAccounts.filter { $0.agent != .opencode } }

    /// Accounts in your order: the ones you dragged into place first, then the rest as they were found.
    var orderedAccounts: [Account] { data.accounts.sorted { ($0.order ?? .max) < ($1.order ?? .max) } }

    /// The usage card being dragged.
    var draggedAccount: UUID?

    /// Puts an account in another one's place; the ones between them move over by one.
    func moveAccount(_ id: UUID, to target: UUID) {
        var ids = orderedAccounts.map(\.id)
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return }
        ids.insert(ids.remove(at: from), at: to)
        for i in data.accounts.indices { data.accounts[i].order = ids.firstIndex(of: data.accounts[i].id) }
        save()
    }

    // MARK: Limit alerts

    /// A pop-up when a limit reaches 85%, and one when it's on track to run out before it resets.
    /// Each fires once per window (the reset time is part of its key). Runs at launch and every minute.
    func checkLimitAlerts(now: Date = Date()) {
        guard UserDefaults.standard.object(forKey: "limitAlerts") as? Bool ?? true else { return }
        var sent = UserDefaults.standard.stringArray(forKey: "limitAlertsSent") ?? []
        for account in usageAccounts {
            for w in account.usage {
                guard let resets = w.resetsAt, resets > now else { continue }
                let window = "\(account.id) \(w.name) "
                let key = window + "\(Int(w.resetMinute))"
                // The reset time of one window can move by a few minutes.
                func wasSent(_ kind: String) -> Bool {
                    sent.contains { $0.hasPrefix(kind + window) && abs((Double($0.dropFirst((kind + window).count)) ?? 0) - w.resetMinute) <= 600 }
                }
                let resetText = "Resets \(resets.formatted(.dateTime.weekday().hour().minute()))."
                if w.nearlyFull {
                    guard !wasSent("full ") else { continue }
                    sent.append("full " + key)
                    post(title: "\(title(of: account)): \(w.name) \(w.percent)% used", body: resetText, id: "limit full " + key)
                } else if let out = w.runsOut(now: now), !wasSent("pace ") {
                    sent.append("pace " + key)
                    post(title: "\(title(of: account)): \(w.name) limit is going fast",
                         body: "At this pace it runs out in \(timeLeft(until: out, now: now)). \(resetText)", id: "limit pace " + key)
                }
            }
        }
        UserDefaults.standard.set(Array(sent.suffix(100)), forKey: "limitAlertsSent")
    }

    // MARK: Lookups used by the views

    /// Sessions in the lists, newest first. Hidden ones (and those of hidden projects) are left out.
    var sessions: [Session] {
        data.sessions
            .filter { $0.hidden != true && project($0.projectID)?.hidden != true }
            .sorted { $0.lastActivity > $1.lastActivity }
    }
    /// What "Show hidden" lists.
    var hiddenSessions: [Session] {
        data.sessions.filter { $0.hidden == true || project($0.projectID)?.hidden == true }
            .sorted { $0.lastActivity > $1.lastActivity }
    }
    /// The ones that need you are in the order they started waiting, so a new one never pushes the one you are reading away.
    func sessions(status: SessionStatus) -> [Session] {
        let found = sessions.filter { $0.status == status }
        return status == .needsYou ? found.sorted { $0.statusSince < $1.statusSince } : found
    }
    /// Working and starting sessions, the latest turn first. Every step moves lastActivity, which would shuffle them all the time.
    var workingSessions: [Session] {
        sessions.filter { $0.status == .working || $0.status == .starting }.sorted { $0.statusSince > $1.statusSince }
    }
    func sessions(in project: Project) -> [Session] { sessions.filter { $0.projectID == project.id } }
    func project(_ id: UUID?) -> Project? { data.projects.first { $0.id == id } }

    /// Projects in your order: the ones you dragged into place first, then the rest A to Z.
    /// Every project list (popover, sidebar, the table's groups) uses this.
    var orderedProjects: [Project] {
        data.projects.sorted { a, b in
            if a.order != b.order { return (a.order ?? .max) < (b.order ?? .max) }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// The projects to list or offer in a menu: not the ones you hid.
    var shownProjects: [Project] { orderedProjects.filter { $0.hidden != true } }
    /// Machines with a session in the lists, and always this Mac.
    var shownMachines: [String] { Set(sessions.map(\.machine) + [machineName]).sorted() }

    /// Drops a dragged project just before another one (nil: at the end). From then on every
    /// project has a place of its own, so the order stays as you left it.
    func moveProject(_ id: UUID, before target: UUID?) {
        guard id != target else { return }
        var ids = orderedProjects.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        ids.remove(at: from)
        ids.insert(id, at: target.flatMap { ids.firstIndex(of: $0) } ?? ids.count)
        for (place, id) in ids.enumerated() {
            if let i = data.projects.firstIndex(where: { $0.id == id }) { data.projects[i].order = place }
        }
        save()
    }
    func account(_ id: UUID?) -> Account? { data.accounts.first { $0.id == id } }
    var needsYouCount: Int { data.sessions.filter { $0.status == .needsYou }.count }

    // MARK: Snooze

    /// Alerts and waiting sessions you snoozed, and until when. A session's key has the time it
    /// started waiting, and an alert's id says what it's about, so a new request or a changed alert
    /// isn't snoozed. Kept in UserDefaults ("snoozed": key → seconds since 1970).
    var snoozes: [String: Date] = (UserDefaults.standard.dictionary(forKey: "snoozed") as? [String: Double] ?? [:])
        .mapValues { Date(timeIntervalSince1970: $0) } {
        didSet { UserDefaults.standard.set(snoozes.mapValues(\.timeIntervalSince1970), forKey: "snoozed") }
    }
    static func snoozeKey(_ session: Session) -> String { "session \(session.id) \(Int(session.statusSince.timeIntervalSince1970))" }
    static func snoozeKey(_ item: AttentionItem) -> String { "attention \(item.id)" }
    func snoozedUntil(_ key: String, now: Date = Date()) -> Date? { snoozes[key].flatMap { $0 > now ? $0 : nil } }
    /// The name of an alert that has a number in it, like "usage … h500123". While you have snoozed it under
    /// another number that still means the same thing, it keeps that name.
    private func nameKeptWhileSnoozed(_ name: String, _ number: Int, same: (Int) -> Bool) -> String {
        let snoozed = snoozes.keys.compactMap { $0.hasPrefix("attention " + name) ? Int($0.dropFirst(("attention " + name).count)) : nil }
        return name + "\(snoozed.first(where: same) ?? number)"
    }
    func snooze(_ key: String, until: Date) { snoozes[key] = until }
    func unsnooze(_ key: String) { snoozes[key] = nil }
    /// Drops snoozes that have run out, so their cards and the menu bar count come back.
    func expireSnoozes(now: Date = Date()) {
        let left = snoozes.filter { $0.value > now }
        if left.count != snoozes.count { snoozes = left }
    }

    /// The menu bar number: alerts plus sessions waiting for you, leaving out snoozed ones.
    func menuBarCount(now: Date = Date()) -> Int {
        let waiting = sessions(status: .needsYou).filter { snoozedUntil(Store.snoozeKey($0), now: now) == nil }
        let alerts = attention.filter { snoozedUntil(Store.snoozeKey($0), now: now) == nil }
        return waiting.count + alerts.count
    }

    // MARK: Editing (called from the UI)

    /// Changes a card as it is now. A view's own copy can be older, for example while a dialog is open.
    func edit(_ id: Session.ID, _ change: (inout Session) -> Void) {
        guard var session = data.sessions.first(where: { $0.id == id }) else { return }
        change(&session)
        update(session)
    }

    /// Takes what you can edit on a card: its title, project, account and note.
    func update(_ session: Session) {
        guard let i = data.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        if session.title != data.sessions[i].title { data.sessions[i].title = session.title; data.sessions[i].renamed = true }
        if session.projectID != data.sessions[i].projectID { data.sessions[i].projectID = session.projectID; data.sessions[i].moved = true }
        if session.accountID != data.sessions[i].accountID { data.sessions[i].accountID = session.accountID; data.sessions[i].pickedAccount = true }
        data.sessions[i].note = session.note
        save()
    }

    func update(_ project: Project) {
        var project = project
        project.folders = project.folders.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }   // as the shell completes it
        if let i = data.projects.firstIndex(where: { $0.id == project.id }) {
            let before = data.projects[i]
            data.projects[i] = project
            if project.name != before.name, before.originalName == nil { data.projects[i].originalName = before.name }
        } else { data.projects.append(project) }
        save()
    }

    func update(_ account: Account) {
        if let i = data.accounts.firstIndex(where: { $0.id == account.id }) {
            let now = data.accounts[i]
            data.accounts[i] = account
            if account.label != now.label { data.accounts[i].renamed = true }
            // New numbers can come in while the Edit window is open: those stay.
            if (now.usageAsOf ?? .distantPast) > (account.usageAsOf ?? .distantPast) {
                data.accounts[i].usage = now.usage
                data.accounts[i].usageAsOf = now.usageAsOf
                data.accounts[i].usageUpdated = now.usageUpdated
                data.accounts[i].plan = now.plan
                data.accounts[i].workspace = now.workspace
            }
        } else {   // added by hand, maybe one you removed before
            var account = account
            if account.agent == .codex {
                // One folder can hold a Personal and a Business one: only the one you add comes back. A name of your own can mean either.
                let typed = !["Personal", "Business"].contains(account.label)
                let back = data.removedAccounts?.last {
                    let business = $0.workspace.map(Store.isBusinessPlan) ?? $0.isBusiness
                    return isCodexAccount($0, business: typed ? business : account.isBusiness, email: account.email, configDir: account.configDir)
                }
                if let back { account.workspace = back.workspace; account.plan = back.plan }
                account.renamed = typed ? true : nil
                data.removedAccounts?.removeAll { $0.id == back?.id }
            } else {
                data.removedAccounts?.removeAll { $0.agent == account.agent && $0.configDir == account.configDir }
            }
            data.accounts.append(account)
        }
        save()
    }

    // MARK: Hiding and removing
    //
    // What brings a card back, for every agent: one you removed returns when you send that session a
    // new request or it asks for permission, one you hid whenever it needs you (see apply). For cloud,
    // Claude app and opencode sessions only their list says so: a new turn there counts as your new
    // request (see follow; for removed Codex cloud tasks, syncCloud).

    /// Remembers which of these are in the middle of a turn. opencode and Antigravity report every step
    /// of a turn like a new request, and the list of Codex cloud tasks only says "working", so their
    /// reports only count again once that turn has ended or the agent is closed.
    private func putAway(_ sessions: [Session]) {
        let busy = sessions.filter { s in
            // What the agent said, also if you marked the card finished yourself.
            [.working, .needsYou].contains(s.dismissed?.was ?? s.status) && ([.opencode, .agy].contains(s.agent) || (s.agent == .codex && s.runsIn == .cloud))
        }
        data.putAwayMidTurn = (data.putAwayMidTurn ?? []).filter { old in !busy.contains { $0.id == old.id } }
            + busy.map { .init(id: $0.id, agent: $0.agent, pid: $0.pid) }
    }
    private func isPutAwayMidTurn(_ id: Session.ID) -> Bool { data.putAwayMidTurn?.contains { $0.id == id } == true }
    private func turnEnded(_ id: Session.ID) { data.putAwayMidTurn?.removeAll { $0.id == id } }

    /// Whether this event is you sending the session something new.
    private func isNewRequest(_ event: HookEvent, session id: Session.ID) -> Bool {
        ["UserPromptSubmit", "PreInvocation"].contains(event.event) && !isPutAwayMidTurn(id)
    }

    /// Hiding only takes it off the lists. Showing it again also shows its project.
    func setHidden(_ session: Session, _ hidden: Bool) {
        guard let i = data.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        if hidden { putAway([data.sessions[i]]); dismiss(&data.sessions[i]) } else { showProject(of: data.sessions[i]) }
        data.sessions[i].hidden = hidden ? true : nil
        data.sessions[i].keepShown = hidden ? nil : true
        save()
    }

    /// Notes what the Claude app or the cloud said when you dismissed a card (see Session.dismissed).
    /// A second dismissal (✓ then hide) keeps what they said before the first.
    private func dismiss(_ s: inout Session) {
        s.dismissed = s.dismissed ?? .init(was: s.status, report: s.lastReport)
    }

    func setHidden(_ project: Project, _ hidden: Bool) {
        guard let i = data.projects.firstIndex(where: { $0.id == project.id }) else { return }
        if hidden { putAway(data.sessions.filter { $0.projectID == project.id }) }
        data.projects[i].hidden = hidden ? true : nil
        save()
    }

    /// The popover's "Clear": hides every stopped session.
    func hideStopped() {
        for i in data.sessions.indices where data.sessions[i].status == .stopped { dismiss(&data.sessions[i]); data.sessions[i].hidden = true }
        save()
    }

    /// Removed for good: the Claude app's and the cloud's lists still have it, so its id is kept
    /// (the newest 2000) and they don't add it again (see wasRemoved).
    func remove(_ session: Session) {
        putAway([session])
        data.sessions.removeAll { $0.id == session.id }
        rememberRemoved(allIDs(of: session))
        save()
    }
    func wasRemoved(_ id: String) -> Bool { data.removedSessions?.contains(id) == true }
    private func rememberRemoved(_ ids: [String]) {
        data.removedSessions = Array(((data.removedSessions ?? []) + ids).suffix(2000))
    }
    /// The other names it goes by, so it doesn't return under one: its Remote Control copy in the cloud,
    /// the Claude app's record, and for a Claude project's grey card every cloud session it stands for.
    private func allIDs(of session: Session) -> [String] {
        var ids = [session.id]
        if let bridge = session.bridgeID { ids += ["cse_" + bridge, "session_" + bridge] }
        if let record = session.appRecordID { ids.append(record) }
        if session.status == .untracked { ids += ClaudeApp.projectSpaces().filter { $0.name == session.folder }.map(\.id) }
        return ids
    }
    /// Its usage card stays away until you add the account again (Add Account).
    func remove(_ account: Account) {
        data.accounts.removeAll { $0.id == account.id }
        data.removedAccounts = (data.removedAccounts ?? []) + [account]
        // A second login isn't asked anything once you removed it (see claudeHomes and codexHomesInUse), so nothing follows its cloud sessions.
        if account.agent == .claude && account.configDir != Paths.claude || isRemovedCodex(account.configDir) {
            for i in data.sessions.indices where data.sessions[i].accountID == account.id && data.sessions[i].runsIn == .cloud {
                changeStatus(at: i, .stopped, notify: false)
            }
            forgetClaudeProblems(account.configDir)
            claudeSignInEnds[account.configDir] = nil
            signInNeeded.remove(account.configDir)
        }
        save()
    }

    /// Its sessions are remembered as removed too, or the next sync would add them, and the project, back.
    func remove(_ project: Project) {
        let removed = data.sessions.filter { $0.projectID == project.id }
        putAway(removed)
        rememberRemoved(removed.flatMap(allIDs))
        data.projects.removeAll { $0.id == project.id }
        data.sessions.removeAll { $0.projectID == project.id }
        save()
    }

    /// A session you track by hand. Its status only changes when you change it.
    func addManualSession(title: String, agent: AgentKind, projectID: UUID?, machine: String, folder: String,
                          status: SessionStatus, note: String) {
        var s = Session(id: "manual-" + UUID().uuidString, agent: agent, machine: machine.isEmpty ? machineName : machine,
                        folder: folder, title: title.isEmpty ? (folder as NSString).lastPathComponent : title)
        s.projectID = projectID ?? (folder.isEmpty ? nil : projectFor(folder: folder).id)
        s.status = status
        s.note = note
        s.manual = true
        data.sessions.append(s)
        showProject(of: s)
        save()
    }

    func setStatus(_ session: Session, _ status: SessionStatus) {
        guard let i = data.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        dismiss(&data.sessions[i])
        changeStatus(at: i, status, notify: false)   // you did it yourself, so no pop-up
        data.sessions[i].lastActivity = Date()
        save()
    }

    @discardableResult
    func newProject(named name: String, folder: String? = nil) -> Project {
        var project = Project(name: name, folders: folder.map { [$0] } ?? [])
        project.ownsFolder = folder == nil ? nil : true
        update(project)
        return project
    }

    /// Answers a permission prompt that a hook is waiting on (see HookCLI.waitForDecision).
    func answer(_ session: Session, allow: Bool) {
        guard let id = session.pendingDecisionID, UUID(uuidString: id) != nil,
              let i = data.sessions.firstIndex(where: { $0.id == session.id }), data.sessions[i].status == .needsYou,
              data.sessions[i].requests?.first == session.requests?.first else { return }
        do {
            try FileManager.default.createDirectory(at: Paths.decisions, withIntermediateDirectories: true)
            try (allow ? "allow" : "deny").write(to: Paths.decisions.appendingPathComponent(id), atomically: true, encoding: .utf8)
        } catch { return }
        // The agent goes on either way: told no, it does something else.
        data.sessions[i].requests?.removeFirst()
        if data.sessions[i].requests?.isEmpty != false { changeStatus(at: i, .working) }
        save()
    }

    // MARK: Timer

    private func everySecond() {
        tick += 1
        processEvents()
        if tick % 5 == 0 { markDeadSessions() }
        if tick % 3 == 0 { syncOpenCode() }
        if tick % 5 == 0 { syncClaudeApp(); nameClaudeSessions() }
        if tick % 3600 == 0 { checkSignInEnds(); if Store.setupDone { askForNotifications() }; remindAboutStopped() }
        if tick % 60 == 5 { settleOldClaudeAppCards() }
        if tick % 60 == 0 { syncClaudeProjects(); checkLimitAlerts() }
        if tick % 10 == 0 { expireSnoozes(); forgetHiddenAlerts() }
        if signingIn != nil, tick % 2 == 0 { finishSignIn() }
        if tick % 60 == 0 { followClaudeLogins(); refreshCodexUsage(); refreshCodexSessions(); readClaudeCachedUsage(); fetchLiveClaudeUsage(); fetchLiveCodexUsage(); fetchCloudSessions(); Updater.shared.check() }
    }

    /// A session whose agent process is gone is Stopped. Nothing is ever changed just because
    /// time passed: long-running agents stay Working until a real signal says otherwise.
    func markDeadSessions() {
        var changed = false
        for i in data.sessions.indices where data.sessions[i].status != .stopped {
            // You answered where the agent runs, so it ended the helper that waited: Allow and Deny can't reach it anymore.
            for (r, request) in (data.sessions[i].requests ?? []).enumerated() where request.decisionID != nil && request.helperPid != nil {
                guard !Store.isRunning(request.helperPid, lastHeardFrom: data.sessions[i].statusSince) else { continue }
                data.sessions[i].requests?[r].decisionID = nil
                changed = true
            }
            // The Claude app itself says this one waits for you, also after you quit it in the middle of a turn.
            if data.sessions[i].runsIn == .claudeApp, data.sessions[i].waitsInApp { continue }
            guard let pid = data.sessions[i].pid else { continue }
            if !Store.isRunning(pid, lastHeardFrom: data.sessions[i].lastActivity) {
                changeStatus(at: i, .stopped)
                changed = true
            }
        }
        for old in data.putAwayMidTurn ?? [] where old.pid != nil && !Store.isRunning(old.pid, lastHeardFrom: old.at) {
            turnEnded(old.id)
            changed = true
        }
        if changed { save() }
    }

    /// Is the agent's process still there? macOS hands a finished process's number to a new one
    /// sooner or later, so a process that started after we last heard from the agent is someone else.
    nonisolated static func isRunning(_ pid: Int32?, lastHeardFrom: Date? = nil) -> Bool {
        guard let pid, kill(pid, 0) == 0 || errno != ESRCH else { return false }
        if let lastHeardFrom, let started = processStart(pid), started > lastHeardFrom.addingTimeInterval(5) { return false }
        return true
    }

    /// When a process started, or nil if macOS won't say.
    nonisolated static func processStart(_ pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    // MARK: opencode (read from its database, see OpenCode.swift)

    func syncOpenCode() {
        guard FileManager.default.fileExists(atPath: OpenCode.database) else { return }   // no opencode here
        guard let rows = OpenCode.recentSessions() else { return }   // busy or being rebuilt: says nothing about the sessions
        var changed = false
        // A session opencode no longer lists (deleted, or older than a day) is stopped.
        let listed = Set(rows.map(\.id))
        for i in data.sessions.indices where data.sessions[i].agent == .opencode && data.sessions[i].status != .stopped
            && data.sessions[i].manual != true && !listed.contains(data.sessions[i].id) {
            changeStatus(at: i, .stopped)
            changed = true
        }
        guard !rows.isEmpty else { if changed { save() }; return }
        let running = OpenCode.isRunning()
        if !running, data.putAwayMidTurn?.contains(where: { $0.agent == .opencode }) == true {
            data.putAwayMidTurn?.removeAll { $0.agent == .opencode }
            changed = true
        }
        let account = accountFor(agent: .opencode, configDir: OpenCode.configDir)
        for row in rows {
            var status = OpenCode.status(of: row, opencodeRunning: running)
            let lastActivity = row.updated ?? row.created
            if let card = data.sessions.first(where: { $0.id == row.id }) {
                // Its database can't tell "waiting for permission" from busy, or an error from finished; the plugin can. Keep that.
                if card.status == .needsYou, status == .working || (status == .finished && card.endedOnError == true) { status = .needsYou }
                // Closed in the middle of a turn, a session stays "busy" there forever. (data.json keeps whole seconds.)
                if card.status == .stopped, status == .working, lastActivity < card.statusSince + 2 { status = .stopped }
                // The plugin said a new turn began, and the database hasn't got it yet.
                if card.status == .working, running, !row.archived, max(lastActivity, row.idle ?? lastActivity) < card.statusSince { status = .working }
            }
            if let i = data.sessions.firstIndex(where: { $0.id == row.id }) {
                var s = data.sessions[i]
                // opencode names a session after your first message; before that it's "New session - <date>".
                if s.renamed != true, !row.title.isEmpty, !row.title.hasPrefix("New session") { s.title = row.title }
                follow(&s, status: status, report: "", lastActivity: lastActivity)
                guard s != data.sessions[i] else { continue }
                data.sessions[i] = s
            } else {
                // Don't add old, finished sessions on first sight; only ones you're actually using.
                guard status != .stopped, !wasRemoved(row.id) else { continue }
                var s = Session(id: row.id, agent: .opencode, accountID: account.id, machine: machineName,
                                folder: row.directory, title: row.title.isEmpty ? (row.directory as NSString).lastPathComponent : row.title,
                                started: row.created)
                s.projectID = projectFor(folder: row.directory).id
                s.lastActivity = lastActivity
                setStatus(&s, status, at: lastActivity)
                data.sessions.append(s)
                showProject(of: s)
            }
            changed = true
        }
        if changed { save() }
    }

    // MARK: Claude desktop app: Code tab (incl. SSH) and Cowork sessions (see ClaudeApp.swift)

    /// Adds each new Claude app project as an AgentSignal project, with one grey "Untracked"
    /// Claude session for it (see ClaudeApp.projectSpaces). The app keeps every project it ever
    /// made, so the first time only the newest few are added.
    func syncClaudeProjects() {
        let spaces = ClaudeApp.projectSpaces()
        guard !spaces.isEmpty else { return }
        let homes = claudeHomesByOrganization()
        let known = data.knownClaudeProjects.map(Set.init) ?? Set(spaces.dropLast(5).map(\.id))
        for space in spaces where !known.contains(space.id) {
            var project = projectNamed(space.name) ?? Project(name: space.name)
            project.claudeProject = true
            project.hidden = nil
            update(project)
            guard !data.sessions.contains(where: { $0.id == space.id }), !wasRemoved(space.id) else { continue }
            // Opening a project again in the app adds a new entry for it: that's its only sign of
            // activity, so the project's existing card moves up instead of a second card appearing.
            if let i = data.sessions.firstIndex(where: { $0.projectID == project.id && $0.status == .untracked }) {
                data.sessions[i].id = space.id   // Open goes to the newest one
                data.sessions[i].lastActivity = Date()
                data.sessions[i].hidden = nil
                save()
                continue
            }
            let claudes = data.accounts.filter { $0.agent == .claude }
            let account = claudes.first { $0.configDir == homes[space.organization] } ?? claudes.first
            var s = Session(id: space.id, agent: .claude, accountID: account?.id,
                            machine: "Cloud", folder: space.name, title: space.name, runsIn: .cloud, started: Date())
            s.projectID = project.id
            s.status = .untracked
            data.sessions.append(s)
            save()
        }
        if data.knownClaudeProjects != spaces.map(\.id) { data.knownClaudeProjects = spaces.map(\.id); save() }
        // Earlier versions made a second card when a project was opened again: keep only the newest.
        var seen = Set<UUID>()
        let before = data.sessions.count
        data.sessions = data.sessions.sorted { $0.lastActivity > $1.lastActivity }.filter {
            $0.status != .untracked || $0.projectID.map { seen.insert($0).inserted } ?? true
        }
        // Each entry is one cloud session (a project thread, for example) that was given this folder.
        // The Mac holds no name or status for any of them, so the one grey card says how many it stands for.
        // What the Mac does see is each command they run here (see ClaudeApp.cloudCommandTimes).
        var noted = false
        let commands = ClaudeApp.cloudCommandTimes()
        for i in data.sessions.indices where data.sessions[i].status == .untracked {
            let mine = spaces.filter { $0.name == data.sessions[i].folder }
            guard !mine.isEmpty else { continue }
            // Every one of them has its own card now (see fetchProjectThreads): the grey card isn't needed.
            if mine.allSatisfy({ space in data.sessions.contains { $0.status != .untracked && ($0.id == space.id || $0.bridgeID == ClaudeApp.bridgeTail(space.id)) } }) {
                if data.sessions[i].hidden != true { data.sessions[i].hidden = true; noted = true }
                continue
            }
            let last = mine.compactMap { commands[ClaudeApp.bridgeTail($0.id).lowercased()] }.max()
            let note = (mine.count == 1 ? "1 cloud session uses" : "\(mine.count) cloud sessions use") + " this folder"
                + (last == nil ? ". No names or status on this Mac" : " · last ran a command here")
            if data.sessions[i].lastReport != note { data.sessions[i].lastReport = note; noted = true }
            if let last, last != data.sessions[i].lastCommand {
                data.sessions[i].lastCommand = last
                // A new command is the one sign of life: the card moves up and comes back if hidden.
                if last > data.sessions[i].lastActivity { data.sessions[i].lastActivity = last; data.sessions[i].hidden = nil }
                noted = true
            }
        }
        if data.sessions.count != before || noted { save() }
    }

    /// One Claude Code session can show up under three ids: its own (from hooks), the Claude app's
    /// record (local_…) and its Remote Control copy in the cloud list. Keep one card: the first.
    /// The same files also fix a few things hooks can't tell us (see below).
    func mergeDuplicates() {
        var changed = false
        let running = claudeCodeRunning()
        for r in running {
            guard data.sessions.contains(where: { $0.id == r.sessionId }) else { continue }
            if let host = r.hostSessionId, host != r.sessionId { changed = replace(host, with: r.sessionId) || changed }
            let i = data.sessions.firstIndex { $0.id == r.sessionId }!
            let before = data.sessions[i]
            if let bridge = r.bridgeSessionId.map(ClaudeApp.bridgeTail) { data.sessions[i].bridgeID = bridge }

            // Sent to the background: the work goes on in the job's own session, so this card is a leftover.
            if let job = r.parkedJobId, data.sessions.contains(where: { $0.id.hasPrefix(job) && $0.id != r.sessionId }) {
                if data.sessions[i].status != .stopped { changeStatus(at: i, .stopped, notify: false) }
                data.sessions[i].hidden = true
            }
            // Pressing Esc, during a turn or on a permission prompt, sends no hook event, so the card stayed
            // as it was. Claude Code itself says it is idle again. A turn that ended on an error is idle
            // too, but still needs you; a session you just opened is idle, but still Starting.
            let s = data.sessions[i]
            let couldBeStuck = s.status == .working || (s.status == .needsYou && s.requests != nil && s.endedOnError != true) || (s.status == .starting && s.didWork == true)
            let saidAt = Date(timeIntervalSince1970: (r.statusUpdatedAt ?? 0) / 1000)
            if couldBeStuck, r.status == "idle", saidAt > s.statusSince {
                // No pop-up when you were there (a permission prompt), or for an Esc from while AgentSignal was closed.
                changeStatus(at: i, .finished, notify: s.status == .working && Date().timeIntervalSince(saidAt) < 60, at: saidAt)
            }
            // Allowing a command sends no event either: only its end does. Claude Code says it is busy again.
            if s.status == .needsYou, s.requests != nil, s.endedOnError != true, r.status == "busy",
               let seen = busyWhenAsked[s.id], seen.asked == s.statusSince, saidAt > seen.busy {
                changeStatus(at: i, .working, at: saidAt)
            }
            // Claude Code's own name for the session ("LucidLink release tests") beats the folder name.
            if let name = r.name, r.nameSource != nil, r.nameSource != "derived", !ClaudeApp.isPlaceholder(name),
               data.sessions[i].renamed != true,
               data.sessions[i].title == (data.sessions[i].folder as NSString).lastPathComponent || data.sessions[i].guessedTitle == true {
                data.sessions[i].title = name
                data.sessions[i].guessedTitle = nil
            }
            if data.sessions[i] != before { changed = true }
        }
        for s in data.sessions where s.agent == .claude && s.status == .needsYou && busyWhenAsked[s.id]?.asked != s.statusSince {
            let saidAt = running.first { $0.sessionId == s.id }?.statusUpdatedAt ?? 0
            busyWhenAsked[s.id] = (s.statusSince, max(s.statusSince, Date(timeIntervalSince1970: saidAt / 1000)))
        }
        // A process runs one session at a time: an older card with the same live process was left
        // behind by /clear or /resume.
        for r in running {
            guard let pid = r.pid else { continue }
            // Right after /clear the file still names the old session for a moment: the newest one is the one that runs.
            // The file cuts its time to whole milliseconds, so it gets one extra.
            let current = max(data.sessions.first { $0.id == r.sessionId }?.lastActivity ?? .distantPast, Date(timeIntervalSince1970: ((r.statusUpdatedAt ?? 0) + 1) / 1000))
            for i in data.sessions.indices where data.sessions[i].pid == pid && data.sessions[i].id != r.sessionId
                && data.sessions[i].agent == .claude && data.sessions[i].status != .stopped
                && data.sessions[i].lastActivity < current {
                changeStatus(at: i, .stopped, notify: false)
                changed = true
            }
        }
        // The cloud's copy of a session that runs here goes; the card here keeps it if you hid it.
        for local in data.sessions where local.bridgeID != nil {
            for copy in data.sessions where copy.runsIn == .cloud && copy.bridgeID == nil && ClaudeApp.bridgeTail(copy.id) == local.bridgeID {
                changed = replace(copy.id, with: local.id) || changed
            }
        }
        if changed { save() }
    }

    /// For each waiting session: when it asked, and what Claude Code's file said then. Only a later "busy" is your answer.
    private var busyWhenAsked: [Session.ID: (asked: Date, busy: Date)] = [:]

    private func claudeCodeRunning() -> [ClaudeApp.Running] {
        ClaudeApp.running(configDirs: Set([Paths.home + "/.claude"] + data.accounts.filter { $0.agent == .claude }.map(\.configDir)))
    }

    /// When each transcript was last read for a name, so a file is read again only after it changed.
    private var titleRead: [String: String] = [:]
    private var bigTranscriptRead: [String: Date] = [:]

    /// A Claude Code session started in a terminal is first titled after its folder, so several in
    /// one folder all read the same. Claude Code names each session itself and keeps that name in
    /// the session's transcript: use it. A session it hasn't named yet gets your first request.
    /// A name you gave the card, or the Claude app's own title, is never replaced.
    func nameClaudeSessions() {
        var changed = false
        for i in data.sessions.indices where data.sessions[i].agent == .claude && data.sessions[i].manual != true {
            let s = data.sessions[i]
            guard let path = s.transcriptPath,
                  let file = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = file[.modificationDate] as? Date, let size = file[.size] as? Int else { continue }
            let state = "\(modified.timeIntervalSince1970) \(s.cloudTitle ?? "")"
            guard titleRead[path] != state else { continue }
            // Reading a big one takes a moment, and it changes all the time while the agent works: once a minute is enough.
            if size > 5_000_000, let last = bigTranscriptRead[path], Date().timeIntervalSince(last) < 60 { continue }
            bigTranscriptRead[path] = Date()
            titleRead[path] = state
            // Hook events bring each new request; a session from before that gets its latest from the transcript.
            if s.lastAsk == nil, let ask = ClaudeApp.transcriptLastAsk(path: path) {
                data.sessions[i].lastAsk = ask
                changed = true
            }
            if s.threadID == nil, s.runsIn == .claudeApp {
                data.sessions[i].threadID = ClaudeApp.threadID(transcriptHead: ClaudeApp.transcriptHead(path: path))
                if data.sessions[i].threadID != nil { changed = true }
            }
            guard s.renamed != true else { continue }
            // A Claude project thread that renamed itself: that is its name, whatever the app first called it.
            let thread = s.runsIn == .claudeApp ? ClaudeApp.threadNames(path: path) : (renamed: nil, firstTask: nil)
            if let name = thread.renamed {
                if name != s.title || s.guessedTitle != nil { data.sessions[i].title = name; data.sessions[i].guessedTitle = nil; changed = true }
                continue
            }
            let unnamed = s.title == Store.defaultTitle(folder: s.folder, agent: .claude)
            // A title that is word for word one of AgentSignal's own guesses is a guess, even if the
            // note saying so was lost (an older AgentSignal that ran in between doesn't keep it).
            var guessed = s.guessedTitle == true
            if !guessed, !unnamed {
                let head = ClaudeApp.transcriptHead(path: path)
                let ours = [ClaudeApp.transcriptTitle(path: path, kinds: ClaudeApp.claudesTitle), thread.firstTask, s.cloudTitle,
                            ClaudeApp.firstAsk(transcriptHead: head), ClaudeApp.firstAsk(transcriptHead: head, noteFirst: false)]
                guessed = ours.contains(s.title)
            }
            guard unnamed || guessed else { continue }
            // Best first: the name you typed with /rename, Claude Code's own name (it keeps that one
            // up to date), its title online (see Session.cloudTitle), the heading of a thread's
            // first task list, the first request.
            let title = ClaudeApp.transcriptTitle(path: path, kinds: ClaudeApp.yourTitle)
                ?? ClaudeApp.transcriptTitle(path: path, kinds: ClaudeApp.claudesTitle)
                ?? s.cloudTitle.flatMap { ClaudeApp.isPlaceholder($0) ? nil : $0 }
                ?? thread.firstTask
                ?? ClaudeApp.firstAsk(transcriptHead: ClaudeApp.transcriptHead(path: path))
            guard !title.isEmpty, title != s.title else { continue }
            data.sessions[i].title = title
            data.sessions[i].guessedTitle = true
            changed = true
        }
        if changed { save() }
    }

    /// Sessions that ended before anything was asked are hidden as they stop (see setStatus). Claude
    /// Code cards from before that rule are recognised by their transcript: Claude Code only writes
    /// one once you ask something. Done once, so a card you bring back stays.
    func hideOldEmptySessions() {
        let key = "hidEmptyClaudeSessions"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        for i in data.sessions.indices where data.sessions[i].agent == .claude && data.sessions[i].status == .stopped
            && data.sessions[i].didWork == nil && data.sessions[i].manual != true {
            let s = data.sessions[i]
            guard let path = s.transcriptPath, !FileManager.default.fileExists(atPath: path),
                  s.lastActivity.timeIntervalSince(s.started) < 300 else { continue }
            data.sessions[i].hidden = true
        }
        save()
    }

    // MARK: Stopped sessions that have been lying around

    static let stoppedReminderAfter: TimeInterval = 2 * 24 * 3600

    /// Shown sessions that stopped two or more days ago.
    var longStopped: [Session] {
        sessions.filter { $0.status == .stopped && Date().timeIntervalSince($0.statusSince) >= Store.stoppedReminderAfter }
    }

    /// The reminder's Show button: those sessions get a bold outline in the lists, and the lists
    /// turn to Stopped (the views watch showStoppedRequest). Nothing is hidden.
    func showLongStopped() {
        markedStopped = Set(longStopped.map(\.id))
        showStoppedRequest += 1
    }
    /// The session whose pop-up you clicked, until the popover has turned to it.
    var sessionToShow: Session.ID?

    /// The sessions outlined right now. Not saved: it lasts until you hide them or close the popover.
    var markedStopped: Set<Session.ID> = []
    var showStoppedRequest = 0

    /// The reminder's Hide button: hides just those. Nothing is hidden without it.
    func hideLongStopped() {
        let ids = Set(longStopped.map(\.id))
        for i in data.sessions.indices where ids.contains(data.sessions[i].id) { dismiss(&data.sessions[i]); data.sessions[i].hidden = true }
        markedStopped = []
        attentionVersion += 1
        save()
    }

    /// Demo screenshots only (see Demo.decorate): the session whose details open with the popover,
    /// and the project a dragged card is shown landing before.
    var demoDetail: Session.ID?
    var demoDrop: UUID?

    /// The store of the running app, so a pop-up's buttons can reach it.
    static weak var current: Store?

    /// One pop-up when sessions pass the two days, and again only when another one does.
    func remindAboutStopped() {
        let old = longStopped
        guard let newest = old.map(\.statusSince).max() else { return }
        let stamp = Int(newest.timeIntervalSince1970)
        guard UserDefaults.standard.integer(forKey: "stoppedReminder") < stamp else { return }
        UserDefaults.standard.set(stamp, forKey: "stoppedReminder")
        post(title: old.count == 1 ? "1 session has been stopped for 2 days" : "\(old.count) sessions have been stopped for 2 days",
             body: "Show them outlines them in AgentSignal. Hide them takes them off the list.", id: "stopped-reminder",
             category: Store.stoppedCategory)
    }

    /// Drops a card that another one stands in for. A card you hid stays hidden as the other one:
    /// with no card yet under the new id it just takes that id, otherwise the hiding is copied over, and
    /// so are the name and note you gave it.
    private func replace(_ oldID: String, with newID: String) -> Bool {
        guard let old = data.sessions.firstIndex(where: { $0.id == oldID }) else { return false }
        if let new = data.sessions.firstIndex(where: { $0.id == newID }) {
            if data.sessions[old].hidden == true, data.sessions[new].hidden != true {
                dismiss(&data.sessions[new])
                data.sessions[new].hidden = true
            }
            if data.sessions[old].renamed == true, data.sessions[new].renamed != true {
                data.sessions[new].title = data.sessions[old].title
                data.sessions[new].renamed = true
            }
            if data.sessions[new].note.isEmpty { data.sessions[new].note = data.sessions[old].note }
            data.sessions.remove(at: old)
        } else {
            data.sessions[old].id = newID
        }
        return true
    }

    func syncClaudeApp() {
        mergeDuplicates()
        let found = ClaudeApp.recentSessions()
        guard !found.isEmpty else { return }
        let account = accountFor(agent: .claude, configDir: Paths.claude)
        let homes = claudeHomesByOrganization()
        var changed = false
        let idleSince = Dictionary(claudeCodeRunning().filter { $0.status == "idle" }.map { ($0.sessionId, ($0.statusUpdatedAt ?? 0) / 1000) }) { a, _ in a }
        for var f in found {
            // Read once before the app knew the Claude Code id: that early card goes, this one stays.
            if f.recordID != f.id, !f.recordID.isEmpty { changed = replace(f.recordID, with: f.id) || changed }
            // The app can also give the same session a new Claude Code id: still one card.
            for old in data.sessions where old.id != f.id && old.appRecordID == f.recordID { changed = replace(old.id, with: f.id) || changed }
            // Pressing Esc leaves no note in the app's record, but Claude Code itself says it is idle.
            if f.status == .working, let idle = idleSince[f.id], idle > f.lastActivity.timeIntervalSince1970 { f.status = .finished }
            let machine = f.sshHost ?? machineName
            // The app can be signed in to another account than ~/.claude.
            let known = homes[f.organization].map { accountFor(agent: .claude, configDir: $0) }
            if let i = data.sessions.firstIndex(where: { $0.id == f.id }) {
                var s = data.sessions[i]
                let before = s
                if let known, s.runsIn == .claudeApp, s.pickedAccount != true { s.accountID = known.id }
                // The app's title beats the folder name and our guess, and so does a new one it gets later; our guess beats the folder name.
                let unnamed = s.title == Store.defaultTitle(folder: s.folder, agent: .claude) || (f.cowork && s.title == "Cowork")
                let newTitle = s.appTitle != nil && s.appTitle != f.title
                if !f.title.isEmpty {
                    if s.renamed != true, unnamed || newTitle || s.guessedTitle == true { s.title = f.title; s.guessedTitle = nil }
                    s.appTitle = f.title
                }
                // Only on a card still named after its folder: nameClaudeSessions may know a better guess.
                else if !f.firstAsk.isEmpty, s.renamed != true, unnamed { s.title = f.firstAsk; s.guessedTitle = true }
                s.machine = machine
                // With hooks, the latest event says where it runs: you may have gone on in a terminal.
                if s.pid == nil || s.runsIn == .other { s.runsIn = .claudeApp }
                s.appRecordID = f.recordID
                // The note from before your latest request is about an older turn.
                let isOldNote = f.noteID != nil && f.noteID == s.oldNoteID
                s.noteID = f.noteID
                if s.pid == nil {
                    if f.lastActivity > s.lastActivity || s.status != f.status {
                        follow(&s, status: f.status, report: f.report, lastActivity: f.lastActivity, since: f.archived)
                    }
                } else if hooksLeaveItToTheApp(s, f, isOldNote: isOldNote) {
                    follow(&s, status: f.status, report: f.report, lastActivity: f.lastActivity, since: f.archived)
                }
                if !f.cowork { s.lastReport = f.report.isEmpty || isOldNote ? nil : f.report }
                if s != before { data.sessions[i] = s; changed = true }
            } else {
                // Like opencode: don't add old, finished sessions on first sight.
                guard f.status != .stopped, !wasRemoved(f.id), !wasRemoved(f.recordID) else { continue }
                let fallback = f.cowork ? "Cowork" : (f.folder as NSString).lastPathComponent
                var s = Session(id: f.id, agent: .claude, accountID: (known ?? account).id, machine: machine, folder: f.folder,
                                title: !f.title.isEmpty ? f.title : !f.firstAsk.isEmpty ? f.firstAsk : fallback, runsIn: .claudeApp, started: f.created)
                if f.title.isEmpty, !f.firstAsk.isEmpty { s.guessedTitle = true }
                if !f.title.isEmpty { s.appTitle = f.title }
                if !f.report.isEmpty { s.lastReport = f.report }
                s.noteID = f.noteID
                s.appRecordID = f.recordID
                s.projectID = projectFor(folder: f.folder).id
                s.lastActivity = f.lastActivity
                setStatus(&s, f.status, at: f.archived ?? f.lastActivity)
                data.sessions.append(s)
                showProject(of: s)
                changed = true
            }
        }
        // Remote Control starts a new Claude Code session each time it connects, so one folder
        // collects many cards. Keep only the newest per folder; the older ones are hidden.
        // One whose process is still running is a second session there, not an old one: it stays.
        // A Claude project's threads are separate pieces of work, not reconnects: each keeps its card.
        let remote = found.filter { $0.remoteControl && !$0.projectThread }
        for f in remote {
            // Only one with a card in the list stands in for it.
            let newer = remote.first { other in
                other.folder == f.folder && other.lastActivity > f.lastActivity && data.sessions.contains { $0.id == other.id && $0.hidden != true }
            }
            // Left in the middle of a turn, an old one still says working: after 10 quiet minutes it is an old one all the same.
            let active = f.status == .working && Date().timeIntervalSince(f.lastActivity) < 600
            guard let newer, !active, let i = data.sessions.firstIndex(where: { $0.id == f.id }), data.sessions[i].hidden != true,
                  data.sessions[i].keepShown != true, data.sessions[i].status != .needsYou,
                  !Store.isRunning(data.sessions[i].pid, lastHeardFrom: data.sessions[i].lastActivity) else { continue }
            data.sessions[i].hidden = true
            // A name you gave it goes on with the newer one.
            if data.sessions[i].renamed == true, let n = data.sessions.firstIndex(where: { $0.id == newer.id }), data.sessions[n].renamed != true {
                data.sessions[n].title = data.sessions[i].title
                data.sessions[n].renamed = true
            }
            changed = true
        }
        if changed { save() }
    }

    /// Sessions running on this Mac send hook events, which are more exact than the app's record. But once a turn is
    /// over, only the record knows that it ended with a question to you, or that you quit the app in the middle of it.
    private func hooksLeaveItToTheApp(_ s: Session, _ f: ClaudeApp.Found, isOldNote: Bool) -> Bool {
        if s.waitsInApp { return f.status != .working }
        guard f.status == .needsYou else { return false }
        return f.noteID == nil ? s.status == .stopped : !isOldNote && [.finished, .stopped].contains(s.status)
    }

    /// syncClaudeApp only reads records from the last day. A card from before that (the Mac was off), or
    /// whose session was deleted in the app, would keep its last status forever: look those up once more.
    func settleOldClaudeAppCards() {
        let recent = Set(ClaudeApp.recentSessions().map(\.id))
        let recentRecords = ClaudeApp.recentRecordIDs()   // also those the app is writing right now, which can't be read
        let left = data.sessions.indices.filter { i in
            let s = data.sessions[i]
            return s.agent == .claude && s.runsIn == .claudeApp && s.pid == nil && s.manual != true
                && [.starting, .working, .needsYou, .finished].contains(s.status) && !recent.contains(s.id)
                && s.appRecordID.map(recentRecords.contains) != true
        }
        guard !left.isEmpty else { return }
        let records = Dictionary(ClaudeApp.recentSessions(hours: 90 * 24).map { ($0.id, $0) }) { a, _ in a }
        for i in left {
            let record = records[data.sessions[i].id]
            var status = record?.status ?? .stopped
            // Still waiting for you after a day is true, not stale, unless you marked it finished yourself.
            if status == .needsYou {
                if data.sessions[i].status == .needsYou { continue }
                if data.sessions[i].dismissed != nil { status = .stopped }
            }
            changeStatus(at: i, status, notify: false, at: record?.lastActivity ?? data.sessions[i].lastActivity)
        }
        save()
    }

    // MARK: Cloud sessions: Claude Code on the web and Codex cloud tasks (see Online.swift)

    /// Live Codex limits from Codex's own app server (see Online.swift). On unless turned off in Settings.
    func fetchLiveCodexUsage(now: Bool = false) {
        guard Store.setupDone, UserDefaults.standard.object(forKey: "liveCodexUsage") as? Bool ?? true else { return }
        for home in codexHomesInUse {
            Online.fetchCodexLimits(home: home, now: now) { [weak self] in self?.codexNeedsNode = $0 } done: { [weak self] windows, plan in
                guard let self, !windows.isEmpty, !plan.isEmpty else { return }
                let account = self.accountFor(agent: .codex, configDir: home, workspace: "plan:" + plan)
                guard let i = self.data.accounts.firstIndex(where: { $0.id == account.id }) else { return }
                self.setCodexPlan("plan:" + plan, at: i)
                self.setUsage(windows, for: account.id)
            }
        }
    }

    /// Asks for the cloud session lists (each at most every 2 minutes). On unless turned off in Settings.
    func fetchCloudSessions(now: Bool = false) {
        guard Store.setupDone, UserDefaults.standard.object(forKey: "cloudSessions") as? Bool ?? true else {
            if !cloudPaused.isEmpty { cloudPaused = [] }
            return
        }
        for home in claudeHomes {
            Online.fetchClaudeCloudSessions(home: home, now: now, paused: { cloudPaused.insert(home); renewForCloudCards(.claude, home: home) }) { [weak self] sessions in
                guard let self else { return }
                if self.cloudPaused.contains(home) { self.cloudPaused.remove(home) }
                self.syncCloud(sessions, agent: .claude, home: home)
            }
        }
        fetchProjectThreads(now: now)
        fetchClaudeProjects(now: now)
        for home in codexHomesInUse {
            let done: @MainActor ([Online.CloudSession]?, Bool) -> Void = { [weak self] tasks, signInNeeded in
                guard let self else { return }
                if signInNeeded, !self.signInNeeded.contains(home) { self.signInNeeded.insert(home) }
                else if !signInNeeded, tasks != nil {
                    if self.signInNeeded.contains(home) { self.signInNeeded.remove(home) }
                    if self.cloudPaused.contains(home) { self.cloudPaused.remove(home) }
                    self.forgetHidden("login \(home)")   // also when AgentSignal was closed while you signed in
                }
                // One that runs on this Mac has its own card.
                let local = Set(self.data.sessions.filter { $0.runsIn != .cloud }.map(\.id))
                if let tasks { self.syncCloud(tasks.filter { !local.contains($0.id) }, agent: .codex, home: home) }
            }
            if UserDefaults.standard.bool(forKey: "codexCloudSessions") {
                let waiting = Set(data.sessions.filter { $0.runsIn == .cloud && $0.status == .needsYou }.map(\.id))
                Online.fetchCodexCloudSessions(home: home, waiting: waiting, now: now, paused: { cloudPaused.insert(home); renewForCloudCards(.codex, home: home) }, done: done)
            } else {
                Online.fetchCodexCloudTasks(home: home, now: now, done: done)   // finds nothing with Codex 0.175 and later
            }
        }
    }

    /// Ids of the Claude project threads asked for one by one (see fetchProjectThreads). The cloud
    /// list leaves them out, so dropping off that list says nothing about them.
    private var projectThreadIDs = Set<String>()
    /// Cloud sessions looked up since AgentSignal was opened.
    private var cloudSeen = Set<String>()

    /// Claude project threads: the cloud list leaves them out, so each is asked for by its id, which
    /// the Claude app keeps on this Mac with the folder it was given (see ClaudeApp.projectSpaces).
    /// Only the newest 30 and older ones still going are asked about. Stopped ones are asked about less
    /// often, unless they have since run a command on this Mac. Each gets its own card under
    /// its project, with its real title and status; the grey card stays for any that can't be asked.
    func fetchProjectThreads(now: Bool = false) {
        // The newest 30, and older ones that are still going.
        let going = Set(data.sessions.filter { ![.stopped, .untracked].contains($0.status) }.map(\.id))
        let all = ClaudeApp.projectSpaces()
        let spaces = all.dropLast(30).filter { going.contains($0.id) } + all.suffix(30)
        let folders = Dictionary(spaces.map { ($0.id, $0.name) }) { a, _ in a }
        projectThreadIDs.formUnion(folders.keys)
        // The first build with this left the grey card's note ("2 cloud sessions use this folder…") on cards it converted.
        for i in data.sessions.indices where data.sessions[i].runsIn == .cloud && data.sessions[i].status != .untracked
            && data.sessions[i].lastReport?.contains("use this folder") == true {
            data.sessions[i].lastReport = nil
        }
        let bridges = Set(data.sessions.compactMap(\.bridgeID))   // running on this Mac: it has its own card
        let commands = ClaudeApp.cloudCommandTimes()
        let ids = folders.keys.filter { !bridges.contains(ClaudeApp.bridgeTail($0)) }.sorted()
        let quiet = ids.filter { id in
            guard let card = data.sessions.first(where: { $0.id == id }) else { return false }
            let command = commands[ClaudeApp.bridgeTail(id).lowercased()] ?? .distantPast
            return card.status == .stopped && command <= card.lastActivity
        }
        // Each is asked with the login of the account the Claude app has it under.
        let homes = claudeHomesByOrganization()
        let homeOf = Dictionary(spaces.map { ($0.id, homes[$0.organization] ?? Paths.claude) }) { a, _ in a }
        for home in Set(homeOf.values) {
            let mine = ids.filter { homeOf[$0] == home }
            Online.fetchClaudeProjectThreads(home: home, ids: mine.filter { !quiet.contains($0) }, quiet: mine.filter(quiet.contains), now: now) { [weak self] deleted in
                guard let self, let i = self.data.sessions.firstIndex(where: { $0.id == deleted && $0.status != .untracked }) else { return }
                self.changeStatus(at: i, .stopped, notify: false)
                self.save()
            } done: { [weak self] thread in
                guard let self, let folder = folders[thread.id] else { return }
                self.syncProjectThread(thread, folder: folder, home: home)
            }
        }
    }

    /// Keeps a Claude project thread's title for the sessions it runs on this Mac; nameClaudeSessions puts it on their
    /// cards. A session that is itself the thread comes first, then one that the thread's cloud session started.
    private func keepThreadTitles(_ threads: [Online.CloudSession]) {
        let titles = Dictionary(threads.filter { !ClaudeApp.isPlaceholder($0.title) }.map { (ClaudeApp.bridgeTail($0.id), $0.title) }) { a, _ in a }
        for i in data.sessions.indices where data.sessions[i].runsIn == .claudeApp {
            let s = data.sessions[i]
            if let title = s.bridgeID.flatMap({ titles[$0] }) ?? s.threadID.flatMap({ titles[$0] }) { data.sessions[i].cloudTitle = title }
        }
    }

    func syncProjectThread(_ c: Online.CloudSession, folder: String, home: String = Paths.claude) {
        let claudes = data.accounts.filter { $0.agent == .claude }
        let account = claudes.first { $0.configDir == home } ?? claudes.first
        // It was found through its project, and has since been given a folder here: from now on it is followed this way.
        if !data.sessions.contains(where: { $0.id == c.id }),
           let i = data.sessions.firstIndex(where: { $0.claudeProjectID != nil && ClaudeApp.bridgeTail($0.id) == ClaudeApp.bridgeTail(c.id) }) {
            data.sessions[i].id = c.id
            data.sessions[i].claudeProjectID = nil
        }
        if let i = data.sessions.firstIndex(where: { $0.id == c.id }) {
            // The grey card carried this thread's id: it becomes the thread's own card, without the grey card's note.
            var s = data.sessions[i]
            if s.status == .untracked {
                // What it did before you hid the grey card isn't new.
                if s.hidden == true, c.lastActivity < s.lastActivity { s.dismissed = .init(was: c.status, report: c.report) }
                s.lastReport = nil
                s.lastCommand = nil
                s.lastActivity = c.lastActivity
                if s.hidden == true, s.dismissed?.was == c.status { setStatus(&s, c.status, notify: false, at: c.lastActivity) }
            }
            if let account, home != Paths.claude, s.pickedAccount != true { s.accountID = account.id }
            if !c.title.isEmpty, s.renamed != true { s.title = c.title }
            follow(&s, status: c.status, report: c.report, lastActivity: c.lastActivity)
            if !c.report.isEmpty { s.lastReport = c.report }
            data.sessions[i] = s
        } else {
            guard c.status != .stopped, !wasRemoved(c.id) else { return }
            var s = Session(id: c.id, agent: .claude, accountID: account?.id,
                            machine: "Cloud", folder: folder, title: c.title.isEmpty ? folder : c.title, runsIn: .cloud, started: c.created)
            s.projectID = (projectNamed(folder) ?? newProject(named: folder)).id
            s.lastActivity = c.lastActivity
            if !c.report.isEmpty { s.lastReport = c.report }
            setStatus(&s, c.status, at: c.lastActivity)
            data.sessions.append(s)
            if c.status == .working { showProject(of: s) }   // an older thread that only now gets its card is nothing new
        }
        cloudSeen.insert(c.id)
        save()
    }

    /// The other Claude project threads: ones that never got a folder on this Mac, so nothing here names them.
    /// They come from the list of your projects and each project's list of threads (see Online.fetchClaudeProjects).
    func fetchClaudeProjects(now: Bool = false) {
        let going = Set(data.sessions.filter { $0.status != .stopped }.compactMap(\.claudeProjectID))
        for home in claudeHomes {
            Online.fetchClaudeProjects(home: home, following: going, now: now) { [weak self] projects in
                // A project you archived or deleted is no longer listed: its threads are over.
                let ids = Set(projects.map(\.id))
                self?.stopProjectThreads(home: home) { !ids.contains($0.claudeProjectID!) }
            } threads: { [weak self] project, threads, all in
                self?.syncProject(project, threads: threads, all: all, home: home)
            }
        }
    }

    private func stopProjectThreads(home: String, where gone: (Session) -> Bool) {
        for i in data.sessions.indices where data.sessions[i].claudeProjectID != nil && data.sessions[i].status != .stopped
            && (account(data.sessions[i].accountID)?.configDir ?? home) == home && gone(data.sessions[i]) {
            changeStatus(at: i, .stopped, notify: false)
        }
        save()
    }

    /// Adds or updates the cards of one Claude project's threads. `all` says these are all of its threads.
    func syncProject(_ project: Online.ClaudeProject, threads: [Online.CloudSession], all: Bool = true, home: String = Paths.claude) {
        keepThreadTitles(threads)
        let tail = ClaudeApp.bridgeTail
        let account = accountFor(agent: .claude, configDir: home)
        let bridges = Set(data.sessions.compactMap(\.bridgeID))   // running on this Mac: it has its own card
        let withFolder = Set(projectThreadIDs.map(tail))           // asked for one by one (see fetchProjectThreads)
        for c in threads where !bridges.contains(tail(c.id)) && !withFolder.contains(tail(c.id)) {
            if let i = data.sessions.firstIndex(where: { $0.runsIn == .cloud && tail($0.id) == tail(c.id) }) {
                var s = data.sessions[i]
                s.claudeProjectID = project.id
                if !c.title.isEmpty, s.renamed != true { s.title = c.title }
                follow(&s, status: c.status, report: c.report, lastActivity: c.lastActivity)
                if !c.report.isEmpty { s.lastReport = c.report }
                data.sessions[i] = s
            } else {
                // Like the cloud list: only what was busy in the last day gets a new card.
                guard c.status != .stopped, Date().timeIntervalSince(c.lastActivity) < 24 * 3600,
                      !["cse_", "session_"].contains(where: { wasRemoved($0 + tail(c.id)) }) else { continue }
                var s = Session(id: c.id, agent: .claude, accountID: account.id, machine: c.remoteControl ? "Another computer" : "Cloud",
                                folder: project.name, title: c.title.isEmpty ? project.name : c.title, runsIn: .cloud, started: c.created)
                s.claudeProjectID = project.id
                s.projectID = projectFor(project, threads: threads).id
                s.lastActivity = c.lastActivity
                if !c.report.isEmpty { s.lastReport = c.report }
                setStatus(&s, c.status, at: c.lastActivity)
                data.sessions.append(s)
                showProject(of: s)
            }
            cloudSeen.insert(c.id)
        }
        if all {
            let ids = Set(threads.map { tail($0.id) })
            stopProjectThreads(home: home) { $0.claudeProjectID == project.id && !ids.contains(tail($0.id)) }
        }
        save()
    }

    /// The project here for a Claude project: the one with its name, else the one that already holds other
    /// threads of it (you renamed it, or it is named after their folder), else a new one.
    private func projectFor(_ claude: Online.ClaudeProject, threads: [Online.CloudSession]) -> Project {
        if let named = projectNamed(claude.name) { return named }
        let ids = Set(threads.map { ClaudeApp.bridgeTail($0.id) })
        let sibling = data.sessions.filter { $0.claudeProjectID == claude.id || ids.contains($0.bridgeID ?? ClaudeApp.bridgeTail($0.id)) }
            .sorted { $0.lastActivity > $1.lastActivity }.lazy.compactMap { self.project($0.projectID) }.first { $0.name != "Unsorted" }
        return sibling ?? newProject(named: claude.name)
    }

    /// The ids each login's cloud list held last, by login folder.
    private var cloudLists: [String: Set<String>] = [:]

    /// Adds or updates cloud sessions from a fresh list. Ones that dropped off the list are stopped.
    func syncCloud(_ list: [Online.CloudSession], agent: AgentKind, home: String) {
        let account = accountFor(agent: agent, configDir: home)
        cloudLists[home] = Set(list.map(\.id))
        let onAnotherList = { (id: String) in self.cloudLists.contains { $0.key != home && $0.value.contains(id) } }
        // Older ones get no new card, but one that already has a card is still followed.
        let shown = Set(data.sessions.map(\.id))
        let recent = list.filter { shown.contains($0.id) || Date().timeIntervalSince($0.lastActivity) < 24 * 3600 }
        let bridges = Set(data.sessions.compactMap(\.bridgeID))
        // The Remote Control copy of a session already shown gets no card, but its title is kept:
        // for a Claude project thread it is the thread's own title, which is nowhere on this Mac.
        for c in list where !ClaudeApp.isPlaceholder(c.title) && bridges.contains(ClaudeApp.bridgeTail(c.id)) {
            for i in data.sessions.indices where data.sessions[i].bridgeID == ClaudeApp.bridgeTail(c.id) { data.sessions[i].cloudTitle = c.title }
        }
        for c in recent where !bridges.contains(ClaudeApp.bridgeTail(c.id)) {   // Remote Control copy of a session already shown
            if let i = data.sessions.firstIndex(where: { $0.id == c.id }) {
                if !c.title.isEmpty, data.sessions[i].renamed != true { data.sessions[i].title = c.title }
                var s = data.sessions[i]
                // It came up under a folder that was then signed in to another account: it goes along to the login that lists it.
                if agent == .claude, s.runsIn == .cloud, s.pickedAccount != true, !onAnotherList(s.id) { s.accountID = account.id }
                follow(&s, status: c.status, report: c.report, lastActivity: c.lastActivity)
                data.sessions[i] = s
                if c.remoteControl { data.sessions[i].machine = "Another computer" }
                if data.sessions[i].folder.isEmpty { data.sessions[i].folder = c.repo }
                // Earlier versions missed the repo and put these under Unsorted.
                if !c.repo.isEmpty, data.sessions[i].moved != true, project(data.sessions[i].projectID)?.name == "Unsorted" {
                    data.sessions[i].projectID = projectFor(repo: c.repo).id
                }
            } else {
                // A Codex task you removed returns with its next turn, which is you sending it something.
                if agent == .codex, wasRemoved(c.id) {
                    if [.finished, .stopped].contains(c.status) { turnEnded(c.id) }
                    else if !isPutAwayMidTurn(c.id) { data.removedSessions?.removeAll { $0 == c.id } }
                }
                guard c.status != .stopped, !wasRemoved(c.id) else { continue }
                let name = (c.repo as NSString).lastPathComponent
                // A Remote Control copy not running on this Mac (those were skipped above) is on another computer.
                var s = Session(id: c.id, agent: agent, accountID: account.id, machine: c.remoteControl ? "Another computer" : "Cloud", folder: c.repo,
                                title: c.title.isEmpty ? (name.isEmpty ? "Cloud session" : name) : c.title,
                                runsIn: .cloud, started: c.created)
                s.projectID = projectFor(repo: c.repo).id
                s.lastActivity = c.lastActivity
                setStatus(&s, c.status, at: c.lastActivity)
                data.sessions.append(s)
                showProject(of: s)
            }
        }
        let ids = Set(list.map(\.id))
        cloudSeen.formUnion(ids)
        // A full page says nothing about what is older than its last line.
        let pageSize = agent == .codex ? Online.codexPageSize : Online.claudePageSize
        let listedSince = list.count >= pageSize ? list.map(\.lastActivity).min()! : .distantPast
        for i in data.sessions.indices where data.sessions[i].agent == agent && data.sessions[i].runsIn == .cloud
            && data.sessions[i].status != .stopped && data.sessions[i].status != .untracked && !ids.contains(data.sessions[i].id)
            && !projectThreadIDs.contains(data.sessions[i].id) && data.sessions[i].claudeProjectID == nil && data.sessions[i].lastActivity >= listedSince
            && !(data.sessions[i].status == .finished && data.sessions[i].dismissed != nil)   // you marked it finished: it stays that
            && (self.account(data.sessions[i].accountID)?.configDir ?? home) == home   // each login has its own list
            && !onAnotherList(data.sessions[i].id) {
            changeStatus(at: i, .stopped)
        }
        save()
    }

    // MARK: Reading hook events

    func processEvents() {
        let fm = FileManager.default
        // Move the file aside first so hooks that fire meanwhile start a fresh one.
        // One that is still there was left by a crash: read that first, the new one is next.
        let processing = Paths.support.appendingPathComponent("events.processing")
        if !fm.fileExists(atPath: processing.path) {
            guard let size = (try? fm.attributesOfItem(atPath: Paths.events.path))?[.size] as? Int, size > 0,
                  (try? fm.moveItem(at: Paths.events, to: processing)) != nil else { return }
        }
        // Read this way, a damaged byte only spoils its own line.
        let text = String(decoding: (try? Data(contentsOf: processing)) ?? Data(), as: UTF8.self)
        try? fm.removeItem(at: processing)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for line in text.split(separator: "\n") {
            if let event = try? decoder.decode(HookEvent.self, from: Data(line.utf8)) { apply(event) }
        }
        save()
    }

    /// Sessions whose permission requests arrive as events of their own.
    private var sendsPermissionRequests: Set<Session.ID> = []

    private func apply(_ event: HookEvent) {
        if event.event == "StatusLine", event.agent == .agy {
            let account = accountFor(agent: .agy, configDir: event.configDir)
            guard event.time > (account.usageAsOf ?? .distantPast) else { return }   // it waited while AgentSignal was closed
            // An idle terminal repeats what it heard earlier: within one window the quota only goes down.
            // (An unused window has no reset time: your quota is full again.)
            let windows = Store.agyWindows(event.payload["quota"]).map { new in
                account.currentUsage.first { $0.name == new.name && new.resetsAt != nil && !isNewer(new, than: $0) } ?? new
            }
            if case .object(let buckets)? = event.payload["quota"], !buckets.isEmpty {   // all of them can be switched off
                setUsage(windows, for: account.id, asOf: event.time, evenIfEmpty: true)
            }
            if let plan = event.payload["plan_tier"]?.string, !plan.isEmpty,
               let i = data.accounts.firstIndex(where: { $0.id == account.id }) { data.accounts[i].plan = Store.prettyPlan(plan) }
            return
        }
        if event.event == "StatusLine" {
            recordClaudeLimits(event.payload["rate_limits"], terminal: event.payload["session_id"]?.string ?? "",
                               account: accountFor(agent: .claude, configDir: event.configDir), at: event.time)
            return
        }

        let p = event.payload
        guard var sessionID = p["session_id"]?.string ?? p["conversationId"]?.string else { return }
        // An opencode sub-agent is part of the session that started it: only its questions count.
        if event.agent == .opencode, case let top = OpenCode.topSession(of: sessionID), top != sessionID {
            guard ["PermissionRequest", "PostToolUse"].contains(event.event) else { return }
            sessionID = top
        }
        let folder = p["cwd"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? p["workspacePaths"]?.array?.first?.string ?? ""

        let newRequest = isNewRequest(event, session: sessionID)
        let turnIsOver = ["Stop", "SessionEnd"].contains(event.event)
        if turnIsOver { turnEnded(sessionID) }
        // One you removed stays away until you send it something new, or it asks for permission.
        if wasRemoved(sessionID) {
            guard newRequest || (event.event == "PermissionRequest" && Store.status(for: event) == .needsYou) else { return }
            data.removedSessions?.removeAll { $0 == sessionID }
        }
        // A few seconds after a permission prompt Claude Code says "needs your permission" again, without
        // what for. The card already shows that, with its Allow and Deny buttons.
        // It can also come after you answered.
        if event.event == "PermissionRequest" { sendsPermissionRequests.insert(sessionID) }
        if event.payload["notification_type"]?.string == "permission_prompt",
           sendsPermissionRequests.contains(sessionID) || data.sessions.contains(where: { $0.id == sessionID && $0.status == .needsYou }) { return }

        // Codex: the app's own database says the chat's title and project.
        // Helper threads it starts by itself (sub-agents, Guardian reviews, which run in "/") get no card.
        let codexThread = event.agent == .codex ? CodexThreads.look(up: sessionID, home: event.configDir).thread : nil
        if event.agent == .codex, codexThread?.isHelper == true || folder == "/" { return }
        // Codex: the workspace is the one its log's latest limits were for (see Account.workspace).
        let workspace = event.agent == .codex ? codexWorkspace(transcript: p["transcript_path"]?.string) : nil
        let account = accountFor(agent: event.agent, configDir: event.configDir, workspace: workspace)

        var session = data.sessions.first { $0.id == sessionID } ?? {
            var new = Session(id: sessionID, agent: event.agent, machine: machineName, folder: folder,
                              title: Store.defaultTitle(folder: folder, agent: event.agent), started: event.time)
            new.didWork = false
            new.statusSince = event.time
            new.lastActivity = event.time
            data.sessions.append(new)
            return new
        }()

        // Hooks run side by side, so an event can land after a later one. (A question still counts while the turn goes on.)
        let asks = ["PermissionRequest", "Notification", "StopFailure"].contains(event.event)
        let isLate = event.time < session.statusSince && !(asks && [.working, .needsYou].contains(session.status))
        // A helper that still finishes its last command after the answer doesn't start a new turn.
        let isHelpersEnd = event.event == "PostToolUse" && p["agent_id"] != nil && session.status == .finished
        session.lastActivity = max(session.lastActivity, event.time)
        if newRequest { session.hidden = nil; session.dismissed = nil }
        if turnIsOver, [.opencode, .agy].contains(session.agent), session.dismissed != nil { session.dismissed?.was = .finished }
        session.machine = machineName
        if self.account(session.accountID) == nil { session.accountID = account.id }
        // The folder it started in: the agent can `cd` elsewhere, but it resumes from there.
        if session.folder.isEmpty, !folder.isEmpty {
            session.folder = folder
            // It began without one (Antigravity), so it was called after the agent and went to Unsorted.
            if session.renamed != true, session.title == session.agent.displayName { session.title = "" }
            if session.moved != true, project(session.projectID)?.matches("Unsorted") == true { session.projectID = nil }
        }
        session.configDir = event.configDir
        // While you type a new name, it can be empty for a moment.
        if session.title.isEmpty, session.renamed != true { session.title = Store.defaultTitle(folder: session.folder, agent: session.agent) }
        if let title = codexThread?.title, !title.isEmpty, session.renamed != true { session.title = title }
        if session.projectID == nil {
            if let name = codexThread?.project {
                session.projectID = codexProject(named: name, folder: session.folder).id
                session.codexProject = name
            } else {
                session.projectID = projectFor(folder: session.folder, gitRoot: p["git_root"]?.string, repo: p["git_repo"]?.string).id
            }
        }
        if newRequest { showProject(of: session) }
        if let pid = event.agentPid { session.pid = pid }
        if let tty = event.tty { session.tty = tty }
        if let path = p["transcript_path"]?.string ?? p["transcriptPath"]?.string { session.transcriptPath = path }
        let runsIn = RunsIn.from(bundleID: event.bundleID, termProgram: event.termProgram)
        if runsIn != .other { session.runsIn = runsIn }
        // No terminal and no bundle id: the agent's own desktop app started it
        // (the Codex app's background server, for example, doesn't pass its bundle id on).
        if session.runsIn == .other, session.tty == nil, let app = RunsIn.desktopApp(of: session.agent) { session.runsIn = app }

        if let ask = Store.ask(in: event) { session.lastAsk = ask; session.lastReport = nil; session.oldNoteID = session.noteID }
        // opencode says idle right after an error: the card still needs you.
        let idleAfterError = event.agent == .opencode && event.event == "Stop" && session.endedOnError == true
        if var new = Store.status(for: event), !idleAfterError, !isLate, !isHelpersEnd {
            let before = (status: session.status, newest: session.requests?.last?.text)
            session.requests = openRequests(of: session, after: event)
            // Another helper's question can still be open.
            if session.requests != nil { new = .needsYou }
            session.endedOnError = event.event == "StopFailure" ? true : nil
            if [.working, .needsYou, .finished].contains(new) { session.didWork = true }
            // A new question on a card that is already waiting is news too.
            let newQuestion = asks && session.requests?.last?.text != before.newest
            // Interrupt is you pressing Esc in Codex: no pop-up for that.
            if new != before.status || newQuestion { setStatus(&session, new, notify: event.event != "Interrupt", at: event.time) }
        } else if event.event == "PermissionResolved", let i = session.requests?.firstIndex(where: { $0.decisionID == event.decisionID }) {
            session.requests?[i].decisionID = nil   // the hook stopped waiting: from now on only the agent itself takes the answer
        }

        if let i = data.sessions.firstIndex(where: { $0.id == sessionID }) { data.sessions[i] = session }
        if event.agent == .codex, ["Stop", "SessionEnd"].contains(event.event) {
            refreshCodexUsage()
        }
    }

    /// What the session still waits on after this event, oldest first. nil: nothing.
    private func openRequests(of session: Session, after event: HookEvent) -> [Session.Request]? {
        let p = event.payload, helper = p["agent_id"]?.string
        var open = session.requests ?? []
        switch event.event {
        case "PermissionRequest", "Notification", "StopFailure":
            guard Store.status(for: event) == .needsYou else { return nil }
            let new = Session.Request(text: waitingText(event), decisionID: event.decisionID, helper: helper,
                                      id: p["request_id"]?.string, toolCall: p["tool_call"]?.string, helperPid: event.helperPid)
            // Each helper asks one thing at a time. opencode doesn't say who asks, but gives each request an id.
            open.removeAll { session.agent == .opencode ? $0.id != nil && $0.id == new.id : $0.helper == helper }
            open.append(new)
        case "PostToolUse" where session.agent == .opencode:   // its plugin sends this for an answer
            let answered = open.firstIndex { $0.id != nil && $0.id == p["request_id"]?.string } ?? 0
            if !open.isEmpty { open.remove(at: answered) }
        case "PreToolUse", "PostToolUse":
            // The one that asked goes on, so it got its answer. Another helper's step says nothing about it, and
            // neither does another tool that ran at the same time.
            open.removeAll { request in
                guard request.helper == helper else { return false }
                guard event.event == "PostToolUse", let done = p["tool_call"]?.string, let asked = request.toolCall else { return true }
                return done == asked
            }
        default:   // a new request, or the turn is over
            return nil
        }
        return open.isEmpty ? nil : open
    }

    /// A new session's title until the agent names it: its folder's name. Started in your home folder,
    /// "Home folder" (not your user name); no folder at all (Antigravity sometimes sends none), the agent's name.
    nonisolated static func defaultTitle(folder: String, agent: AgentKind) -> String {
        folder.isEmpty ? agent.displayName : folder == Paths.home ? "Home folder" : (folder as NSString).lastPathComponent
    }

    /// Maps each agent's hook event to one of our statuses. nil = keep the current one.
    nonisolated static func status(for event: HookEvent) -> SessionStatus? {
        switch event.event {
        case "SessionStart":   // also sent after /compact, in the middle of a session
            return event.payload["source"]?.string == "compact" ? nil : .starting
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PreInvocation", "SubagentStart", "PreCompact":
            return .working
        case "PermissionRequest":
            // Codex's own reviewer answers it within seconds; you're never asked, so it isn't waiting for you.
            return event.payload["approvals_reviewer"]?.string == "auto_review" ? nil : .needsYou
        case "Notification":
            // Only some notifications are a question for you. Others ("idle" a minute after finishing,
            // sign-in done, a background job finished, a mod's message) are not.
            switch event.payload["notification_type"]?.string ?? "" {
            case "", "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input",
                 "quota_auto_resume_stale", "auth_storage_failure": return .needsYou
            case "quota_auto_resume_fired": return .working
            default: return nil
            }
        case "StopFailure": return .needsYou   // the turn ended on an error: rate limit, sign-in, server
        case "Stop", "Interrupt": return .finished   // Antigravity's PostInvocation is only the end of one model call
        case "SessionEnd": return .stopped
        default: return nil
        }
    }

    /// What you just asked, when the event is you sending a request. Claude and Codex pass it as
    /// "prompt" with UserPromptSubmit; Antigravity's PreInvocation is read the same way if it carries one.
    nonisolated static func ask(in event: HookEvent) -> String? {
        guard ["UserPromptSubmit", "PreInvocation"].contains(event.event) else { return nil }
        let p = event.payload
        if let preview = p["askPreview"]?.string { return preview }
        let text = ["prompt", "user_prompt", "userPrompt", "userMessage", "user_message"].lazy.compactMap { p[$0]?.string }.first
        return text.flatMap(ClaudeApp.ask(in:))
    }

    private func waitingText(_ event: HookEvent) -> String {
        let p = event.payload
        if let tool = p["tool_name"]?.string {
            let detail = p["tool_input"]?.summary ?? ""
            if HookCLI.openQuestions.contains(tool), !detail.isEmpty { return detail }
            return detail.isEmpty ? "Allow \(tool)?" : "Allow \(tool): \(detail)?"
        }
        if event.event == "StopFailure" { return p["last_assistant_message"]?.string ?? "Stopped on an error" }
        return p["message"]?.string ?? "Waiting for your input"
    }

    /// Takes what the Claude app or the cloud reports for a session: its status, its note on where it
    /// stands, and when it was last active (which moves the card up and brings a hidden one back).
    /// A card you dismissed (✓, ■ or hide) stays as you left it until the session does something new
    /// there: a status other than the one it had then, or a new note. Their activity times alone
    /// don't count: the cloud's move on without a new turn, which brought dismissed cards back.
    /// `since` is when its status began, if that isn't its last activity.
    private func follow(_ s: inout Session, status: SessionStatus, report: String, lastActivity: Date, since: Date? = nil) {
        if let d = s.dismissed {
            let newReport = !report.isEmpty && report != (d.report ?? "")
            // Working again after hours of silence is a new request, sent while AgentSignal was closed.
            let longSilence = lastActivity > s.lastActivity + 2 * 3600
            let afterSilence = s.runsIn == .cloud && status == .working && longSilence && !cloudSeen.contains(s.id)
            let changed = status != d.was || newReport || afterSilence
            // Going quiet isn't something new either: after a few idle hours they call it stopped.
            // The card shows that, but stays dismissed.
            if changed, status == .stopped {
                if s.status != .stopped { setStatus(&s, .stopped, notify: false) }
                s.dismissed?.was = .stopped
            }
            // Nor is the end of the turn you hid it in, or opencode being opened again (it says stopped while closed).
            // The same goes for another computer that slept and woke up.
            let reopened = d.was == .stopped && (lastActivity < s.lastActivity + 2 || (s.machine == "Another computer" && !newReport))
            // Or the rest of the turn, once you answered its question. (A Codex cloud task only waits once its turn is over.)
            let answered = d.was == .needsYou && !longSilence && !(s.agent == .codex && s.runsIn == .cloud)
            if changed, status == .working, s.hidden == true, answered {
                setStatus(&s, .working, notify: false, at: lastActivity)
                s.dismissed = .init(was: .working, report: report.isEmpty ? d.report : report)
                s.lastActivity = max(s.lastActivity, lastActivity)
                return
            }
            if changed, status == .finished, s.hidden == true, d.was == .working || d.was == .starting || answered || reopened {
                setStatus(&s, .finished, notify: false, at: lastActivity)
                s.dismissed = .init(was: .finished, report: report.isEmpty ? d.report : report)
                s.lastActivity = max(s.lastActivity, lastActivity)
                return
            }
            guard changed, status != .stopped else {
                if lastActivity > s.lastActivity { s.lastActivity = lastActivity }
                return
            }
            s.dismissed = nil
            s.hidden = nil
        }
        if lastActivity > s.lastActivity { s.lastActivity = lastActivity; s.hidden = nil }
        // A new note on the same status: another question, or a whole turn that began and ended since the last look.
        let isNews = !report.isEmpty && s.lastReport != nil && report != s.lastReport && lastActivity > s.statusSince + 1
        if s.status != status {
            let newTurn = status == .working && [.finished, .stopped].contains(s.status)
            setStatus(&s, status, at: since ?? lastActivity)
            if newTurn { showProject(of: s) }
        } else if isNews, status == .needsYou {
            setStatus(&s, .needsYou, at: lastActivity)
        } else if isNews, status == .finished {
            setStatus(&s, .working, notify: false, at: lastActivity)
            setStatus(&s, .finished, at: lastActivity)
        }
    }

    /// Changes a card that is already in the list.
    private func changeStatus(at i: Int, _ status: SessionStatus, notify: Bool = true, at time: Date = Date()) {
        var s = data.sessions[i]
        setStatus(&s, status, notify: notify, at: time)
        data.sessions[i] = s
    }

    /// Every status change goes through here, so this is the one place that pops up a notification.
    /// `time` is when it happened, which can be before AgentSignal was opened. It looks at `data`, so
    /// pass it a copy, never `&data.sessions[i]` (see changeStatus).
    private func setStatus(_ session: inout Session, _ status: SessionStatus, notify: Bool = true, at time: Date = Date()) {
        let old = session.status
        session.status = status
        session.statusSince = min(time, Date())
        if status == .needsYou { session.hidden = nil; showProject(of: session) } else { session.requests = nil }
        // Opened and closed without asking anything: nothing to look at, so it goes to Hidden.
        if status == .stopped, session.didWork == false, session.manual != true { session.hidden = true; return }
        if notify { self.notify(session, from: old) }
    }

    private func showProject(of session: Session) {
        if let i = data.projects.firstIndex(where: { $0.id == session.projectID }), data.projects[i].hidden == true { data.projects[i].hidden = nil }
    }

    // MARK: Projects and accounts are created on first sight, then editable

    /// The one project for Codex app chats started without a project.
    private var codexChats: Project? { data.projects.first { $0.folders == [Paths.home + "/Documents/Codex"] } }
    private func codexChatsProject() -> Project {
        codexChats ?? newProject(named: "Codex chats", folder: Paths.home + "/Documents/Codex")
    }

    /// A project of the Codex app. It gets the chat's folder, unless that already belongs to another project.
    private func codexProject(named name: String, folder: String) -> Project {
        projectNamed(name) ?? newProject(named: name, folder: data.projects.contains { $0.folders.contains(folder) } ? nil : folder)
    }

    /// The project a repo ("owner/name"), Claude app project or Codex project goes by, also after you renamed it.
    private func projectNamed(_ name: String, repo: String? = nil) -> Project? {
        let found = data.projects.filter { $0.matches(name, repo: repo) }
        return found.first { repo != nil && $0.repo != nil } ?? found.first { $0.name == name } ?? found.first
    }

    /// The project of a cloud session's repo. Another owner's repo of the same name gets its own, under its full name.
    private func projectFor(repo path: String) -> Project {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty else { return projectFor(folder: "") }
        let repo = GitRepo.ownerAndName(path)
        var project = projectNamed(name, repo: repo)
            ?? Project(name: data.projects.contains { $0.matches(name) } ? path : name)
        if project.repo == nil { project.repo = repo }
        update(project)
        return project
    }

    /// The project of a folder. `gitRoot` and `repo` are what the hook helper read from its .git: a
    /// worktree joins the project of its main checkout.
    func projectFor(folder: String, gitRoot: String? = nil, repo: String? = nil) -> Project {
        let path = folder.lowercased()   // on a Mac, Code/App and code/app are the same folder
        // Subfolders join their parent's project, but not the home folder's: that would swallow everything.
        // The closest folder wins, and for the same folder the project you made for it.
        var match: (project: Project, folder: String)?
        for project in data.projects {
            for parent in project.folders.map({ $0.lowercased() }) {
                guard path == parent || (parent != Paths.home.lowercased() && path.hasPrefix(parent + "/")) else { continue }
                let isBetter = match.map { parent.count > $0.folder.count || (parent == $0.folder && project.ownsFolder == true && $0.project.ownsFolder != true) }
                if isBetter ?? true { match = (project, parent) }
            }
        }
        // A repo inside a folder you once worked in is a project of its own, unless that project was made to hold them.
        let isInnerRepo = match.map { project, parent in
            gitRoot?.lowercased().hasPrefix(parent + "/") == true && project.ownsFolder != true
                && project.name == (project.folders.first.map { ($0 as NSString).lastPathComponent })
        } ?? false
        if let match, !isInnerRepo {
            var project = match.project
            // First seen by an agent that doesn't say which repo it is (opencode): now it's known.
            if project.repo == nil, let repo, match.folder == (gitRoot ?? folder).lowercased() { project.repo = repo; update(project) }
            return project
        }
        if let gitRoot, gitRoot != folder { return projectFor(folder: gitRoot, gitRoot: gitRoot, repo: repo) }
        // Another clone of a repo that has a project, or the same one moved elsewhere.
        if let repo, var known = data.projects.first(where: { $0.repo?.lowercased() == repo.lowercased() }) {
            known.folders.append(folder)
            update(known)
            return known
        }
        if CodexThreads.isLooseChat(folder: folder) { return codexChatsProject() }
        // No folder: the one Unsorted project. (It has no folder to match on, so earlier versions made a new one each time.)
        if folder.isEmpty, let unsorted = data.projects.first(where: { $0.matches("Unsorted") && $0.folders.isEmpty }) { return unsorted }
        let name = folder.isEmpty ? "Unsorted" : folder == Paths.home ? "Home folder" : (folder as NSString).lastPathComponent
        // A Claude app project or cloud repo of that name has no folder yet: the session joins it, and so will later ones.
        if !folder.isEmpty, var cloud = data.projects.first(where: { $0.folders.isEmpty && $0.matches(name, repo: repo) }) {
            cloud.folders = [folder]
            cloud.repo = cloud.repo ?? repo
            update(cloud)
            return cloud
        }
        var project = Project(name: name, folders: folder.isEmpty ? [] : [folder])
        project.repo = repo
        update(project)
        return project
    }

    /// Earlier versions made a new "Unsorted" project for every session without a folder. Keep one.
    func mergeUnsorted() {
        // Earlier versions also gave such sessions an empty title.
        for i in data.sessions.indices where data.sessions[i].title.isEmpty {
            data.sessions[i].title = Store.defaultTitle(folder: data.sessions[i].folder, agent: data.sessions[i].agent)
            data.sessions[i].renamed = nil
        }
        let all = data.projects.filter { $0.matches("Unsorted") && $0.folders.isEmpty }
        if let keep = all.first, all.count > 1 {
            let extra = Set(all.dropFirst().map(\.id))
            for i in data.sessions.indices where data.sessions[i].projectID.map(extra.contains) == true { data.sessions[i].projectID = keep.id }
            data.projects.removeAll { extra.contains($0.id) }
        }
        save()
    }

    /// Earlier versions put every session under your home folder into one project named after it
    /// (your user name). Give those sessions their own projects, and call that one "Home folder".
    func fixHomeProject() {
        guard let i = data.projects.firstIndex(where: { $0.folders == [Paths.home] }) else { return }
        let home = data.projects[i]
        if home.name == (Paths.home as NSString).lastPathComponent { data.projects[i].name = "Home folder" }
        for j in data.sessions.indices where data.sessions[j].projectID == home.id && data.sessions[j].moved != true
            && data.sessions[j].folder.hasPrefix(Paths.home + "/") {
            data.sessions[j].projectID = projectFor(folder: data.sessions[j].folder).id
        }
        for j in data.sessions.indices where data.sessions[j].folder == Paths.home && data.sessions[j].renamed != true
            && data.sessions[j].title == (Paths.home as NSString).lastPathComponent {
            data.sessions[j].title = "Home folder"
        }
        save()
    }

    /// Codex accounts are one per login and workspace (see isCodexAccount); the others are one per login folder.
    private func accountFor(agent: AgentKind, configDir: String, workspace: String? = nil) -> Account {
        if agent != .codex, let existing = data.accounts.first(where: { $0.agent == agent && $0.configDir == configDir }) { return existing }
        let login = LocalLogin.read(agent: agent, configDir: configDir)
        // When the workspace isn't known (a cloud task, a chat that just started), it's the one signed in to now.
        let business = workspace.map(Store.isBusinessPlan) ?? login.isBusiness
        let wasRemoved = (data.removedAccounts ?? []).contains {
            agent == .codex ? isCodexAccount($0, business: business, email: login.email ?? "", configDir: configDir)
                : $0.agent == agent && $0.configDir == configDir
        }
        if agent == .codex {
            if let i = data.accounts.firstIndex(where: { isCodexAccount($0, business: business, email: login.email ?? "", configDir: configDir) }) {
                if data.accounts[i].email.isEmpty { data.accounts[i].email = login.email ?? "" }
                // You gave this workspace a login folder of its own, and its old folder now holds the other one.
                if login.email != nil, login.isBusiness == business, workspaceSignedInInstead(of: data.accounts[i]) != nil {
                    data.accounts[i].configDir = configDir
                }
                return data.accounts[i]
            }
            // Still not known: use an account this folder already has for that email instead of adding a card.
            if workspace == nil, !wasRemoved, let near = data.accounts.first(where: {
                $0.agent == .codex && $0.configDir == configDir && ($0.email.isEmpty || login.email == nil || $0.email.lowercased() == login.email?.lowercased())
            }) { return near }
        }
        var account = Account(agent: agent, configDir: configDir)
        account.workspace = workspace
        account.email = login.email ?? ""
        account.label = business ? "Business" : "Personal"
        if !wasRemoved { data.accounts.append(account) }
        return account
    }

    /// Whether a Codex account is this login's Business or Personal one. The exact plan doesn't
    /// matter: going from Pro to Free is still the same account. Logins are told apart by email.
    /// When an email isn't known, a card that already has a plan is taken to be the same login.
    private func isCodexAccount(_ a: Account, business: Bool, email: String, configDir: String) -> Bool {
        guard a.agent == .codex, (a.workspace.map(Store.isBusinessPlan) ?? a.isBusiness) == business else { return false }
        if a.email.isEmpty || email.isEmpty { return a.configDir == configDir || a.workspace != nil }
        return a.email.lowercased() == email.lowercased()
    }

    /// One Codex login folder is signed in to one workspace at a time. When this account's folder is now signed in to
    /// another one, that one's name ("Business"): until it's back, nothing new about this account can be asked.
    func workspaceSignedInInstead(of a: Account) -> String? {
        guard a.agent == .codex else { return nil }
        let login = LocalLogin.read(agent: .codex, configDir: a.configDir)
        guard let email = login.email, !isCodexAccount(a, business: login.isBusiness, email: email, configDir: a.configDir) else { return nil }
        return email.lowercased() == a.email.lowercased() ? (login.isBusiness ? "Business" : "Personal") : email
    }

    /// Earlier versions added a Codex account for every plan a login had been on. Keeps the one with
    /// the newest numbers and moves the others' sessions, and a label you typed, over to it.
    private func mergeCodexAccounts() {
        let newestFirst = data.accounts.filter { $0.agent == .codex }
            .sorted { ($0.usageAsOf ?? .distantPast) > ($1.usageAsOf ?? .distantPast) }
        for account in newestFirst {
            guard let kept = data.accounts.firstIndex(where: { $0.id == account.id }) else { continue }   // already merged
            let business = account.workspace.map(Store.isBusinessPlan) ?? account.isBusiness
            let old = data.accounts.filter {
                $0.id != account.id && isCodexAccount($0, business: business, email: account.email, configDir: account.configDir)
                    // One without a plan or email (an API key, or added by hand) only says something about its own folder.
                    && ($0.configDir == account.configDir || (account.workspace != nil && $0.workspace != nil))
            }
            if !hasOwnLabel(account), let typed = old.first(where: hasOwnLabel) {
                data.accounts[kept].label = typed.label
                data.accounts[kept].renamed = true
            }
            let oldIDs = Set(old.map(\.id))
            for i in data.sessions.indices where data.sessions[i].accountID.map(oldIDs.contains) == true {
                data.sessions[i].accountID = account.id
            }
            data.accounts.removeAll { oldIDs.contains($0.id) }
        }
    }

    /// Whether you typed its label. (Earlier versions didn't note that.)
    private func hasOwnLabel(_ a: Account) -> Bool { a.renamed == true || !["Personal", "Business"].contains(a.label) }

    /// The plan in a Codex account's latest reading. The default label follows it; a label you typed
    /// yourself (anything else) is left alone.
    private func setCodexPlan(_ workspace: String, at i: Int) {
        data.accounts[i].workspace = workspace
        data.accounts[i].plan = Store.prettyPlan(String(workspace.dropFirst("plan:".count)))
        if !hasOwnLabel(data.accounts[i]) {
            data.accounts[i].label = Store.isBusinessPlan(workspace) ? "Business" : "Personal"
        }
    }

    /// Adds an account for every agent config folder found on this Mac, so usage shows up
    /// before the first hook fires.
    func discoverAccounts() {
        // Codex accounts are found per workspace in its logs, by refreshCodexUsage.
        if FileManager.default.fileExists(atPath: Paths.claude) { _ = accountFor(agent: .claude, configDir: Paths.claude) }
        followClaudeLogins()
        save()
        refreshCodexUsage()
        readClaudeCachedUsage()
    }

    // MARK: Several Claude logins (see Logins.swift)

    /// The Claude login folders to follow, ~/.claude first: the ones found on this Mac, and ones your sessions or you
    /// named. A second login you removed is left alone.
    private var claudeHomes: [String] {
        let named = data.accounts.filter { $0.agent == .claude }.map(\.configDir)
        return Set(HookInstaller.claudeHomes + named).filter { $0 == Paths.claude || !isRemovedClaude($0) }.sorted()
    }

    private func isRemovedClaude(_ home: String) -> Bool {
        (data.removedAccounts ?? []).contains { $0.agent == .claude && $0.configDir == home }
    }

    /// Which login folder has each Claude organization. The Claude app files its sessions by organization.
    private func claudeHomesByOrganization() -> [String: String] {
        let homes = claudeHomes
        guard homes.count > 1 else { return [:] }   // everything belongs to the one login
        return Dictionary(homes.compactMap { home in
            LocalLogin.read(agent: .claude, configDir: home).organization.map { ($0, home) }
        }) { first, _ in first }
    }

    /// Adds a card for each new login, and notices a folder that was signed in to another account: its
    /// numbers were the other account's.
    func followClaudeLogins() {
        for home in claudeHomes where home != Paths.claude { _ = accountFor(agent: .claude, configDir: home) }
        for i in data.accounts.indices where data.accounts[i].agent == .claude {
            let a = data.accounts[i]
            let login = LocalLogin.read(agent: .claude, configDir: a.configDir)
            guard let email = login.email else { continue }   // signed out: the card stays as it was
            let kind = login.isBusiness ? "Business" : "Personal"
            let seen = kind + " " + email.lowercased()   // not compared with a.email: you may have typed that one
            guard a.workspace != seen else { continue }
            let switched = a.workspace != nil
            data.accounts[i].workspace = seen
            if switched || a.email.isEmpty {
                data.accounts[i].email = email
                if !hasOwnLabel(a) { data.accounts[i].label = kind }
            }
            if switched {
                data.accounts[i].usage = []
                data.accounts[i].usageAsOf = Date()   // what was read before this is the other account's
                forgetClaudeProblems(a.configDir)
                Online.askClaudeAgain(home: a.configDir)
            }
        }
        save()
    }

    private func forgetClaudeProblems(_ home: String) {
        claudeSignInExpired.remove(home)
        claudeUsagePaused.remove(home)
        cloudPaused.remove(home)
    }

    /// A login you are adding: you finish it in Terminal and the browser (see LoginsView).
    struct NewLogin: Equatable {
        var agent: AgentKind
        var home, label: String
        var before: Logins.Login?   // who the folder was signed in to, when you sign in again
    }
    var signingIn: NewLogin?

    /// Remembers which login to wait for. Actions.signIn opens the terminal.
    func startSignIn(_ agent: AgentKind, label: String, home: String? = nil) {
        let home = home ?? Logins.newFolder(for: agent, label: label)
        signingIn = NewLogin(agent: agent, home: home, label: label, before: Logins.read(agent, home: home))
    }

    /// Once the login is there: connects it like the agent's other logins, and adds its card.
    func finishSignIn() {
        guard let new = signingIn, let login = Logins.read(new.agent, home: new.home), login != new.before else { return }
        signingIn = nil
        if HookInstaller.isInstalled(new.agent) { try? HookInstaller.install(new.agent) }
        data.removedAccounts?.removeAll {   // a Codex account may have been in another folder when you removed it
            new.agent == .codex ? isCodexAccount($0, business: login.isBusiness, email: login.email, configDir: new.home)
                : $0.agent == new.agent && $0.configDir == new.home
        }
        let id = accountFor(agent: new.agent, configDir: new.home).id
        followClaudeLogins()
        // A Pro or Max plan you use for work: only you know. (Not when it's an account you already had.)
        if new.agent == .claude, new.label == "Business", !login.isBusiness, let i = data.accounts.firstIndex(where: { $0.id == id }),
           !Logins.all().contains(where: { $0.home != new.home && $0.isSameAccount(as: login) }) {
            data.accounts[i].label = new.label
            data.accounts[i].renamed = true
        }
        save()
        refreshUsageNow(new.agent)
        fetchCloudSessions(now: true)
    }

    // MARK: Usage limits (local files only, no network)

    /// What each terminal's status line said last.
    private var lastLimits: [String: JSONValue] = [:]

    private func recordClaudeLimits(_ limits: JSONValue?, terminal: String, account: Account, at time: Date) {
        // An idle terminal repeats itself, which says nothing new. One that says something else than before is
        // being used: with the live check off, only that one can lower the bar.
        guard let limits, lastLimits[terminal] != limits else { return }
        let inUse = lastLimits[terminal] != nil
        lastLimits[terminal] = limits
        guard time > (account.usageAsOf ?? .distantPast) else { return }   // it waited while AgentSignal was closed
        let liveIsOff = !(UserDefaults.standard.object(forKey: "liveClaudeUsageOptIn") as? Bool ?? true)
        var windows = account.usage
        var current = false
        for (key, name) in [("five_hour", "5-hour"), ("seven_day", "Weekly")] {
            guard let w = limits[key], let used = w["used_percentage"]?.number else { continue }
            let new = UsageWindow(name: name, usedPercent: used, resetsAt: w["resets_at"]?.number.map { Date(timeIntervalSince1970: $0) })
            guard new.resetsAt.map({ $0 > Date() }) ?? true else { continue }   // that window has ended
            guard let i = windows.firstIndex(where: { $0.name == name }) else { windows.append(new); current = true; continue }
            guard isNewer(new, than: windows[i]) || (new.isSameWindow(as: windows[i]) && inUse && liveIsOff) else { continue }
            windows[i] = new
            current = true
        }
        // The other lines (Weekly Fable) only come with the live check, so they stay as they are.
        if current { setUsage(windows, for: account.id, asOf: time) }
    }

    /// Whether a terminal's number says more than the one we have: a later window, or more used of the same one.
    private func isNewer(_ new: UsageWindow, than old: UsageWindow) -> Bool {
        new.isSameWindow(as: old) ? new.usedPercent > old.usedPercent : new.resetMinute > old.resetMinute
    }

    /// Codex writes its rate limits into each session's rollout file as token_count events.
    /// One login can switch workspaces (Personal, Business) in the Codex app, each with its own
    /// limits, so the newest reading of each is used. An older plan's readings are not a second account.
    func refreshCodexUsage() {
        for home in codexHomes {
            // The logs don't say whose limits they hold. Ones from before you signed in with another email are the other login's.
            let email = LocalLogin.read(agent: .codex, configDir: home).email?.lowercased()
            let others = (data.accounts + (data.removedAccounts ?? [])).filter {
                $0.agent == .codex && $0.configDir == home && email != nil && !$0.email.isEmpty && $0.email.lowercased() != email
            }
            let othersUntil = others.compactMap(\.usageAsOf).max()?.addingTimeInterval(1) ?? .distantPast
            var newest: [Bool: (windows: [UsageWindow], plan: String?, workspace: String?, asOf: Date?)] = [:]
            // Opening an old thread in Codex touches its file without new limits, so the newest file
            // isn't always the newest data: read every recent rollout and keep the latest reading by its own time.
            // A chat that runs for weeks keeps writing to the folder of its first day: also read the logs of the cards.
            let logs = data.sessions.compactMap { $0.agent == .codex ? $0.transcriptPath : nil }.filter { $0.hasPrefix(home + "/sessions/") }
            for rollout in Set(recentRollouts(in: home + "/sessions") + logs.map { URL(fileURLWithPath: $0) }) {
                guard let reading = cachedCodexLimits(rollout: rollout), let workspace = reading.workspace else { continue }
                guard (reading.asOf ?? .distantPast) > othersUntil || others.isEmpty else { continue }
                let business = Store.isBusinessPlan(workspace)
                if (reading.asOf ?? .distantPast) > (newest[business]?.asOf ?? .distantPast) { newest[business] = reading }
            }
            for reading in newest.values {
                guard let workspace = reading.workspace else { continue }
                let account = accountFor(agent: .codex, configDir: home, workspace: workspace)
                guard let i = data.accounts.firstIndex(where: { $0.id == account.id }), let asOf = reading.asOf,
                      asOf > (data.accounts[i].usageAsOf ?? .distantPast) else { continue }   // live numbers may be newer
                setUsage(reading.windows, for: account.id, asOf: asOf, evenIfEmpty: true)
                setCodexPlan(workspace, at: i)
            }
        }
        save()
    }

    /// ~/.codex and any ~/.codex-* folder with a login in it.
    private var codexHomes: [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: Paths.home)) ?? []
        return items.filter { $0 == ".codex" || $0.hasPrefix(".codex-") }
            .map { Paths.home + "/" + $0 }
            .filter { FileManager.default.fileExists(atPath: $0 + "/auth.json") }
    }

    /// The Codex logins that are asked for limits and cloud sessions: a second one you removed isn't anymore.
    private var codexHomesInUse: [String] { codexHomes.filter { !isRemovedCodex($0) } }

    /// Whether this is a second Codex folder, signed in to an account you removed.
    private func isRemovedCodex(_ home: String) -> Bool {
        guard home.hasPrefix(Paths.home + "/.codex-") else { return false }
        let login = LocalLogin.read(agent: .codex, configDir: home)
        guard let email = login.email else { return false }
        let isThisLogin = { self.isCodexAccount($0, business: login.isBusiness, email: email, configDir: home) }
        return (data.removedAccounts ?? []).contains(where: isThisLogin) && !data.accounts.contains(where: isThisLogin)
    }

    /// The workspace a Codex chat last ran in, from the latest limits in its log.
    private func codexWorkspace(transcript: String?) -> String? {
        transcript.flatMap { cachedCodexLimits(rollout: URL(fileURLWithPath: $0))?.workspace }
    }

    /// Claude Code keeps a copy of each login's limits in its .claude.json (cachedUsageUtilization) when it
    /// checks them. This reads that copy, a local file, and shows how old it is. It is only used
    /// when it is newer than what the status line reported.
    func readClaudeCachedUsage() {
        for account in data.accounts where account.agent == .claude {
            guard let raw = FileManager.default.contents(atPath: LocalLogin.claudeFile(account.configDir)),
                  let parsed = Store.parseClaudeCachedUsage(raw), parsed.asOf > (account.usageAsOf ?? .distantPast) else { continue }
            setUsage(parsed.windows, for: account.id, asOf: parsed.asOf, evenIfEmpty: true)
        }
    }

    nonisolated static func parseClaudeCachedUsage(_ raw: Data, now: Date = Date()) -> (windows: [UsageWindow], asOf: Date)? {
        guard let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let cache = json["cachedUsageUtilization"] as? [String: Any],
              let fetchedMs = cache["fetchedAtMs"] as? Double,
              let utilization = cache["utilization"] as? [String: Any] else { return nil }
        return (parseClaudeWindows(utilization, now: now), Date(timeIntervalSince1970: fetchedMs / 1000))
    }

    /// Claude's usage answer (the live one and the saved copy look the same): the 5-hour and weekly
    /// windows, plus weekly limits that only count one model (Fable, Opus …), which come either as
    /// seven_day_<model> or as limits[] entries of kind "weekly_scoped".
    nonisolated static func parseClaudeWindows(_ utilization: [String: Any], now: Date = Date()) -> [UsageWindow] {
        func resetDate(_ value: Any?) -> Date? {
            if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds) }
            if let text = value as? String { return ISO8601DateFormatter.withFractions.date(from: text) ?? ISO8601DateFormatter().date(from: text) }
            return nil
        }
        var windows: [UsageWindow] = []
        func add(_ name: String, _ used: Double?, _ resets: Date?) {
            guard let used, !windows.contains(where: { $0.name == name }) else { return }
            if let resets, resets < now { return }   // already reset: no current number
            windows.append(UsageWindow(name: name, usedPercent: used, resetsAt: resets))
        }

        for (key, name) in [("five_hour", "5-hour"), ("seven_day", "Weekly")] {
            let w = utilization[key] as? [String: Any]
            add(name, w?["utilization"] as? Double, resetDate(w?["resets_at"]))
        }
        for key in utilization.keys.sorted() where key.hasPrefix("seven_day_") && key != "seven_day_oauth_apps" {
            let w = utilization[key] as? [String: Any]
            add("Weekly " + key.dropFirst("seven_day_".count).capitalized, w?["utilization"] as? Double, resetDate(w?["resets_at"]))
        }
        for limit in utilization["limits"] as? [[String: Any]] ?? [] where limit["kind"] as? String == "weekly_scoped" {
            // scope.model is {"id": …, "display_name": "Fable"} (older answers: just a string).
            let rawModel = (limit["scope"] as? [String: Any])?["model"]
            let info = rawModel as? [String: Any]
            guard let model = rawModel as? String ?? info?["display_name"] as? String ?? info?["id"] as? String else { continue }
            add("Weekly " + model.capitalized, (limit["percent"] ?? limit["utilization"]) as? Double, resetDate(limit["resets_at"]))
        }
        return windows
    }

    /// The refresh buttons: read Codex's logs and Claude's saved copy again, and ask Anthropic now.
    /// A card's ↻ refreshes only its own agent; "Refresh all" (nil) refreshes every one.
    /// The agents being refreshed, for a few seconds after ↻, so their buttons can spin.
    var refreshing: Set<AgentKind> = []

    func refreshUsageNow(_ only: AgentKind? = nil) {
        let agents: Set<AgentKind> = only.map { [$0] } ?? [.claude, .codex, .agy]
        hardRefreshProblems = [:]
        codexCloudSkipped = false
        refreshing.formUnion(agents)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.refreshing.subtract(agents) }
        if agents.contains(.codex) {
            refreshCodexUsage()
            fetchLiveCodexUsage(now: true)
        }
        if agents.contains(.claude) {
            readClaudeCachedUsage()
            fetchLiveClaudeUsage(now: true)
        }
        if only == nil { fetchCloudSessions(now: true) }
        // Antigravity: only here, when you click refresh, and only once you allowed it. Runs `agy -p /usage` (see Online.swift).
        if agents.contains(.agy), UserDefaults.standard.bool(forKey: "agyUsage") {
            Online.fetchAgyUsage { [weak self] windows in
                guard let self else { return }
                self.setUsage(windows, for: self.accountFor(agent: .agy, configDir: Paths.home + "/.gemini").id)
            }
        }
    }

    /// Why the last hard refresh couldn't renew a login, by config folder. The next refresh clears it.
    var hardRefreshProblems: [String: String] = [:]
    /// The last hard refresh of Codex left out its cloud sessions, because their switch in Settings is off.
    var codexCloudSkipped = false

    /// Hard refresh (hold or right-click ↻): Claude Code and Codex first renew their own logins, then everything is
    /// asked again. Antigravity is just refreshed: its ↻ already runs agy itself.
    func hardRefresh(_ only: AgentKind? = nil) {
        guard Store.setupDone else { return }
        let inUse = Set(usageAccounts.map(\.agent))
        let agents = only.map { [$0] } ?? inUse
        hardRefreshProblems = [:]
        if agents.contains(.claude) {
            refreshing.insert(.claude)
            for home in claudeHomes {
                Online.renewClaudeLogin(home: home) { [weak self] problem in self?.refreshAfterRenewal(.claude, problems: [home: problem]) }
            }
        }
        if agents.contains(.codex) {
            refreshing.insert(.codex)
            let homes = codexHomesInUse
            Task {
                var problems: [String: String?] = [:]
                for home in homes {
                    problems[home] = await withCheckedContinuation { done in Online.renewCodexLogin(home: home) { done.resume(returning: $0) } }
                }
                refreshAfterRenewal(.codex, problems: problems)
            }
        }
        if agents.contains(.agy) { refreshUsageNow(.agy) }
    }

    /// A login's token ran out while one of its cloud sessions was working or waiting for you: has Claude Code or Codex
    /// renew it, or nobody would hear how that session ends. At most every 2 hours, so it also won't keep trying if that fails.
    private func renewForCloudCards(_ agent: AgentKind, home: String) {
        guard sessions.contains(where: { isOutdated($0) && cloudLogin(of: $0) == home }) else { return }
        let done: @MainActor (String?) -> Void = { [weak self] problem in
            if problem == nil { self?.refreshAfterRenewal(agent, problems: [:]) }   // if not, the card is gray and says so
        }
        if agent == .codex { Online.renewCodexLogin(home: home, onItsOwn: true, done: done) }
        else { Online.renewClaudeLogin(home: home, onItsOwn: true, done: done) }
    }

    private func refreshAfterRenewal(_ agent: AgentKind, problems: [String: String?]) {
        let others = hardRefreshProblems
        refreshUsageNow(agent)
        fetchCloudSessions(now: true)
        hardRefreshProblems = others.merging(problems.compactMapValues { $0 }) { $1 }
        if agent == .codex { codexCloudSkipped = !UserDefaults.standard.bool(forKey: "codexCloudSessions") }
    }

    /// Live Claude limits from Anthropic (see Online.swift). On unless turned off in Settings.
    func fetchLiveClaudeUsage(now: Bool = false) {
        guard UserDefaults.standard.object(forKey: "liveClaudeUsageOptIn") as? Bool ?? true else {
            // Turned off: nothing waits for the sign-in anymore. (Only written when it changes, because a write redraws the views.)
            if !claudeSignInExpired.isEmpty { claudeSignInExpired = [] }
            if !claudeUsagePaused.isEmpty { claudeUsagePaused = [] }
            return
        }
        guard Store.setupDone else { return }
        for account in data.accounts where account.agent == .claude {
            let home = account.configDir
            Online.fetchClaudeUsage(home: home, now: now, paused: { claudeUsagePaused.insert(home) }, refused: { [weak self] in
                self?.claudeUsagePaused.remove(home)
                self?.claudeSignInExpired.insert(home)
            }) { [weak self] windows in
                guard let self else { return }
                if self.claudeUsagePaused.contains(home) { self.claudeUsagePaused.remove(home) }   // a write redraws the views, even with the same value
                if self.claudeSignInExpired.contains(home) { self.claudeSignInExpired.remove(home) }
                self.forgetHidden(self.claudeSignInAlert(home))
                self.setUsage(windows, for: account.id, evenIfEmpty: true)
            }
        }
    }

    /// Rollouts only change when Codex writes to them, so each is read again only after it changed.
    private var limitsCache: [URL: (modified: Date, reading: (windows: [UsageWindow], plan: String?, workspace: String?, asOf: Date?)?)] = [:]
    private func cachedCodexLimits(rollout: URL) -> (windows: [UsageWindow], plan: String?, workspace: String?, asOf: Date?)? {
        let modified = (try? rollout.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if let cached = limitsCache[rollout], cached.modified == modified { return cached.reading }
        let reading = readCodexLimits(rollout: rollout)
        limitsCache[rollout] = (modified, reading)
        return reading
    }

    /// Brings Codex cards in line with the Codex app's own list of chats: real title, workspace
    /// account, the Codex project (or "Codex chats"). Chats the app doesn't list (its own helpers)
    /// are hidden. Runs at launch and every minute, so older cards get fixed too.
    func refreshCodexSessions() {
        for i in data.sessions.indices where data.sessions[i].agent == .codex && data.sessions[i].manual != true {
            let s = data.sessions[i]
            let known = data.accounts.first { $0.id == s.accountID }
            let home = s.configDir ?? known?.configDir ?? Paths.home + "/.codex"
            let found = CodexThreads.look(up: s.id, home: home)
            guard let thread = found.thread else {
                // Deleted in the Codex app, unless its list just can't be read or you brought the card back.
                if s.runsIn == .codexApp, s.status == .stopped, found.listIsReadable, s.keepShown != true { data.sessions[i].hidden = true }
                continue
            }
            if thread.isHelper { data.sessions[i].hidden = true; continue }
            if !thread.title.isEmpty, s.renamed != true { data.sessions[i].title = thread.title }
            if s.pickedAccount != true, let known, let workspace = codexWorkspace(transcript: s.transcriptPath),
               let account = data.accounts.first(where: {
                   isCodexAccount($0, business: Store.isBusinessPlan(workspace), email: known.email, configDir: home)
               }) {
                data.sessions[i].accountID = account.id
            }
            guard s.moved != true else { continue }
            // Follow a chat that Codex moved to another project. Otherwise only move cards whose project was made
            // automatically, from the folder name or for loose chats.
            let current = project(s.projectID)
            let automatic = current == nil || current?.name == (s.folder as NSString).lastPathComponent
            if let name = thread.project {
                let movedInCodex = s.codexProject != nil && s.codexProject != name
                data.sessions[i].codexProject = name
                guard automatic || movedInCodex || current?.id == codexChats?.id else { continue }
                data.sessions[i].projectID = codexProject(named: name, folder: s.folder).id
            } else if automatic, CodexThreads.isLooseChat(folder: s.folder) {
                data.sessions[i].projectID = codexChatsProject().id
            }
        }
        // Projects that were made for a single Codex chat folder, or for "/", and now hold nothing.
        let used = Set(data.sessions.compactMap(\.projectID))   // copied first: Swift won't let removeAll read data too
        data.projects.removeAll { p in
            !used.contains(p.id)
                && p.folders.allSatisfy { $0 == "/" || (CodexThreads.isLooseChat(folder: $0) && $0 != Paths.home + "/Documents/Codex") }
                && !p.folders.isEmpty
        }
        save()
    }

    /// The last rate limits in one rollout file (only its tail is read; these files get large).
    private func readCodexLimits(rollout: URL) -> (windows: [UsageWindow], plan: String?, workspace: String?, asOf: Date?)? {
        guard let handle = try? FileHandle(forReadingFrom: rollout) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 200_000 ? size - 200_000 : 0)
        // Decode leniently: the tail can start in the middle of a multi-byte character.
        guard let tail = try? handle.readToEnd() else { return nil }
        return Store.parseCodexLimits(String(decoding: tail, as: UTF8.self))
    }

    /// Reads the last rate_limits entry from the text of a Codex rollout file.
    /// Windows that have already reset are dropped: there is no current number for them.
    static func parseCodexLimits(_ text: String, now: Date = Date()) -> (windows: [UsageWindow], plan: String?, workspace: String?, asOf: Date?)? {
        guard let line = text.split(separator: "\n").last(where: { $0.contains("\"rate_limits\"") }),
              let json = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
              let limits = json["payload"]?["rate_limits"] else { return nil }

        var windows: [UsageWindow] = []
        for key in ["primary", "secondary"] {
            guard let w = limits[key], let used = w["used_percent"]?.number else { continue }
            let name = codexWindowName(minutes: Int(w["window_minutes"]?.number ?? 0))
            var resets = w["resets_at"]?.number.map { Date(timeIntervalSince1970: $0) }
            if resets == nil, let seconds = w["resets_in_seconds"]?.number { resets = now.addingTimeInterval(seconds) }
            if let resets, resets < now { continue }
            windows.append(UsageWindow(name: name, usedPercent: used, resetsAt: resets))
        }
        windows.sort { $0.name == "5-hour" && $1.name != "5-hour" }

        let asOf = json["timestamp"]?.string.flatMap { ISO8601DateFormatter.withFractions.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        let rawPlan = limits["plan_type"]?.string
        return (windows, rawPlan.map(prettyPlan), rawPlan.map { "plan:" + $0 }, asOf)
    }

    /// What a Codex limit is called, from its length. The Free plan has one 30-day limit.
    nonisolated static func codexWindowName(minutes: Int) -> String {
        switch minutes {
        case ...0: "Limit"
        case ...300: "5-hour"
        case (28 * 1440)...: "Monthly"
        case 10080...: "Weekly"
        default: "\(minutes / 60)-hour"
        }
    }

    /// Business, Team, Enterprise and Edu plans are work accounts; Free, Plus and Pro are personal.
    nonisolated static func isBusinessPlan(_ plan: String) -> Bool {
        ["business", "team", "enterprise", "edu"].contains { plan.lowercased().contains($0) }
    }

    /// Antigravity's quota buckets, as its CLI hands them to its status line:
    /// {"gemini-weekly": {"remaining_fraction": 0.93, "reset_time": "2026-07-06T07:50:32Z"}, ...}.
    /// Only the Gemini models count (the Claude and GPT group is left out), shown as "5-hour" and "Weekly".
    nonisolated static func agyWindows(_ quota: JSONValue?) -> [UsageWindow] {
        guard case .object(let buckets)? = quota else { return [] }
        let windows: [UsageWindow] = buckets.keys.compactMap { id in
            let lower = id.lowercased()
            guard !lower.contains("claude"), !lower.contains("gpt") else { return nil }
            let bucket = buckets[id]
            if case .bool(true)? = bucket?["disabled"] { return nil }
            guard let remaining = bucket?["remaining_fraction"]?.number else { return nil }
            let name = lower.contains("week") ? "Weekly"
                : lower.contains("5h") || lower.contains("five") || lower.contains("hour") ? "5-hour" : id
            // An unused window has no real reset time: agy shows 1970, or "now + the window length",
            // which moves every time you look. So a window at 100% remaining gets none.
            let resets = remaining >= 1 ? nil : bucket?["reset_time"]?.string
                .flatMap { ISO8601DateFormatter.withFractions.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
                .flatMap { $0.timeIntervalSince1970 > 86400 ? $0 : nil }
            return UsageWindow(name: name, usedPercent: ((1 - remaining) * 100).rounded(), resetsAt: resets)
        }
        return windows.sorted { ($0.name == "5-hour" ? 0 : 1, $0.name) < ($1.name == "5-hour" ? 0 : 1, $1.name) }
    }

    /// "self_serve_business_prolite" -> "Business Prolite"
    static func prettyPlan(_ raw: String) -> String {
        raw.replacingOccurrences(of: "self_serve_", with: "")
            .split(separator: "_").map { $0.capitalized }.joined(separator: " ")
    }

    /// Rollouts from the newest 7 day folders, most recently written first. Layout is
    /// sessions/YYYY/MM/DD/rollout-….jsonl, and a long session keeps writing to the folder of the day it started.
    private func recentRollouts(in sessionsDir: String) -> [URL] {
        let fm = FileManager.default
        func children(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { !$0.hasPrefix(".") }.sorted(by: >).map { dir.appendingPathComponent($0) }
        }
        let days = children(URL(fileURLWithPath: sessionsDir)).flatMap(children).flatMap(children).prefix(7)
        let files = days.flatMap { day in
            ((try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
        }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return files.sorted { modified($0) > modified($1) }
    }

    /// `asOf` is when the agent read these numbers, which can be before AgentSignal was opened.
    private func setUsage(_ windows: [UsageWindow], for accountID: UUID, asOf: Date = Date(), evenIfEmpty: Bool = false) {
        guard !windows.isEmpty || evenIfEmpty, let i = data.accounts.firstIndex(where: { $0.id == accountID }) else { return }
        data.accounts[i].usage = windows
        data.accounts[i].usageUpdated = Date()
        data.accounts[i].usageAsOf = asOf
        save()
    }

    // MARK: Notifications

    // MARK: Sign-ins that are about to end

    /// How early to warn: two days before.
    static let signInWarning: TimeInterval = 2 * 86400
    /// When each Claude login's sign-in ends (see Online.claudeSignInEnds), by login folder. Codex has no such date
    /// (its expired logins show in Attention when they happen), and Antigravity's sign-in is never read.
    var claudeSignInEnds: [String: Date] = [:]

    /// Looks at the end date at launch and every hour. Inside the last two days it shows in
    /// Attention, and pops up once for that date.
    func checkSignInEnds() {
        let defaults = UserDefaults.standard
        guard Store.setupDone, defaults.object(forKey: "liveClaudeUsageOptIn") as? Bool ?? true
                || defaults.object(forKey: "cloudSessions") as? Bool ?? true else { return }   // what uses the sign-in
        claudeSignInEnds = [:]
        for home in claudeHomes {
            guard let end = Online.claudeSignInEnds(home: home) else { continue }
            claudeSignInEnds[home] = end
            let key = home == Paths.claude ? "signInWarned" : "signInWarned \(home)"
            let stamp = Int(end.timeIntervalSince1970)
            guard end.timeIntervalSinceNow < Store.signInWarning, defaults.integer(forKey: key) != stamp else { continue }   // once per end date
            defaults.set(stamp, forKey: key)
            post(title: "\(claudeSignInName(home)) ends soon",
                 body: "It ends \(end.formatted(.dateTime.weekday().month().day().hour().minute())). Run \(Logins.command("claude auth login", .claude, home: home)) before then.",
                 id: claudeSignInAlert(home).replacingOccurrences(of: " ", with: "-"))
        }
    }

    /// macOS turned AgentSignal's pop-ups off (you said no, or it never asked). Shown in Attention.
    var notificationsBlocked = false { didSet { if !notificationsBlocked { forgetHidden("notifications off") } } }
    /// So the setup window's Allow button can say it worked.
    var notificationsAllowed = false

    /// Asks macOS for pop-ups (it shows its question the first time), and notes if they're blocked.
    /// Runs at launch and every hour, so turning them on in macOS Settings clears the Attention item.
    func askForNotifications() {
        guard Store.inAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            center.getNotificationSettings { settings in
                let blocked = settings.authorizationStatus == .denied
                let allowed = [.authorized, .provisional].contains(settings.authorizationStatus)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    // Written only on a change: every write redraws the views (see Store.data).
                    if self.notificationsBlocked != blocked { self.notificationsBlocked = blocked }
                    if self.notificationsAllowed != allowed { self.notificationsAllowed = allowed }
                }
            }
        }
    }

    /// macOS only lets an app (AgentSignal.app) use notifications. The bare program
    /// (tests, demo copies run from .build) skips them instead of crashing.
    static let inAppBundle = Bundle.main.bundleIdentifier != nil

    /// Shows a pop-up, unless you turned them off in Settings.
    /// The pop-up about long-stopped sessions has two buttons (see AppDelegate).
    static let stoppedCategory = "stopped", showAction = "show", hideAction = "hide"

    private func post(title: String, body: String, id: String, sound: Bool = false, category: String? = nil) {
        guard notificationsEnabled, Store.inAppBundle, UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound ? .default : nil
        if let category { content.categoryIdentifier = category }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Sessions that finished, stopped or started waiting since you last opened the popover.
    /// They put a blue dot on the menu bar icon and on their cards.
    var unread: Set<Session.ID> = []

    /// A pop-up and an unread dot when a session needs you, or stops working (finished or stopped).
    private func notify(_ session: Session, from old: SessionStatus) {
        let wasWorking = old == .working || old == .starting
        // Finished right after a question counts too: you answered it where the agent runs, and it went on.
        let ended = session.status == .finished && (wasWorking || old == .needsYou) || session.status == .stopped && wasWorking
        guard notificationsEnabled else {
            if session.status == .needsYou { askedWhileClosed.insert(session.id) }
            return
        }
        guard session.hidden != true, project(session.projectID)?.hidden != true,
              session.status == .needsYou || ended else { return }
        unread.insert(session.id)
        let body = switch session.status {
        case .needsYou: session.requests?.last?.text ?? "Needs you"
        case .finished: "Finished, ready for review"
        default: "Stopped"
        }
        post(title: "\(session.title) · \(session.agent.displayName)", body: body, id: session.id, sound: session.status == .needsYou)
    }

    // MARK: Saving

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let raw = try? Data(contentsOf: Paths.data) else { return }
        guard let saved = try? decoder.decode(AppData.self, from: raw) else {
            // Unreadable: kept aside instead of being replaced by empty data at the next save.
            let aside = Paths.support.appendingPathComponent("data-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: Paths.data, to: aside)
            return
        }
        data = saved
        // Something in it was left out (see AppData.init), perhaps saved by a newer version: keep the original too.
        let all = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] ?? [:]
        let count = ["projects", "sessions", "accounts"].reduce(0) { $0 + ((all[$1] as? [Any])?.count ?? 0) }
        if count > saved.projects.count + saved.sessions.count + saved.accounts.count {
            try? raw.write(to: Paths.support.appendingPathComponent("data-partly-read-\(Int(Date().timeIntervalSince1970)).json"))
        }
        // Sessions saved before machine names were cleaned up still say "MacBook Pro (38)".
        for i in data.sessions.indices { data.sessions[i].machine = Store.cleanMachineName(data.sessions[i].machine) }
        // Codex accounts used to be one per login folder; now they are one per workspace,
        // found again from Codex's logs. Old-style ones are dropped. One without a workspace is an API key,
        // hasn't had limits yet, or was added by hand: it stays.
        data.accounts.removeAll { $0.agent == .codex && $0.workspace?.hasPrefix("plan:") == false }
        mergeCodexAccounts()
        // Codex helper threads that ran in "/" got cards before they were skipped.
        data.sessions.removeAll { $0.agent == .codex && $0.folder == "/" }
        // The Claude app's placeholder title briefly replaced the folder name.
        for i in data.sessions.indices where ClaudeApp.isPlaceholder(data.sessions[i].title) {
            data.sessions[i].title = (data.sessions[i].folder as NSString).lastPathComponent
        }
    }

    /// Earlier versions kept these two lists in the app's settings; they now live in data.json with the rest.
    func moveListsFromSettings() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "removedSessions") != nil || defaults.object(forKey: "knownClaudeProjectSessions") != nil else { return }
        if let old = defaults.stringArray(forKey: "removedSessions") { rememberRemoved(old.filter { !wasRemoved($0) }) }
        if data.knownClaudeProjects == nil { data.knownClaudeProjects = defaults.stringArray(forKey: "knownClaudeProjectSessions") }
        defaults.removeObject(forKey: "removedSessions")
        defaults.removeObject(forKey: "knownClaudeProjectSessions")
        save()
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(data).write(to: Paths.data, options: .atomic)
    }
}

extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
