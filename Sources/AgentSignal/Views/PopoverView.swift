import SwiftUI

/// The menu bar popover: three views (Agents, Projects, Usage) under one header.
struct PopoverView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage("popoverMode") private var mode = "agents"   // "agents", "projects" or "usage"
    @State private var filter: SessionStatus?
    @State private var selected: Session.ID?
    @State private var popoverWindow: NSWindow?
    @State private var showAllStopped = false
    @State private var showHidden = false
    @State private var dropTarget: UUID?    // the project card a dragged project would land before
    @State private var dropAtEnd = false
    @AppStorage("attentionOpen") private var attentionOpen = true
    @AppStorage("collapsedSections") private var collapsed = ""   // e.g. "WORKING,STOPPED"
    @State private var highlighted: UUID?   // usage card an Attention item pointed to
    @State private var scrollTarget: String?
    @State private var seen: Set<Session.ID> = []   // the unread sessions when the popover opened

    var body: some View {
        VStack(spacing: 0) {
            header
            ViewTabs(mode: $mode)
            if mode == "agents" { filterBar }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        switch mode {
                        case "projects": projectList
                        case "usage": usage
                        default: agentList
                        }
                    }
                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 10)
                    .coordinateSpace(.named("cards"))   // a card's place in the list, whatever the scrolling (see SessionCard)
                }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation { proxy.scrollTo(target, anchor: .center) }
                    scrollTarget = nil
                }
            }
        }
        .frame(width: 420, height: 680)
        .glassBackdrop()
        .foregroundStyle(Theme.text)
        .background(WindowReader { popoverWindow = $0 })
        .onChange(of: selected) { showDetail() }
        .onChange(of: mode) { selected = nil }   // the details belong to a card on the tab you left
        // Opening the popover reads everything: the menu bar dot goes, and the cards that
        // changed keep their dot until the popover closes.
        .onAppear {
            seen = store.unread; store.unread = []
            if let id = store.demoDetail { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { selected = id } }   // demo screenshots
            if let drop = store.demoDrop { dropTarget = drop }
            if !store.markedStopped.isEmpty { showAllStopped = true }
            showSessionFromPopUp()
        }
        .onChange(of: store.sessionToShow) { showSessionFromPopUp() }   // the popover was already open
        .onDisappear { selected = nil; showAllStopped = false; showHidden = false; seen = []; store.markedStopped = []; DetailPanel.shared.hide() }
        // The reminder's Show: every stopped card is listed, with the long-stopped ones outlined.
        .onChange(of: store.showStoppedRequest) {
            mode = "agents"
            showAllStopped = true
            unfold("STOPPED")
            if let first = store.longStopped.first { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { scrollTarget = first.id } }
        }
    }

    /// You clicked a session's pop-up: turns to its card, with the details beside it.
    private func showSessionFromPopUp() {
        guard let id = store.sessionToShow else { return }
        store.sessionToShow = nil
        guard let session = store.data.sessions.first(where: { $0.id == id }), session.hidden != true else { return }
        mode = "agents"
        filter = nil
        showHidden = false
        switch session.status {
        case .needsYou: unfold("NEEDS YOU")
        case .starting, .working: unfold("WORKING")
        case .finished: unfold("FINISHED · READY FOR REVIEW")
        case .stopped: unfold("STOPPED"); showAllStopped = true
        case .untracked: unfold("UNTRACKED")
        }
        // Wait a moment for the list to appear before scrolling to the card.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { scrollTarget = id; selected = id }
    }

    /// Clicking a card opens its details beside the popover; clicking it again closes them.
    private func showDetail() {
        guard let id = selected, let window = popoverWindow else { return DetailPanel.shared.hide() }
        DetailPanel.shared.show(id, store: store, beside: window) { selected = nil }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("AgentSignal").font(.system(size: 13, weight: .semibold))
            UpdateBadge()
            Spacer()
            Menu {
                Button("New session…") { open(tab: "newSession") }
                Button("Track a session by hand…") { open(tab: "manualSession") }
                Button("New project…") { open(tab: "newProject") }
                Button("Add account…") { open(tab: "newAccount") }
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium))
            }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                // The circle goes on the menu itself: a menu drops styling from an image-only label.
                .frame(width: 24, height: 24)
                .glass(Theme.cardRaised, cornerRadius: 12, interactive: true)
                .help("New session, project or account")
            headerButton("arrow.up.left.and.arrow.down.right", help: "Open the full dashboard (⌘O)") { open(tab: nil) }
                .keyboardShortcut("o")
            headerButton("gearshape", help: "Settings") { showSettings() }
            headerButton("power", help: "Quit") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
    }

    private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 24, height: 24)
                .glass(Theme.cardRaised, cornerRadius: 12, interactive: true)
        }
        .buttonStyle(.plain).help(help)
    }

    // The popover sits above other windows, so it closes first: otherwise it covers the one that opens.
    private func showSettings() {
        MenuBarPopover.close()
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }

    private func open(tab: String?) {
        UserDefaults.standard.set(tab, forKey: "mainWindowSheet")
        MenuBarPopover.close()
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    // MARK: Agents view

    private var filterBar: some View {
        HStack(spacing: 4) {
            chip("All", nil)
            chip("Needs you \(store.sessions(status: .needsYou).count)", .needsYou)
            chip("Working \(store.workingSessions.count)", .working)
            chip("Finished \(store.sessions(status: .finished).count)", .finished)
            chip("Stopped \(store.sessions(status: .stopped).count)", .stopped)
            Spacer(minLength: 0)
            trashChip
        }
        .padding(.horizontal, 10).padding(.bottom, 4)
    }

    /// Filter chips take their status color, as in the design. The chosen one gets a border.
    private func chip(_ title: String, _ status: SessionStatus?) -> some View {
        let fg = status.map(Theme.color(for:)) ?? Theme.text
        let bg = Theme.fill(for: status)
        let chosen = filter == status && !showHidden
        return Button(title) { filter = status; showHidden = false }
            .buttonStyle(.plain).font(.system(size: 10, weight: chosen ? .semibold : .regular))
            .lineLimit(1).fixedSize()   // never wrap onto two lines
            .foregroundStyle(fg)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .glass(bg, tint: chosen ? fg.opacity(0.35) : bg.opacity(0.5), cornerRadius: 11, interactive: true)
            .overlay(Capsule().stroke(chosen ? fg.opacity(0.8) : .clear))
    }

    /// Far right of the filter row: the hidden sessions, to bring back or remove for good.
    private var trashChip: some View {
        Button { showHidden.toggle() } label: {
            HStack(spacing: 2) {
                Image(systemName: "trash").font(.system(size: 9.5))
                Text("\(store.hiddenSessions.count)")
            }
            .font(.system(size: 10, weight: showHidden ? .semibold : .regular))
            .lineLimit(1).fixedSize()
            .foregroundStyle(showHidden ? Theme.text : Theme.secondaryText)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .glass(Theme.card, tint: showHidden ? Theme.text.opacity(0.15) : nil, cornerRadius: 11, interactive: true)
            .overlay(Capsule().stroke(showHidden ? Theme.text.opacity(0.7) : .clear))
        }
        .buttonStyle(.plain)
        .help("Hidden sessions. Bring one back or remove it for good.")
    }

    @ViewBuilder private var hiddenList: some View {
        let hidden = store.hiddenSessions
        HStack {
            sectionTitle("HIDDEN", Theme.grey)
            Spacer()
            if !hidden.isEmpty {
                Button("Remove all") { hidden.forEach(store.remove) }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Theme.red)
                    .padding(.top, 6).padding(.trailing, 4)
                    .help("Remove every hidden session from AgentSignal. Your agents' own files are not touched.")
            }
        }
        if hidden.isEmpty {
            Text("Nothing hidden.").font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).padding(8)
        }
        ForEach(hidden.prefix(50)) { s in
            HStack(spacing: 8) {
                AgentIcon(agent: s.agent, runsIn: s.runsIn, account: store.account(s.accountID), size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    Text("\(store.project(s.projectID)?.name ?? "No project") · \(shortAge(s.lastActivity))")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 4)
                SmallButton("Show") { store.setHidden(s, false) }
                Button { store.remove(s) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.red).help("Remove from AgentSignal")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glass(Theme.stoppedCard, cornerRadius: 12)
        }
    }

    @ViewBuilder private var agentList: some View {
        if showHidden { hiddenList } else { liveList }
    }

    @ViewBuilder private var liveList: some View {
        // Snoozed ones go last, dimmed.
        let needs = store.sessions(status: .needsYou).sorted { a, b in
            (store.snoozedUntil(Store.snoozeKey(a)) == nil ? 0 : 1) < (store.snoozedUntil(Store.snoozeKey(b)) == nil ? 0 : 1)
        }
        let working = store.workingSessions
        let finished = store.sessions(status: .finished)
        let stopped = store.sessions(status: .stopped)
        let untracked = store.sessions(status: .untracked)

        let attention = store.attention.sorted { a, b in
            (store.snoozedUntil(Store.snoozeKey(a)) == nil ? 0 : 1) < (store.snoozedUntil(Store.snoozeKey(b)) == nil ? 0 : 1)
        }
        if filter == nil, !attention.isEmpty {
            Button { attentionOpen.toggle() } label: {
                HStack(spacing: 4) {
                    sectionTitle("ATTENTION \(attention.count)", Theme.amber)
                    Spacer()
                    Image(systemName: attentionOpen ? "chevron.down" : "chevron.right").font(.system(size: 10))
                        .foregroundStyle(Theme.secondaryText).padding(.top, 6).padding(.trailing, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if attentionOpen {
                ForEach(attention) { attentionRow($0) }
            }
        }
        if store.sessions.isEmpty {
            EmptyState()
        }
        if filter == nil || filter == .needsYou, !needs.isEmpty {
            foldingTitle("NEEDS YOU", count: needs.count, Theme.amber)
            if isOpen("NEEDS YOU") {
                ForEach(needs) { SessionCard(session: $0, selected: $0.id == selected, unread: seen.contains($0.id), onSelect: select) }
            }
        }
        if filter == nil || filter == .working, !working.isEmpty {
            foldingTitle("WORKING", count: working.count, Theme.blue)
            if isOpen("WORKING") {
                ForEach(working) { SessionCard(session: $0, selected: $0.id == selected, unread: seen.contains($0.id), onSelect: select) }
            }
        }
        if filter == nil || filter == .finished, !finished.isEmpty {
            foldingTitle("FINISHED · READY FOR REVIEW", count: finished.count, Theme.green)
            if isOpen("FINISHED · READY FOR REVIEW") {
                ForEach(finished) { SessionCard(session: $0, selected: $0.id == selected, unread: seen.contains($0.id), onSelect: select) }
            }
        }
        if filter == nil || filter == .stopped, !stopped.isEmpty {
            foldingTitle("STOPPED", count: stopped.count, Theme.grey) {
                Button("Clear") { store.hideStopped() }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                    .padding(.top, 6)
                    .help("Hide all stopped sessions. They come back if you use them again; see Hidden in the main window.")
            }
        }
        if filter == nil || filter == .stopped, !stopped.isEmpty, isOpen("STOPPED") {
            // Only the newest few stopped sessions, unless you ask for all (or filter on Stopped).
            let shown = showAllStopped || filter == .stopped ? Array(stopped.prefix(50)) : Array(stopped.prefix(3))
            ForEach(shown) { SessionCard(session: $0, selected: $0.id == selected, unread: seen.contains($0.id), onSelect: select) }
            if stopped.count > shown.count {
                Button("Show \(stopped.count - shown.count) older stopped") { showAllStopped = true }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 4)
            }
        }
        // Claude app projects: they run in the cloud and nothing reports their status.
        if filter == nil, !untracked.isEmpty {
            foldingTitle("UNTRACKED", count: untracked.count, Theme.grey)
            if isOpen("UNTRACKED") {
                ForEach(untracked) { SessionCard(session: $0, selected: $0.id == selected, unread: false, onSelect: select) }
            }
        }
    }

    private func attentionRow(_ item: Store.AttentionItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.symbol).font(.system(size: 12)).foregroundStyle(Theme.amber).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.text).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.system(size: 10)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if case .longStopped = item.action {
                SmallButton("Show") { store.showLongStopped() }
                    .help("Outline these sessions in the list below. Nothing is hidden.")
                SmallButton("Hide") { store.hideLongStopped() }
                    .help("Hide these sessions. They come back if you use them again.")
            }
            SnoozeButton(key: Store.snoozeKey(item))
            Button { store.hideAttention(item) } label: { Image(systemName: "eye.slash").font(.system(size: 10.5)) }
                .buttonStyle(.plain).foregroundStyle(Theme.secondaryText)
                .help("Hide this. It comes back if things change (for example, after the next reset).")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .glass(Theme.needsYouCard, tint: Theme.amber.opacity(0.12), cornerRadius: 12)
        .opacity(store.snoozedUntil(Store.snoozeKey(item)) == nil ? 1 : 0.6)
        .contentShape(Rectangle())
        .onTapGesture { act(on: item) }
    }

    /// Where an Attention item takes you.
    private func act(on item: Store.AttentionItem) {
        switch item.action {
        case .usage(let id):
            withAnimation(.snappy(duration: 0.2)) { mode = "usage" }
            highlighted = id
            // Wait a moment for the Usage view to appear before scrolling to the card.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { scrollTarget = "usage-\(id)" }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if highlighted == id { highlighted = nil } }
        case .settings:
            showSettings()
        case .trustCodexHooks:
            HookInstaller.trustCodexHooks { _ in }
        case .notificationSettings:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.agentsignal.AgentSignal")!)
        case .longStopped:
            store.showLongStopped()
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func select(_ s: Session) { selected = selected == s.id ? nil : s.id }

    // Folding sections: click a header to hide or show its cards. Remembered between launches.
    private func isOpen(_ title: String) -> Bool { !collapsed.split(separator: ",").contains(Substring(title)) }

    private func unfold(_ title: String) { if !isOpen(title) { toggle(title) } }

    private func toggle(_ title: String) {
        var set = Set(collapsed.split(separator: ",").map(String.init))
        if set.contains(title) { set.remove(title) } else { set.insert(title) }
        withAnimation(.snappy(duration: 0.2)) { collapsed = set.sorted().joined(separator: ",") }
    }

    /// A section header you can click to fold. Folded, it shows how many cards it hides.
    private func foldingTitle(_ title: String, count: Int, _ color: Color,
                              @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        let open = isOpen(title)
        return HStack(spacing: 8) {
            Button { toggle(title) } label: {
                HStack {
                    sectionTitle(open ? title : "\(title) \(count)", color)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            trailing()
            Button { toggle(title) } label: {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryText).padding(.top, 6)
            }
            .buttonStyle(.plain)
        }
        .padding(.trailing, 4)
    }

    private func sectionTitle(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).kerning(0.8).foregroundStyle(color)   // matches capsLabel()
            .padding(.horizontal, 4).padding(.top, 6)
    }

    // MARK: Projects view

    private var projectsWithSessions: [Project] {
        store.orderedProjects   // your own order once you have dragged them, else A to Z
            .filter { !store.sessions(in: $0).isEmpty || ($0.claudeProject == true && $0.hidden != true) }
    }

    @ViewBuilder private var projectList: some View {
        let projects = projectsWithSessions
        if projects.isEmpty { EmptyState() }
        // Drag a card onto another to put it just before that one.
        ForEach(projects) { project in
            ProjectCard(project: project, onSelect: select)
                .overlay(alignment: .top) {
                    if dropTarget == project.id { Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 8).offset(y: -4) }
                }
                .draggable(project.id.uuidString)
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                    store.moveProject(id, before: project.id)
                    return true
                } isTargeted: { over in
                    if over { dropTarget = project.id } else if dropTarget == project.id { dropTarget = nil }
                }
        }
        // Room under the last card to drop a project at the end.
        if projects.count > 1 {
            Color.clear.frame(height: 28).contentShape(Rectangle())
                .overlay(alignment: .top) { if dropAtEnd { Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 8) } }
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                    store.moveProject(id, before: nil)
                    return true
                } isTargeted: { dropAtEnd = $0 }
        }
    }

    // MARK: Usage

    @ViewBuilder private var usage: some View {
        HStack {
            sectionTitle("ACCOUNTS \(store.usageAccounts.count)", Theme.secondaryText)
            Spacer()
            RefreshButton().font(.system(size: 10, weight: .semibold)).padding(.top, 6).padding(.trailing, 4)
        }
        ForEach(store.usageAccounts) { account in
            UsageCard(account: account, compact: true)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.amber, lineWidth: highlighted == account.id ? 2 : 0))
                .id("usage-\(account.id)")
        }
        if store.usageAccounts.isEmpty {
            Text("Accounts appear after the first agent event, or add them in Settings.")
                .font(.system(size: 12)).foregroundStyle(Theme.secondaryText).padding(8)
        }
    }
}

/// The Agents · Projects · Usage switch under the header.
struct ViewTabs: View {
    @Binding var mode: String
    @Namespace private var slider

    var body: some View {
        HStack(spacing: 2) {
            tab("agents", "Agents", "terminal")
            tab("projects", "Projects", "folder")
            tab("usage", "Usage", "gauge.with.dots.needle.33percent")
        }
        .padding(3)
        .background(Theme.track, in: Capsule())
        .overlay(Capsule().stroke(Theme.cardBorder.opacity(0.6)))   // keeps the row visible in light mode
        .padding(.horizontal, 10).padding(.bottom, 6)
    }

    private func tab(_ value: String, _ title: String, _ symbol: String) -> some View {
        let chosen = mode == value
        return Button { withAnimation(.snappy(duration: 0.2)) { mode = value } } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10))
                Text(title).font(.system(size: 11.5, weight: chosen ? .semibold : .medium))
            }
            .foregroundStyle(chosen ? Theme.text : Theme.secondaryText)
            .frame(maxWidth: .infinity).frame(height: 24)
            .background {
                if chosen {
                    Capsule().fill(Theme.cardSelected)
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "tab", in: slider)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct EmptyState: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No agent sessions yet").font(.system(size: 13, weight: .semibold))
            Text("Install the hooks in Settings, then start Claude Code, Codex or Antigravity. Sessions show up here as soon as they report.")
                .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
        }
        .padding(10)
    }
}
