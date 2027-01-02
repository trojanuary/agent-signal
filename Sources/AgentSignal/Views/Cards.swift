import SwiftUI

/// One session in the popover list.
struct SessionCard: View {
    @Environment(Store.self) private var store
    let session: Session
    var selected = false
    var unread = false   // changed since you last opened the popover: a blue dot, like unread mail
    let onSelect: (Session) -> Void
    @State var hovering = false   // not private, so a test can show the buttons
    @State private var confirmRemove = false   // the trash was clicked: its buttons ask Remove or Cancel
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    @State private var movedAt = Date.distantPast   // when the card last moved, or asked something else

    /// Allow and Deny. A click just after the card moved was meant for what was in its place, so it does nothing.
    private func answer(allow: Bool) {
        guard Date().timeIntervalSince(movedAt) > 0.7 else { return }
        store.answer(session, allow: allow)
    }

    /// Saves the name typed after a click on the pencil. From then on the agent's own title no longer replaces it.
    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name != session.title {
            store.edit(session.id) { $0.title = name }
        }
        renaming = false
    }

    var body: some View {
        let account = store.account(session.accountID)
        let marked = store.markedStopped.contains(session.id)   // pointed out by the long-stopped reminder
        VStack(alignment: .leading, spacing: 5) {
            // Top-aligned so the status lines up with the title and the buttons with the chips.
            HStack(alignment: .top, spacing: 8) {
                if unread {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(.trailing, -4)
                        .help("New since you last looked")
                        .frame(maxHeight: .infinity)
                }
                AgentIcon(agent: session.agent, runsIn: session.runsIn, account: account, size: 20)
                    .frame(maxHeight: .infinity)   // stays centered on the card
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if renaming {
                            TextField("Name", text: $newName)
                                .textFieldStyle(.plain).font(.system(size: 12, weight: .semibold))
                                .focused($nameFocused)
                                .onSubmit(rename)
                                .onExitCommand { renaming = false }
                                .onChange(of: nameFocused) { _, focused in if !focused, renaming { rename() } }
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 4))
                        } else {
                            Text(session.title.isEmpty ? store.project(session.projectID)?.name ?? "" : session.title)
                                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            // Only while the pointer is on the card, like its other buttons. It keeps
                            // its place when unseen, so the name doesn't shift.
                            Button {
                                newName = session.title
                                renaming = true
                                DispatchQueue.main.async { nameFocused = true }
                            } label: {
                                Image(systemName: "pencil").font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help("Rename. Your name stays, whatever the agent calls it later.")
                            .opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
                        }
                    }
                    // Where it stands (the Claude app's note after a turn), else what you last asked it,
                    // when that says more than the title does.
                    if let report = session.lastReport, !report.isEmpty {
                        Text(report).font(.system(size: 11)).foregroundStyle(Theme.cardDetail).lineLimit(1)
                            .help("Where it stands: " + report + (session.lastAsk.map { "\nYour latest request: " + $0 } ?? ""))
                    } else if let ask = session.lastAsk, !ask.isEmpty, !ask.hasPrefix(session.title.replacingOccurrences(of: "…", with: "")) {
                        Text(ask).font(.system(size: 11)).foregroundStyle(Theme.cardDetail).lineLimit(1)
                            .help("Your latest request: " + ask)
                    }
                    PlaceChips(machine: session.machine, folder: session.folder)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    // While the pointer is on the card, its buttons take the status's place. A long name
                    // gets shorter to make room, so they never cover it.
                    ZStack(alignment: .trailing) {
                        StatusLabel(session: session).padding(.top, 1).opacity(hovering ? 0 : 1)
                        if hovering { hoverButtons.frame(height: 0) }   // no height, so the card doesn't grow
                    }
                    Spacer(minLength: 0)   // pushes Open down onto the chips row
                    // Open is always there on finished and needs-you cards, on stopped ones only while the
                    // pointer is on them. A snoozed card also shows until when.
                    HStack(spacing: 3) {
                        if snoozed { SnoozeButton(key: Store.snoozeKey(session)) }
                        if session.status == .needsYou || session.status == .finished { openButton }
                        else if !working { openButton.opacity(hovering ? 1 : 0).allowsHitTesting(hovering) }
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)   // as tall as the text column, no taller
            if session.status == .needsYou, let question = session.waitingFor {
                Text(question).font(.system(size: 11.5)).lineLimit(session.pendingDecisionID == nil ? 3 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
            }
            if session.pendingDecisionID != nil {
                HStack(spacing: 6) {
                    SmallButton("Allow", primary: true) { answer(allow: true) }
                    SmallButton("Deny") { answer(allow: false) }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .glass(background, tint: glassTint, cornerRadius: 12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(marked ? Theme.amberStrong : selected ? Theme.selectedBorder : border,
                                                           lineWidth: marked ? 2.5 : selected ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { onSelect(session) }
        .onHover { hovering = $0; if !$0 { confirmRemove = false } }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("cards")).minY } action: { _ in movedAt = Date() }
        .onChange(of: session.requests?.first) { movedAt = Date() }
        .contextMenu {
            Button("Open") { Actions.open(session) }
            Button("Reveal in Finder") { Actions.reveal(folder: session.folder) }
                .disabled(session.folder.isEmpty)   // cloud sessions
            MarkAsButtons(session: session)
            Divider()
            Button("Hide") { store.setHidden(session, true) }
            Button("Remove from list", role: .destructive) { store.remove(session) }
        }
        .opacity(selected ? 1 : snoozed ? 0.6 : session.status == .stopped ? 0.8 : session.status == .untracked ? 0.6 : 1)
    }

    private var openButton: some View {
        pill(openTitle, help: "Open where it runs") { Actions.open(session) }
    }

    /// A click that just misses a button does nothing, instead of opening the card's details.
    private var hoverButtons: some View {
        Group { if confirmRemove { removeButtons } else { actionButtons } }
            .padding(5).contentShape(Rectangle()).onTapGesture {}.padding(-5)
    }

    /// Asked on the card itself, because a dialog closes the popover. Cancel is where the trash was,
    /// so a double click on the trash removes nothing.
    private var removeButtons: some View {
        HStack(spacing: 3) {
            pill("Remove", color: Theme.red, help: "Remove this session from AgentSignal for good. The agent itself is not touched.") {
                store.remove(session)
            }
            pill("Cancel", help: "Keep it") { confirmRemove = false }
        }
    }

    /// Snooze (waiting cards), ✓ finished, ■ stop or ▶ resume, hide, and remove.
    private var actionButtons: some View {
        HStack(spacing: 3) {
            if session.status == .needsYou, !snoozed { SnoozeButton(key: Store.snoozeKey(session)) }
            if working || session.status == .needsYou {
                pill(symbol: "checkmark", help: "Mark as finished") { store.setStatus(session, .finished) }
            }
            // Where AgentSignal can't reach the agent (app and cloud sessions),
            // Stop marks it stopped and Resume opens it.
            if session.status != .stopped && session.status != .untracked {
                if Actions.canStop(session) {
                    pill(symbol: "stop.fill", help: "Stop: interrupts the current turn, like pressing Esc. Nothing is lost.") {
                        Actions.stop(session)
                    }
                } else {
                    pill(symbol: "stop.fill", help: "Mark as stopped. AgentSignal can't stop a session in an app or the cloud; stop it there.") {
                        store.setStatus(session, .stopped)
                    }
                }
            }
            if session.status == .stopped {
                pill(symbol: "play.fill", help: Actions.canResume(session) ? "Resume this conversation in a new terminal" : "Open it to continue there") {
                    if Actions.canResume(session) { Actions.resume(session, account: store.account(session.accountID)) } else { Actions.open(session) }
                }
            }
            pill(symbol: "eye.slash", help: "Hide this session. It comes back when the agent is active in it again.") {
                store.setHidden(session, true)
            }
            pill(symbol: "trash", help: "Remove this session for good. Asks first.") { confirmRemove = true }
        }
        .fixedSize()
    }

    private var snoozed: Bool { session.status == .needsYou && store.snoozedUntil(Store.snoozeKey(session)) != nil }

    private func pill(_ title: String? = nil, symbol: String? = nil, color: Color = Theme.text, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                // Icon-only pills are a bit smaller, so the name and folder get more room.
                if let symbol { Image(systemName: symbol).font(.system(size: title == nil ? 9 : 10.5)) }
                if let title { Text(title) }
            }
            .font(.system(size: 10.5)).lineLimit(1).fixedSize()
            .padding(.horizontal, title == nil ? 5 : 7).padding(.vertical, 2)
            .glass(Theme.button, tint: Theme.pillTint, cornerRadius: 9, interactive: true)
        }
        .buttonStyle(.plain).foregroundStyle(color).help(help)
    }

    private var working: Bool { session.status == .working || session.status == .starting }

    private var openTitle: String {
        [.claudeApp, .codexApp, .antigravityApp].contains(session.runsIn) ? "Open in App" : "Open"
    }

    private var background: Color {
        if selected { return Theme.cardSelected }
        return switch session.status {
        case .needsYou: Theme.needsYouCard
        case .stopped, .untracked: Theme.stoppedCard
        default: Theme.card
        }
    }

    /// On glass, the status shows as a faint tint instead of a fill.
    private var glassTint: Color? {
        // Selection shows as a border, so the status tint stays.
        return switch session.status {
        case .needsYou: Theme.amber.opacity(0.08)   // more turns the card brown and its text hard to read
        case .working, .starting: Theme.blue.opacity(0.10)
        case .finished: Theme.green.opacity(0.08)
        case .stopped, .untracked: nil
        }
    }

    private var border: Color {
        switch session.status {
        case .needsYou: Theme.amberStrong.opacity(0.7)
        case .finished: Theme.green.opacity(0.18)
        default: Theme.text.opacity(0.07)
        }
    }
}

/// The same as the card's ✓ and ■ buttons: for a session you know is done or stopped while the
/// agent didn't say so. A later real signal from the agent still wins. Where AgentSignal can
/// interrupt the session itself (a terminal session), Stop does that instead.
struct MarkAsButtons: View {
    @Environment(Store.self) private var store
    let session: Session
    var body: some View {
        if [.working, .starting, .needsYou].contains(session.status) {
            Button("Mark as finished") { store.setStatus(session, .finished) }
        }
        if Actions.canStop(session) {
            Button("Stop") { Actions.stop(session) }
        } else if session.status != .stopped, session.status != .untracked {
            Button("Mark as stopped") { store.setStatus(session, .stopped) }
        }
    }
}

struct StatusLabel: View {
    @Environment(Store.self) private var store
    let session: Session
    var pill = false   // the main window shows it as a tinted capsule
    var body: some View {
        let outdated = store.isOutdated(session)
        let color = outdated ? Theme.secondaryText : Theme.color(for: session.status)
        HStack(spacing: 4) {
            Image(systemName: Theme.symbol(for: session.status)).font(.system(size: 7))
                .symbolEffect(.pulse, isActive: pill && session.status == .working && !outdated)
            // Redrawn by itself, so the time keeps counting while the window stays open.
            TimelineView(.periodic(from: .now, by: 20)) { _ in Text(Self.text(for: session, outdated: outdated)) }
        }
        .help(outdated ? "This may have changed: AgentSignal can't check \(session.agent.displayName)'s cloud sessions right now. Hold ↻ on its usage card for a hard refresh." : "")
        .font(.system(size: 11, weight: pill ? .medium : .regular))
        .foregroundStyle(color)
        .padding(.horizontal, pill ? 7 : 0).padding(.vertical, pill ? 2 : 0)
        .background(pill ? color.opacity(0.16) : .clear, in: Capsule())
        .fixedSize()
    }

    /// Always "<status> <how long>", e.g. "Working 3m", "Stopped 2h ago". An outdated one was last seen that way: "Working 12h ago".
    static func text(for session: Session, outdated: Bool = false) -> String {
        if outdated {
            let seen = shortAge(session.lastActivity)
            return (session.status == .needsYou ? "Waiting" : session.status.label) + (seen == "now" ? " just now" : " \(seen) ago")
        }
        let age = shortAge(session.status == .stopped ? session.lastActivity : session.statusSince)
        switch session.status {
        case .needsYou: return "Waiting \(age)"
        case .stopped: return age == "now" ? "Stopped now" : "Stopped \(age) ago"
        case .untracked:   // with the time of its cloud sessions' last command here, when the Mac saw one
            return session.lastCommand.map { shortAge($0) == "now" ? "Untracked · now" : "Untracked · \(shortAge($0)) ago" } ?? "Untracked"
        default: return "\(session.status.label) \(age)"
        }
    }
}

/// Machine and folder chips. The folder shows its end; hover shows the whole path.
struct PlaceChips: View {
    let machine: String
    let folder: String
    var body: some View {
        HStack(spacing: 6) {
            chip(symbol: machineSymbol(machine), text: shortMachine(machine), help: "Machine: \(machine)")
                .fixedSize()   // short by now: show it whole, the folder gets the rest
            // Just the folder's name; the full path shows on hover. No folder (cloud sessions), no chip.
            if !folder.isEmpty {
                chip(symbol: "folder", text: (folder as NSString).lastPathComponent, help: "\(machine): \(tildePath(folder))")
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.secondaryText)
    }

    private func chip(symbol: String, text: String, help: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.chipBorder))
        .help(help)
    }
}

/// The moon on an alert or a waiting card: snooze it, so it leaves the menu bar count for a
/// while. Once snoozed it shows until when, and a click wakes it now.
struct SnoozeButton: View {
    @Environment(Store.self) private var store
    let key: String

    var body: some View {
        if let until = store.snoozedUntil(key) {
            Button { store.unsnooze(key) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "moon.zzz.fill")
                    Text(until.formatted(Calendar.current.isDateInToday(until) ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute()))
                }
                .font(.system(size: 10.5)).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 2)
                .glass(Theme.button, tint: Theme.pillTint, cornerRadius: 9, interactive: true)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.secondaryText)
            .help("Snoozed until then: it isn't counted in the menu bar. Click to wake it now.")
        } else {
            Menu {
                Button("For 30 minutes") { store.snooze(key, until: Date().addingTimeInterval(30 * 60)) }
                Button("For 1 hour") { store.snooze(key, until: Date().addingTimeInterval(3600)) }
                Button("For 4 hours") { store.snooze(key, until: Date().addingTimeInterval(4 * 3600)) }
                Button("Until tomorrow morning") { store.snooze(key, until: SnoozeButton.tomorrowMorning()) }
            } label: {
                Image(systemName: "moon.zzz").font(.system(size: 10.5))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Theme.secondaryText)
            .help("Snooze: leave it out of the menu bar count for a while")
        }
    }

    /// The next 9 AM after you sleep: before 5 AM that is today's, later in the day tomorrow's.
    static func tomorrowMorning(now: Date = Date()) -> Date {
        let calendar = Calendar.current
        let stillNight = calendar.component(.hour, from: now) < 5
        let day = stillNight ? now : calendar.date(byAdding: .day, value: 1, to: now)!
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
    }
}

struct SmallButton: View {
    let title: String
    var primary = false
    let action: () -> Void
    init(_ title: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.primary = primary; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: primary ? .semibold : .regular))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(primary ? Color(hex: 0x1C1300) : Theme.text)
                .glass(primary ? Theme.amberStrong : Theme.button, tint: primary ? Theme.amberStrong : Theme.pillTint, cornerRadius: 9, interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// A project in the popover's Projects view.
struct ProjectCard: View {
    @Environment(Store.self) private var store
    let project: Project
    let onSelect: (Session) -> Void
    @State private var open = false   // click the card to list its sessions
    @State private var renaming: String?   // "project" or a session id, while its name is being edited
    @State private var newName = ""
    @State private var hoveredRow: Session.ID?
    @FocusState private var nameFocused: Bool

    var body: some View {
        let sessions = store.sessions(in: project)
        // Two rows, like a session card: icons, name and counts; then machine and folder.
        // Opened, a list of its sessions follows.
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                HStack(spacing: 3) {   // one icon per agent, so two Claude sessions show one Claude icon
                    ForEach(oneEachAgent(sessions)) { s in
                        AgentIcon(agent: s.agent, runsIn: s.runsIn, account: store.account(s.accountID), size: 16)
                            .onTapGesture { onSelect(s) }
                    }
                }
                if renaming == "project" { nameField { var p = project; p.name = $0; store.update(p) } }
                else { Text(project.name).font(.system(size: 12, weight: .semibold)).lineLimit(1) }
                Spacer(minLength: 4)
                pill(sessions, .needsYou, "▲")
                pill(sessions, .working, "●")
                pill(sessions, .finished, "✓")
                pill(sessions, .stopped, "■")
                pill(sessions, .untracked, "☁︎")
                moreButton { projectMenu(sessions) }.help("Rename, hide or remove this project")
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryText)
            }
            if let first = sessions.first { PlaceChips(machine: first.machine, folder: project.folders.first ?? first.folder) }
            else if project.claudeProject == true {
                Label("Claude project, runs in the cloud. No live status.", systemImage: "cloud")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
            }
            if open {
                Divider().padding(.vertical, 2)
                // Oldest first, like the main window, so rows don't jump around.
                ForEach(sessions.sorted { $0.started < $1.started }) { s in
                    HStack(spacing: 6) {
                        AgentIcon(agent: s.agent, runsIn: s.runsIn, account: store.account(s.accountID), size: 14)
                        if renaming == s.id { nameField { name in store.edit(s.id) { $0.title = name } } }
                        else { Text(s.title).font(.system(size: 11.5)).lineLimit(1) }
                        Spacer(minLength: 4)
                        StatusLabel(session: s)
                        moreButton { sessionMenu(s) }.opacity(hoveredRow == s.id ? 1 : 0)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(s) }   // opens its details beside the popover
                    .onHover { hoveredRow = $0 ? s.id : (hoveredRow == s.id ? nil : hoveredRow) }
                    .contextMenu { sessionMenu(s) }
                    .help("Show details")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .glass(Theme.card, cornerRadius: 12)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.2)) { open.toggle() } }
        .contextMenu { projectMenu(sessions) }
    }

    // Right-click the card or a session row, or use its ⋯ button.
    @ViewBuilder private func projectMenu(_ sessions: [Session]) -> some View {
        Button("Rename…") { newName = project.name; renaming = "project" }
        Button("Hide project") { store.setHidden(project, true) }
        Menu("Remove project") {   // a submenu instead of a dialog, which closes the popover
            Button(sessions.isEmpty ? "Remove it" : "Remove it and its \(sessions.count) sessions", role: .destructive) { store.remove(project) }
        }
    }

    @ViewBuilder private func sessionMenu(_ s: Session) -> some View {
        Button("Open") { Actions.open(s) }
        Button("Rename…") { newName = s.title; renaming = s.id }
        MarkAsButtons(session: s)
        Menu("Move to project") {
            ForEach(store.shownProjects.filter { $0.id != project.id }) { p in
                Button(p.name) { store.edit(s.id) { $0.projectID = p.id } }
            }
        }
        Divider()
        Button("Hide") { store.setHidden(s, true) }
        Button("Remove from list", role: .destructive) { store.remove(s) }
    }

    private func moreButton(@ViewBuilder _ items: () -> some View) -> some View {
        Menu { items() } label: { Image(systemName: "ellipsis.circle").font(.system(size: 11)) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Theme.secondaryText)
    }

    /// Edits the name in place; Return saves, Escape cancels. Renaming only changes what AgentSignal shows.
    private func nameField(save: @escaping (String) -> Void) -> some View {
        TextField("Name", text: $newName)
            .textFieldStyle(.roundedBorder).font(.system(size: 11.5))
            .focused($nameFocused).onAppear { nameFocused = true }
            .onSubmit {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { save(name) }
                renaming = nil
            }
            .onExitCommand { renaming = nil }
    }

    /// The newest session of each agent, at most three.
    private func oneEachAgent(_ sessions: [Session]) -> [Session] {
        var seen = Set<AgentKind>()
        return Array(sessions.filter { seen.insert($0.agent).inserted }.prefix(3))
    }

    @ViewBuilder
    private func pill(_ sessions: [Session], _ status: SessionStatus, _ mark: String) -> some View {
        let n = sessions.filter { $0.status == status || (status == .working && $0.status == .starting) }.count
        if n > 0 {
            Text("\(mark) \(n)").font(.system(size: 10.5)).lineLimit(1).fixedSize()
                .foregroundStyle(Theme.color(for: status))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Theme.fill(for: status), in: Capsule())
                .help("\(n) \(status.label.lowercased())")
        }
    }
}

/// Usage for one account: one line per limit window it has (5-hour, Weekly, Monthly).
struct UsageCard: View {
    @Environment(Store.self) private var store
    let account: Account
    var compact = false
    var minHeight: CGFloat = 0   // the main window gives all cards the same height
    @State private var editingAgy = false
    @AppStorage("agyUsage") private var agyUsage = false
    @AppStorage("liveClaudeUsageOptIn") private var liveClaudeUsage = true
    @AppStorage("cloudSessions") private var cloudSessions = true
    @AppStorage("codexCloudSessions") private var codexCloudSessions = false
    @State private var askingAccess = false

    var body: some View {
        let signedInInstead = store.workspaceSignedInInstead(of: account)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AgentIcon(agent: account.agent, account: account, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    // Skip the plan when the title already ends with it (no "Business  Business").
                    (Text(account.title).font(.system(size: 12, weight: .semibold))   // like the project titles
                        + Text(account.plan.flatMap { account.title.hasSuffix($0) ? nil : "  \($0)" } ?? "").font(.system(size: 11)).foregroundColor(Theme.secondaryText))
                        .lineLimit(1)
                    if !account.email.isEmpty {
                        Text(account.email).font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                            .lineLimit(1).truncationMode(.middle).help(account.email)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 3) {
                    // How fresh the numbers are (Codex only reports limits when you send a message).
                    if let asOf = account.usageAsOf, !account.currentUsage.isEmpty {
                        Text("as of \(asOfText(asOf))")
                            .font(.system(size: 9.5)).foregroundStyle(Theme.secondaryText).lineLimit(1).fixedSize()
                    }
                    HStack(spacing: 6) {
                        if account.agent == .agy { agyButtons }
                        RefreshButton(agent: account.agent)
                    }
                }
            }
            if account.agent == .claude {
                let limitsWait = store.claudeUsagePaused.contains(account.configDir), cloudWaits = store.cloudPaused.contains(account.configDir)
                if store.claudeSignInExpired.contains(account.configDir) {
                    Label("Claude Code's sign-in has expired, so these numbers can't update. Hold ↻ for a hard refresh, or run \(Logins.command("claude", .claude, home: account.configDir)) once in Terminal and click ↻.",
                          systemImage: "exclamationmark.triangle")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                } else if limitsWait || cloudWaits {
                    let waiting = !cloudWaits ? "Limits" : !limitsWait ? "Cloud sessions" : "Limits and cloud sessions"
                    Text("\(waiting) update again the next time Claude Code runs in Terminal\(account.configDir == Paths.claude ? "" : " with this login"), or hold ↻ for a hard refresh.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let signedInInstead {
                signInBanner(signedInInstead)
            } else if account.agent == .codex, store.codexCloudSkipped, !codexCloudSessions {
                codexCloudBanner
            }
            if signedInInstead == nil, let problem = store.hardRefreshProblems[account.configDir] {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if account.currentUsage.isEmpty, accessAsk {
                accessBanner
            } else if account.currentUsage.isEmpty, signedInInstead == nil {
                Text(account.agent == .agy ? "Click ↻ to ask agy (runs agy -p /usage). It also fills in by itself while you use agy in a terminal."
                     : account.agent == .claude ? "No current numbers yet. Click ↻ to fetch them (Settings → Live Claude usage must be on)."
                     : account.usageAsOf == nil ? "No limit data yet." : "No recent use on this login, so no current numbers.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(account.currentUsage, id: \.name) { w in
                HStack(spacing: 8) {
                    Text(w.name).capsLabel().lineLimit(1).frame(width: 92, alignment: .leading)   // fits "WEEKLY FABLE"
                    ProgressBar(value: w.usedPercent / 100, color: w.nearlyFull ? Theme.amberStrong : Theme.usageColor(account.agent), pace: w.evenPace())
                        .help(w.evenPace().map { "The mark is where you'd be using the limit evenly: \(Int(($0 * 100).rounded()))%" } ?? "")
                    Text("\(w.percent)%").frame(width: 36, alignment: .trailing).monospacedDigit()
                    Group {
                        if let out = w.runsOut(), let resets = w.resetsAt {
                            // On track to run out before the reset: say when, instead of the reset time.
                            Text("out in \(timeLeft(until: out))").foregroundStyle(Theme.amber)
                                .help("At this pace it runs out before it resets \(resetText(resets))")
                        } else {
                            // No reset time means the window already reset since you last used it.
                            Text(w.resetsAt.map { "resets \(resetText($0))" } ?? "no recent use").foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .lineLimit(1).fixedSize()
                    .frame(minWidth: 92, alignment: .trailing)   // fits "resets Wed 10 PM", so every bar ends at the same place
                }
                .font(.system(size: 10.5))
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .padding(compact ? 9 : 12)
        .glass(Theme.card, tint: Theme.card, cornerRadius: 12)   // tinted, so a bright window behind can't turn it white
        .contentShape(Rectangle())
        // Hold a card and move it: the others make room as it passes over them.
        .onDrag {
            store.draggedAccount = account.id
            return NSItemProvider(object: account.id.uuidString as NSString)
        } preview: {
            // Just the name: a copy of the whole card is see-through and hard to read over the others.
            HStack(spacing: 8) {
                AgentIcon(agent: account.agent, account: account, size: 18)
                Text(account.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            }
            .padding(9)
            .background(Theme.cardSelected, in: RoundedRectangle(cornerRadius: 12))
        }
        .dropDestination(for: String.self) { _, _ in
            store.draggedAccount = nil
            return true
        } isTargeted: { over in
            guard over, let dragged = store.draggedAccount else { return }
            withAnimation(.snappy(duration: 0.2)) { store.moveAccount(dragged, to: account.id) }
        }
    }

    /// The numbers are missing because you haven't allowed the check that fetches them.
    private var accessAsk: Bool {
        switch account.agent {
        case .agy: !agyUsage
        case .claude: !liveClaudeUsage
        default: false
        }
    }

    /// After a hard refresh with "Codex cloud sessions" off: says so, and what turning it on means.
    private var codexCloudBanner: some View {
        HStack(spacing: 8) {
            Text("Cloud sessions weren't checked: Codex cloud sessions is off. It sends your Codex login to OpenAI's server in a way OpenAI doesn't document, so there may be some account risk.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Turn on") {
                cloudSessions = true   // the Codex switch needs this one
                codexCloudSessions = true
                store.fetchCloudSessions(now: true)
            }
            .controlSize(.small)
        }
        .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
    }

    /// "Antigravity: Allow usage access to show this agent's limits." Allow… opens the
    /// "Show agent usage?" prompt, which says what each check does and its risk.
    private var accessBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text("\(account.agent.displayName): Allow usage access to show this agent's limits.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Allow…") { askingAccess = true }.controlSize(.small)
                .popover(isPresented: $askingAccess) {
                    UsageAccessPrompt(agents: [account.agent]) { askingAccess = false }.environment(store)
                }
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Theme.amber)
        .padding(8)
        .background(Theme.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.amber.opacity(0.35)))
    }

    /// This Mac's Codex is signed in to your other workspace. A second login folder keeps both up to date, each on its own card.
    private func signInBanner(_ other: String) -> some View {
        let isBusiness = account.workspace.map(Store.isBusinessPlan) ?? account.isBusiness
        let home = Logins.newFolder(for: .codex, label: isBusiness ? "Business" : "Personal")
        let command = "mkdir -p \(home.replacingOccurrences(of: Paths.home, with: "~")) && \(Logins.command("codex login", .codex, home: home))"
        return HStack(spacing: 8) {
            Text("Codex on this Mac is signed in to \(other), so limits and cloud sessions here can't update. To follow both, run the sign-in command in Terminal and pick this account.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .controlSize(.small).help("Copy: \(command)")
        }
        .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
    }

    /// Antigravity: open its own app to look at the quota, and type the numbers in here.
    private var agyButtons: some View {
        HStack(spacing: 6) {
            Button { Actions.activate(bundleID: RunsIn.antigravityApp.bundleID!) } label: { Image(systemName: "arrow.up.forward.app") }
                .help("Open Antigravity to check your quota")
            Button { editingAgy = true } label: { Image(systemName: "pencil") }
                .help("Type in your Antigravity usage")
                .popover(isPresented: $editingAgy) { AgyUsageEditor(account: account) }
        }
        .buttonStyle(.plain).foregroundStyle(Theme.secondaryText)
    }
}

/// ↻ that spins while a refresh is under way.
/// ↻ for one agent's card, or (agent nil) for all of them. Hold or right-click it for a hard refresh.
struct RefreshButton: View {
    @Environment(Store.self) private var store
    var agent: AgentKind? = nil
    var body: some View {
        let spinning = agent.map { store.refreshing.contains($0) } ?? !store.refreshing.isEmpty
        let icon = Image(systemName: "arrow.clockwise")
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(spinning ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: spinning)
        Group {
            if agent == .agy {
                Button { store.refreshUsageNow(.agy) } label: { icon }
                    .help("Refresh Antigravity usage now. This already runs agy, so it has no hard refresh")
            } else {
                Menu { HardRefreshItem(agent: agent) } label: { icon } primaryAction: { store.refreshUsageNow(agent) }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .contextMenu { HardRefreshItem(agent: agent) }
                    .help("Refresh \(agent?.displayName ?? "all") usage now. Hold or right-click for a hard refresh")
            }
        }
        .buttonStyle(.plain).foregroundStyle(spinning ? Theme.text : Theme.secondaryText)
        .disabled(spinning)
    }
}

/// "Hard refresh" in the menu of a refresh button, with what it runs on a second line.
struct HardRefreshItem: View {
    @Environment(Store.self) private var store
    var agent: AgentKind? = nil
    var body: some View {
        Button { store.hardRefresh(agent) } label: { Text(AttributedString("Hard refresh\n") + whatItRuns) }
    }

    /// Small text with the commands in a code font. It's one styled text, because right-click menus only show a button's first Text.
    private var whatItRuns: AttributedString {
        let commands = switch agent {
            case .claude: ["claude"]
            case .codex: ["codex"]
            default: ["claude", "codex"]
        }
        var line = AttributedString("Runs empty \(commands.joined(separator: " and ")) once in the background")
        line.font = .system(size: 11)
        for command in commands { line[line.range(of: command)!].font = .system(size: 11, design: .monospaced) }
        return line
    }
}

struct ProgressBar: View {
    let value: Double
    let color: Color
    /// Where usage would be if spread evenly over the window (0 to 1): drawn as a small tick.
    var pace: Double? = nil
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Theme.track)
                RoundedRectangle(cornerRadius: 3).fill(color)
                    .frame(width: geo.size.width * min(max(value, 0), 1))
                if let pace {
                    Capsule().fill(Theme.text.opacity(0.8))
                        .frame(width: 2, height: 10)
                        .offset(x: geo.size.width * min(max(pace, 0), 1) - 1)
                }
            }
        }
        .frame(height: 6)
    }
}

/// Hand-entered Antigravity usage, for when you only use the desktop app. Nothing is fetched.
/// Antigravity has a 5-hour and a Weekly limit; each is set on its own.
struct AgyUsageEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let account: Account
    @State private var window = "Weekly"
    @State private var percent = ""
    @State private var resets = Date().addingTimeInterval(7 * 86400)

    var body: some View {
        Form {
            Picker("Limit", selection: $window) {
                Text("5-hour").tag("5-hour")
                Text("Weekly").tag("Weekly")
            }
            .onChange(of: window) { load() }
            TextField("Used %", text: $percent)
            DatePicker("Resets", selection: $resets)
            HStack {
                Button("Clear") { save(nil) }
                Spacer()
                Button("Save") { save(Double(percent)) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 280)
        .onAppear { load() }
    }

    private func load() {
        let w = account.usage.first { $0.name == window }
        percent = w.map { String($0.percent) } ?? ""
        if let r = w?.resetsAt { resets = r }
    }

    /// Changes only the chosen limit; the other one stays as it was.
    private func save(_ value: Double?) {
        var a = account
        a.usage.removeAll { $0.name == window || $0.name == "Quota" }   // "Quota" was the old single entry
        if let value { a.usage.append(UsageWindow(name: window, usedPercent: value, resetsAt: resets)) }
        a.usage.sort { $0.name < $1.name }   // "5-hour" before "Weekly"
        a.usageUpdated = Date()
        a.usageAsOf = Date()
        store.update(a)
        dismiss()
    }
}
