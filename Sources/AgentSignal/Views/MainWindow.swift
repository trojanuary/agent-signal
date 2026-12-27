import SwiftUI

/// The full window: sidebar (projects, filters, machines, accounts), a session table grouped
/// by project, and usage cards.
struct MainWindow: View {
    @Environment(Store.self) private var store
    @State private var sidebar: SidebarItem? = .all
    @State private var selection: Set<Session.ID> = []
    /// Click a column's title to sort by it (again to turn it round). Rows are sorted inside each project.
    @State private var sortOrder = [KeyPathComparator(\Session.lastActivity, order: .reverse)]
    @SceneStorage("columns") private var columns = TableColumnCustomization<Session>()
    @AppStorage("wrapColumns") private var wrapColumns = ""        // e.g. "folder,account"
    @AppStorage("mainUsageOpen") private var usageOpen = true      // the usage cards under the table
    @AppStorage("mainWindowSheet") private var sheet = ""          // set by the popover's New menu
    @State private var removing: RemoveTarget?
    @State private var renaming: RemoveTarget?   // the project or session being renamed
    @State private var newName = ""

    enum SidebarItem: Hashable { case all, status(SessionStatus), project(UUID), machine(String), account(UUID), hidden }
    enum RemoveTarget: Identifiable { case session(Session), sessions([Session]), project(Project), account(Account)
        var id: String {
            switch self {
            case .session(let s): s.id
            case .sessions(let list): list.map(\.id).joined(separator: ",")
            case .project(let p): p.id.uuidString
            case .account(let a): a.id.uuidString
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebarList.navigationSplitViewColumnWidth(min: 210, ideal: 240)
        } detail: {
            VStack(spacing: 0) {
                table
                usageCards
            }
            .glassWash()
            .toolbar { toolbar }
        }
        .sheet(isPresented: Binding(get: { !sheet.isEmpty }, set: { if !$0 { sheet = "" } })) {
            switch sheet {
            case "newProject": NewProjectSheet()
            case "manualSession": NewSessionSheet(byHand: true)
            case "newAccount": AccountSheet(account: Account(agent: .claude, configDir: Paths.home + "/.claude"), isNew: true)
            default: NewSessionSheet()
            }
        }
        // The long-stopped reminder's "Show them": the Stopped list, with those sessions selected.
        .onChange(of: store.showStoppedRequest) {
            sidebar = .status(.stopped)
            selection = store.markedStopped
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only AgentSignal shows the new name; the agent itself isn't changed.")
        }
        .confirmationDialog("Remove?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { target in
            Button("Remove", role: .destructive) {
                switch target {
                case .session(let s): store.remove(s)
                case .sessions(let list): list.forEach { store.remove($0) }
                case .project(let p): store.remove(p)
                case .account(let a): store.remove(a)
                }
            }
        } message: { target in
            switch target {
            case .session: Text("The session is removed from AgentSignal. The agent itself is not touched.")
            case .sessions(let list): Text("The \(list.count) sessions are removed from AgentSignal. The agents themselves are not touched.")
            case .project(let p): Text("“\(p.name)” and its sessions are removed from AgentSignal. Files on disk are not touched.")
            case .account(let a): Text("“\(a.title)” is removed. It comes back if that login reports again.")
            }
        }
        .frame(minWidth: 900, minHeight: 560)
    }

    // MARK: Renaming (AgentSignal's own names; the agents aren't changed)

    private func startRenaming(_ target: RemoveTarget) {
        switch target {
        case .project(let p): newName = p.name
        case .session(let s): newName = s.title
        case .account(let a): newName = a.label
        case .sessions: return   // one at a time
        }
        renaming = target
    }

    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        switch renaming {
        case .project(let p)?: if var now = store.project(p.id) { now.name = name; store.update(now) }
        case .session(let s)?: store.edit(s.id) { $0.title = name }
        default: break
        }
    }

    // MARK: Sidebar

    /// Laid out like Mail or Finder: projects first, then status views, machines and accounts.
    /// Every row is an icon, a name and (where it helps) a quiet count on the right.
    private var sidebarList: some View {
        List(selection: $sidebar) {
            Section {
                let shown = store.orderedProjects.filter { $0.hidden != true }
                ForEach(shown) { p in
                    row(p.name, p.claudeProject == true ? "cloud" : "folder", Theme.secondaryText, store.sessions(in: p).count, .project(p.id))
                        .contextMenu {
                            Button("Rename…") { startRenaming(.project(p)) }
                            Button("Hide project") { store.setHidden(p, true) }
                            Button("Remove project…", role: .destructive) { removing = .project(p) }
                        }
                }
                // Drag a project up or down to put the lists in your own order.
                .onMove { from, to in
                    guard let moved = from.first.map({ shown[$0].id }) else { return }
                    store.moveProject(moved, before: to < shown.count ? shown[to].id : nil)
                }
                addRow("New Project") { sheet = "newProject" }
            } header: { Text("Projects").capsLabel() }

            Section {
                row("All Sessions", "tray.full", Theme.secondaryText, store.sessions.count, .all)
                row("Needs You", "hand.raised", Theme.amber, store.sessions(status: .needsYou).count, .status(.needsYou), badge: true)
                row("Working", "bolt", Theme.blue, store.sessions.filter { $0.status == .working || $0.status == .starting }.count, .status(.working))
                row("Finished", "checkmark.circle", Theme.green, store.sessions(status: .finished).count, .status(.finished))
                row("Stopped", "stop.circle", Theme.grey, store.sessions(status: .stopped).count, .status(.stopped))
                row("Untracked", "cloud", Theme.grey, store.sessions(status: .untracked).count, .status(.untracked))
                if !store.hiddenSessions.isEmpty {
                    row("Hidden", "eye.slash", Theme.secondaryText, store.hiddenSessions.count, .hidden)
                }
            } header: { Text("Sessions").capsLabel() }

            Section {
                ForEach(Array(Set(store.data.sessions.map(\.machine) + [store.machineName])).sorted(), id: \.self) { m in
                    row(m, machineSymbol(m), Theme.secondaryText, store.sessions.filter { $0.machine == m }.count, .machine(m))
                }
            } header: { Text("Machines").capsLabel() }

            Section {
                ForEach(store.orderedAccounts) { a in
                    HStack(spacing: 8) {
                        AgentIcon(agent: a.agent, account: a, size: 16)
                        Text(a.title).lineLimit(1)
                    }
                    .help(a.email)   // the email on hover keeps the list to one line per account
                    .tag(SidebarItem.account(a.id))
                    .contextMenu {
                        Button("Edit…") { editingAccount = a }
                        Button("Remove account…", role: .destructive) { removing = .account(a) }
                    }
                }
                addRow("Add Account") { sheet = "newAccount" }
            } header: { Text("Accounts").capsLabel() }
        }
        .listStyle(.sidebar)
        .sheet(item: $editingAccount) { AccountSheet(account: $0, isNew: false) }
    }
    @State private var editingAccount: Account?

    /// One sidebar row: a tinted symbol, the name, and a count on the right.
    /// Counts are plain grey numbers, like Mail; only Needs You gets a colored badge, since it wants you.
    private func row(_ title: String, _ symbol: String, _ tint: Color, _ count: Int, _ item: SidebarItem,
                     badge: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            Text(title).lineLimit(1)
            Spacer()
            if badge, count > 0 {
                Text("\(count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.amberStrong, in: Capsule())
            } else if count > 0 {
                Text("\(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .tag(item)
    }

    /// "+ New project" / "+ Add account" as the last row of its section, so the header keeps only macOS's own collapse arrow.
    private func addRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus").frame(width: 18)
                Text(title)
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: Table

    private var filtered: [Session] {
        if sidebar == .hidden { return store.hiddenSessions }
        return store.sessions.filter { s in
            switch sidebar ?? .all {
            case .hidden: false
            case .all: true
            case .status(.working): s.status == .working || s.status == .starting
            case .status(let st): s.status == st
            case .project(let id): s.projectID == id
            case .machine(let m): s.machine == m
            case .account(let id): s.accountID == id
            }
        }
    }

    struct Group: Identifiable {
        let project: Project?
        let sessions: [Session]
        var id: String { project?.id.uuidString ?? "none" }
    }

    private var groups: [Group] {
        let byProject = Dictionary(grouping: filtered, by: \.projectID)
        // Groups keep the sidebar's order (yours once you have dragged projects, else A to Z), with
        // sessions that have no project last, so they don't jump around. Inside a group the rows follow the column you sorted by: newest activity first to start with.
        return byProject.map { Group(project: store.project($0.key), sessions: $0.value.sorted(using: sortOrder + [KeyPathComparator(\Session.lastActivity, order: .reverse)])) }   // ties: newest first
            .sorted {
                let places = Dictionary(uniqueKeysWithValues: store.orderedProjects.enumerated().map { ($1.id, $0) })
                return ($0.project.flatMap { places[$0.id] } ?? .max) < ($1.project.flatMap { places[$0.id] } ?? .max)
            }
    }

    private var table: some View {
        Table(of: Session.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn("Status", value: \.statusRank) { s in StatusLabel(session: s, pill: true) }
                .width(min: 100, ideal: 130).customizationID("status")
            TableColumn("Session", value: \.sortTitle) { s in
                HoverPencil(action: { newName = s.title; renaming = .session(s) }) { cell(s.title, "title").fontWeight(.medium) }
            }
                .width(min: 100, ideal: 200).customizationID("title")
            TableColumn("Agent", value: \.agentLabel) { s in
                HStack(spacing: 6) {
                    AgentIcon(agent: s.agent, runsIn: s.runsIn, size: 16)
                    cell(s.agentLabel, "agent").foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 120).customizationID("agent")
            TableColumn("Account", value: \.accountKey) { s in
                let a = store.account(s.accountID)
                HStack(spacing: 6) {
                    if let a { AccountBadge(business: a.isBusiness).frame(width: 12, height: 12) }
                    cell(a?.label ?? "", "account").foregroundStyle(.secondary).help(a?.email ?? "")   // the email on hover keeps the column short
                }
            }
            .width(min: 80, ideal: 170).customizationID("account")
            TableColumn("Machine", value: \.machine) { s in cell(s.machine, "machine").foregroundStyle(.secondary) }
                .width(min: 70, ideal: 110).customizationID("machine")
            TableColumn("Folder", value: \.folder) { s in
                cell(tildePath(s.folder), "folder", head: true)
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
            }
                .width(min: 100, ideal: 200).customizationID("folder")
            TableColumn("Last activity", value: \.lastActivity) { s in
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    Text(shortAge(s.lastActivity) == "now" ? "now" : "\(shortAge(s.lastActivity)) ago").foregroundStyle(.secondary)
                }
            }
                .width(min: 70, ideal: 80).customizationID("activity")
        } rows: {
            ForEach(groups) { group in
                Section {
                    ForEach(group.sessions) { TableRow($0) }
                } header: {
                    ProjectHeader(project: group.project, sessions: group.sessions,
                                  onRename: { startRenaming(.project($0)) },
                                  onHide: { store.setHidden($0, true) }, onRemove: { removing = .project($0) })
                }
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)   // let the window's wash show through
        .background(QuietTableHeader())     // a quiet header over the wash, not AppKit's grey bar
        .contextMenu(forSelectionType: Session.ID.self) { ids in
            let picked = store.data.sessions.filter { ids.contains($0.id) }
            if picked.count > 1 {
                menu(for: picked)
            } else if let s = picked.first {
                Button("Open") { Actions.open(s) }
                Button("Rename…") { startRenaming(.session(s)) }
                Button("Reveal in Finder") { Actions.reveal(folder: s.folder) }
                if Actions.canResume(s) { Button("Resume") { Actions.resume(s, account: store.account(s.accountID)) } }
                MarkAsButtons(session: s)
                Menu("Move to project") {
                    ForEach(store.data.projects) { p in
                        Button(p.name) { store.edit(s.id) { $0.projectID = p.id } }
                    }
                }
                Divider()
                if sidebar == .hidden {
                    Button("Show again") { store.setHidden(s, false); if let p = store.project(s.projectID) { store.setHidden(p, false) } }
                } else {
                    Button("Hide") { store.setHidden(s, true) }
                }
                Button("Remove session…", role: .destructive) { removing = .session(s) }
            }
        } primaryAction: { ids in
            if let id = ids.first, let s = store.data.sessions.first(where: { $0.id == id }) { Actions.open(s) }
        }
    }

    /// The right-click menu when several rows are selected: each action applies to all of them.
    @ViewBuilder
    private func menu(for picked: [Session]) -> some View {
        let running = picked.filter { [.working, .starting, .needsYou].contains($0.status) }
        let stoppable = picked.filter { $0.status != .stopped && $0.status != .untracked }
        if !running.isEmpty {
            Button("Mark \(running.count) as finished") { running.forEach { store.setStatus($0, .finished) } }
        }
        if !stoppable.isEmpty {
            // Like each card's ■: interrupts a terminal session, otherwise marks it stopped.
            Button("Stop \(stoppable.count)") {
                for s in stoppable { if Actions.canStop(s) { Actions.stop(s) } else { store.setStatus(s, .stopped) } }
            }
        }
        Menu("Move \(picked.count) to project") {
            ForEach(store.data.projects) { p in
                Button(p.name) { for s in picked { store.edit(s.id) { $0.projectID = p.id } } }
            }
        }
        Divider()
        if sidebar == .hidden {
            Button("Show \(picked.count) again") {
                for s in picked { store.setHidden(s, false); if let p = store.project(s.projectID) { store.setHidden(p, false) } }
            }
        } else {
            Button("Hide \(picked.count)") { picked.forEach { store.setHidden($0, true) } }
        }
        Button("Remove \(picked.count) sessions…", role: .destructive) { removing = .sessions(picked) }
    }

    /// A table cell that is either wrapped or shows the end of the text (full text on hover).
    @ViewBuilder
    private func cell(_ text: String, _ column: String, head: Bool = false) -> some View {
        if wrapColumns.split(separator: ",").contains(Substring(column)) {
            Text(text).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(text).lineLimit(1).truncationMode(head ? .head : .tail).help(text)
        }
    }

    // MARK: Usage

    /// Cards wrap onto more rows when the window is narrow, and all have the same height.
    private var usageCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                // Click the title to fold the cards away and give the table the room.
                Button { withAnimation(.snappy(duration: 0.2)) { usageOpen.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: usageOpen ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary).frame(width: 12)
                        Text("Usage by account").capsLabel()
                        if !usageOpen, let top = highestUsage {
                            Text("highest: \(top.0.title) \(Int(top.1.usedPercent))% \(top.1.name.lowercased())")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(usageOpen ? "Hide the usage cards" : "Show the usage cards")
                Spacer()
                Button { store.refreshUsageNow() } label: { Label(!store.refreshing.isEmpty ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise") }
                    .help("Read Codex's logs again and ask for your latest Claude limits")
            }
            if usageOpen {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(store.usageAccounts) { UsageCard(account: $0, minHeight: 78) }
                }
            }
        }
        .padding(12)
    }

    /// The fullest limit of any account, shown next to the folded title.
    private var highestUsage: (Account, UsageWindow)? {
        store.usageAccounts.flatMap { a in a.currentUsage.map { (a, $0) } }.max { $0.1.usedPercent < $1.1.usedPercent }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if Updater.shared.release != nil {
            ToolbarItem(placement: .navigation) { UpdateBadge() }   // beside the window's title
        }
        ToolbarItemGroup {
            Menu {
                ForEach(["title", "agent", "account", "machine", "folder"], id: \.self) { c in
                    Toggle("Wrap \(c.capitalized)", isOn: Binding(
                        get: { wrapColumns.split(separator: ",").contains(Substring(c)) },
                        set: { on in
                            var set = Set(wrapColumns.split(separator: ",").map(String.init))
                            if on { set.insert(c) } else { set.remove(c) }
                            wrapColumns = set.sorted().joined(separator: ",")
                        }))
                }
            } label: { Label("Columns", systemImage: "text.alignleft") }
            Button { sheet = "newProject" } label: { Label("New project", systemImage: "plus") }
                .labelStyle(.titleAndIcon).help("Create a project to group sessions")
            Button { sheet = "newSession" } label: { Label("New session", systemImage: "plus") }
                .labelStyle(.titleAndIcon).help("Start an agent in a folder")
                .buttonStyle(.borderedProminent)
        }
    }
}

/// Project name above its sessions. The remove button only shows on hover, so it isn't hit by accident.
/// The header above each project's rows: folder icon, name, session count, and a small count per status
/// right beside them (the right edge can be off-screen in a wide table),
/// so each group reads as its own block.
struct ProjectHeader: View {
    let project: Project?
    let sessions: [Session]
    let onRename: (Project) -> Void
    let onHide: (Project) -> Void
    let onRemove: (Project) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: project == nil ? "tray" : "folder").foregroundStyle(Theme.secondaryText)
            Text(project?.name ?? "Unsorted").capsLabel(size: 11, color: Theme.text)
                .onTapGesture(count: 2) { if let project { onRename(project) } }
                .help("Double-click to rename")
            Text("\(sessions.count)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Theme.secondaryText.opacity(0.15), in: Capsule())
            ForEach([SessionStatus.needsYou, .working, .finished, .stopped, .untracked], id: \.self) { status in
                let n = sessions.filter { $0.status == status || (status == .working && $0.status == .starting) }.count
                if n > 0 {
                    Label("\(n)", systemImage: Theme.symbol(for: status))
                        .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Theme.color(for: status))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Theme.color(for: status).opacity(0.16), in: Capsule())
                        .help("\(n) \(status.label.lowercased())")
                }
            }
            if hovering, let project {
                Button { onRename(project) } label: { Image(systemName: "pencil") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Rename project")
                Button { onHide(project) } label: { Image(systemName: "eye.slash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide project (it comes back when one of its sessions is active)")
                Button { onRemove(project) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove project")
            }
            Spacer()
        }
        .padding(.top, 10).padding(.bottom, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: Sheets

struct NewProjectSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var folder = ""

    var body: some View {
        Form {
            TextField("Name", text: $name)
            FolderField(folder: $folder)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { store.newProject(named: name, folder: folder.isEmpty ? nil : folder); dismiss() }
                    .disabled(name.isEmpty)
            }
        }
    }
}

/// Start an agent in a terminal, or track one by hand (for things AgentSignal can't see,
/// such as an agent on another machine over SSH or Parsec).
struct NewSessionSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var byHand: Bool
    @State private var agent: AgentKind = .claude
    @State private var accountID: UUID?
    @State private var folder = ""
    // Only for tracking by hand:
    @State private var title = ""
    @State private var projectID: UUID?
    @State private var machine = ""
    @State private var status: SessionStatus = .working
    @State private var note = ""

    init(byHand: Bool = false) { _byHand = State(initialValue: byHand) }

    var body: some View {
        Form {
            Picker("", selection: $byHand) {
                Text("Start it here").tag(false)
                Text("Track by hand").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()

            Picker("Agent", selection: $agent) { ForEach(AgentKind.allCases) { Text($0.displayName).tag($0) } }
            if byHand {
                TextField("Title", text: $title, prompt: Text("What it's working on"))
                Picker("Project", selection: $projectID) {
                    Text("From the folder").tag(UUID?.none)
                    ForEach(store.data.projects) { Text($0.name).tag(Optional($0.id)) }
                }
                TextField("Machine", text: $machine, prompt: Text(store.machineName))
                TextField("Folder", text: $folder, prompt: Text("Path on that machine (optional)"))
                Picker("Status", selection: $status) {
                    ForEach([SessionStatus.working, .needsYou, .finished, .stopped], id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Note", text: $note)
                Text("AgentSignal won't change this one by itself. Update its status from its details card.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Account", selection: $accountID) {
                    Text("Default").tag(UUID?.none)
                    ForEach(store.data.accounts.filter { $0.agent == agent }) { Text("\($0.label) \($0.email)").tag(Optional($0.id)) }
                }
                FolderField(folder: $folder)
                Text("Opens a new terminal window in that folder and starts the agent there.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if byHand {
                    Button("Add") {
                        store.addManualSession(title: title, agent: agent, projectID: projectID, machine: machine,
                                               folder: folder, status: status, note: note)
                        dismiss()
                    }
                    .disabled(title.isEmpty && folder.isEmpty)
                } else {
                    Button("Start") {
                        Actions.newSession(agent: agent, folder: folder, account: store.account(accountID))
                        dismiss()
                    }
                    .disabled(folder.isEmpty)
                }
            }
        }
    }
}

struct AccountSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var account: Account
    let isNew: Bool

    var body: some View {
        Form {
            Picker("Agent", selection: $account.agent) { ForEach(AgentKind.allCases) { Text($0.displayName).tag($0) } }
            TextField("Label", text: $account.label, prompt: Text("Personal, Business…"))
            TextField("Email", text: $account.email)
            TextField("Config folder", text: $account.configDir)
            Text("The folder this login lives in, for example ~/.claude, ~/.codex or ~/.codex-work. Sessions using that folder are counted under this account.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save") {
                    account.configDir = (account.configDir as NSString).expandingTildeInPath
                    store.update(account)
                    dismiss()
                }
            }
        }
    }
}

struct FolderField: View {
    @Binding var folder: String
    var body: some View {
        HStack {
            TextField("Folder", text: $folder)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                if panel.runModal() == .OK, let url = panel.url { folder = url.path }
            }
        }
    }
}

/// A table cell with a rename pencil that shows only while the pointer is on the cell.
private struct HoverPencil<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 4) {
            content
            Button(action: action) { Image(systemName: "pencil").font(.system(size: 10)).foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Rename")
                .opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
