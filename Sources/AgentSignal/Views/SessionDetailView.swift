import SwiftUI

/// The card that slides out beside the popover when you click a session:
/// rename it, move it to a project, change the account, add a note, and act on it.
struct SessionDetailView: View {
    @Environment(Store.self) private var store
    let sessionID: Session.ID
    let onClose: () -> Void
    @State private var confirmRemove = false

    private static let field = Theme.field
    private static let fieldBorder = Theme.fieldBorder

    var body: some View {
        if let session = store.data.sessions.first(where: { $0.id == sessionID }) {
            content(session)
                .padding(12)
                .frame(width: 320, alignment: .leading)
                .clipped()
                .background(Theme.popoverBackground, in: RoundedRectangle(cornerRadius: 16))   // solid, so it reads in light mode too
                .foregroundStyle(Theme.text)
                .font(.system(size: 11.5))
        }
    }

    private func content(_ session: Session) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentIcon(agent: session.agent, runsIn: session.runsIn, account: store.account(session.accountID), size: 18)
                TextField("Title", text: binding(session, \.title)).textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                StatusLabel(session: session)
                HStack(spacing: 9) {
                Button { store.setHidden(session, true); onClose() } label: { Label("Hide", systemImage: "eye.slash") }
                    .help("Hide from the list. It comes back when the agent is active in it again.")
                Button { confirmRemove = true } label: { Label("Remove", systemImage: "trash") }
                    .foregroundStyle(Theme.red).help("Remove this session from the list")
                Button(action: onClose) { Label("Close", systemImage: "xmark") }.help("Close")
                }
                .buttonStyle(.plain).labelStyle(.iconOnly).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
            }

            labeled("Project") {
                Menu {
                    ForEach(store.shownProjects) { p in Button(p.name) { set(session, \.projectID, p.id) } }
                } label: { menuField(store.project(session.projectID)?.name ?? "None") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            }
            labeled("Account") {
                Menu {
                    ForEach(store.data.accounts.filter { $0.agent == session.agent }) { a in
                        Button(accountText(a)) { set(session, \.accountID, a.id) }
                    }
                } label: { menuField(store.account(session.accountID).map(accountText) ?? "None") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            }

            if session.manual == true {
                labeled("Status (tracked by hand)") {
                    Menu {
                        ForEach([SessionStatus.working, .needsYou, .finished, .stopped], id: \.self) { st in
                            Button(st.label) { store.setStatus(session, st) }
                        }
                    } label: { menuField(session.status.label) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                }
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                if !session.folder.isEmpty { info("Folder", tildePath(session.folder)).help(session.folder) }   // cloud sessions have none
                info("Machine", session.machine)
                info("Last active", "\(shortAge(session.lastActivity)) · started " + (shortAge(session.started) == "now" ? "just now" : "\(shortAge(session.started)) ago"))
                info("Runs in", session.runsIn.label + (session.tty.map { " · \($0.replacingOccurrences(of: "/dev/", with: ""))" } ?? ""))
            }

            if let report = session.lastReport, !report.isEmpty {
                labeled("Where it stands") {
                    Text(report).font(.system(size: 11.5)).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let ask = session.lastAsk, !ask.isEmpty {
                labeled("Latest request") {
                    Text(ask).font(.system(size: 11.5)).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            labeled("Note") {
                TextField("Add a note", text: binding(session, \.note), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(Self.field, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Self.fieldBorder))
            }

            if confirmRemove {
                HStack(spacing: 6) {
                    Text("Remove from the list? The agent itself is not touched.").foregroundStyle(Theme.secondaryText)
                    Spacer()
                    button("Cancel") { confirmRemove = false }
                    button("Remove", fg: Theme.dangerText, bg: Theme.dangerFill) { store.remove(session); onClose() }
                }
            } else {
                HStack(spacing: 6) {
                    button([.claudeApp, .codexApp, .antigravityApp].contains(session.runsIn) ? "Open in App" : "Open") { Actions.open(session) }
                    if !session.folder.isEmpty { button("Reveal in Finder") { Actions.reveal(folder: session.folder) } }
                    // For a session still shown as working that you know is done (the agent may have
                    // ended without telling AgentSignal). Hand-tracked sessions have their own Status menu.
                    if session.manual != true, [.working, .starting, .needsYou].contains(session.status) {
                        Menu {
                            Button("Finished") { store.setStatus(session, .finished) }
                            Button("Stopped") { store.setStatus(session, .stopped) }
                        } label: {
                            Text("Mark as…").lineLimit(1).fixedSize().padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Theme.button, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("Mark this session finished or stopped yourself. A new event from the agent still wins.")
                    }
                    if Actions.canStop(session) {
                        button("■ Stop", fg: Theme.dangerText, bg: Theme.dangerFill) { Actions.stop(session) }
                            .help("Interrupts the current turn, like pressing Esc. Nothing is lost.")
                    }
                    if Actions.canResume(session) {
                        button("▶ Resume", fg: Theme.goText, bg: Theme.goFill) {
                            Actions.resume(session, account: store.account(session.accountID))
                        }
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func accountText(_ a: Account) -> String {
        a.email.isEmpty ? a.label : "\(a.label) (\(a.email))"
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).capsLabel()
            content()
        }
    }

    /// A dark field with a chevron, like the design's dropdowns (instead of the native blue picker).
    private func menuField(_ text: String) -> some View {
        HStack {
            Text(text).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(Self.field, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Self.fieldBorder))
        .foregroundStyle(Theme.text)
        .contentShape(Rectangle())
    }

    private func info(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).capsLabel().lineLimit(1).frame(width: 80, alignment: .leading)
            Text(value).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func button(_ title: String, fg: Color = Theme.text, bg: Color = Theme.button, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(1).fixedSize().padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(fg).background(bg, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: Editing

    /// Edits go straight into the store, so live status updates are never overwritten.
    private func set<T>(_ session: Session, _ keyPath: WritableKeyPath<Session, T>, _ value: T) {
        store.edit(session.id) { $0[keyPath: keyPath] = value }
    }

    private func binding<T>(_ session: Session, _ keyPath: WritableKeyPath<Session, T>) -> Binding<T> {
        Binding(get: { session[keyPath: keyPath] }, set: { set(session, keyPath, $0) })
    }
}
