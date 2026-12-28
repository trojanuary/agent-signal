import SwiftUI

/// Your Claude and Codex logins, and a way to add another one, so Business and Personal are followed side by side.
/// Shown in the setup window and in Settings. The sign-in happens in Terminal and your browser, never here.
struct LoginsView: View {
    @Environment(Store.self) private var store
    @State private var logins = Logins.all()   // read from files, so not each time the view redraws
    @State private var message = ""

    var body: some View {
        Text("Use Claude or Codex with more than one account? Give each its own login, and AgentSignal follows them side by side, also when Business and Personal share an email.")
            .font(.callout).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            .onAppear { logins = Logins.all() }
            .onChange(of: store.data.accounts) { logins = Logins.all() }   // a login that comes or goes changes its account
            .onChange(of: store.signingIn) { logins = Logins.all() }
        ForEach(logins, id: \.home) { login in
            row(login, sameAs: logins.first { $0.home != login.home && $0.isSameAccount(as: login) })
        }
        if let new = store.signingIn {
            HStack(alignment: .top, spacing: 12) {
                AgentIcon(agent: new.agent, size: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(new.agent.displayName) · \(new.label): finish signing in").foregroundStyle(Theme.text)
                    Text("Terminal opens your browser. Pick your \(new.label) account or workspace there: the browser may first offer the one you used last. The login shows up here by itself.")
                        .font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button("Open again") { Actions.signIn(new.agent, home: new.home) }
                Button("Cancel") {
                    rmdir(new.home)   // only if it is still empty
                    store.signingIn = nil
                }
            }
        }
        HStack {
            Menu("Add an account") {
                ForEach([AgentKind.claude, .codex], id: \.self) { agent in
                    ForEach(["Business", "Personal"], id: \.self) { label in
                        Button("\(agent.displayName) · \(label)") { signIn(agent, label) }.disabled(!Actions.canSignIn(agent))
                    }
                }
            }
            .fixedSize()
            Spacer()
        }
        ForEach([AgentKind.claude, .codex].filter { !Actions.canSignIn($0) }, id: \.self) { agent in
            Text("To add a \(agent.displayName) account, install \(agent == .claude ? "Claude Code's claude" : "Codex's codex") command first.")
                .font(.callout).foregroundStyle(Theme.secondaryText)
        }
        if !message.isEmpty { Text(message).font(.callout).foregroundStyle(Theme.red) }
    }

    private func row(_ login: Logins.Login, sameAs twin: Logins.Login?) -> some View {
        let account = store.data.accounts.first { $0.agent == login.agent && $0.configDir == login.home && $0.email.lowercased() == login.email.lowercased() }
        let label = login.agent == .claude ? account?.label : nil   // a Codex folder can have a card for each workspace
        let isExtra = login.home != Paths.home + "/." + login.agent.rawValue
        let start = Logins.command(login.agent.rawValue, login.agent, home: login.home)
        let notConnected = login.agent == .claude ? HookInstaller.claudeHomesNotConnected : HookInstaller.isInstalled(.codex) ? HookInstaller.codexHomesNotConnected : []
        return HStack(alignment: .top, spacing: 12) {
            AgentIcon(agent: login.agent, size: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(login.agent.displayName) · \(label ?? (login.isBusiness ? "Business" : "Personal"))").foregroundStyle(Theme.text)
                Text((login.email.isEmpty ? "" : login.email + " · ") + tildePath(login.home)).font(.callout).foregroundStyle(Theme.secondaryText)
                if let twin, isExtra {
                    Text("This is the same account as \(tildePath(twin.home)). Sign in again and pick the other one in your browser.")
                        .font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                } else if isExtra {
                    Text("Start it with \(Text(start).font(.callout.monospaced()))")
                        .font(.callout).foregroundStyle(Theme.secondaryText).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if twin != nil, isExtra {
                Button("Sign in again") { signIn(login.agent, login.isBusiness ? "Personal" : "Business", home: login.home) }
                    .disabled(!Actions.canSignIn(login.agent))
            } else if notConnected.contains(login.home) {
                Button("Connect") {
                    do { try HookInstaller.install(login.agent); message = "" } catch { message = error.localizedDescription }
                    store.attentionVersion += 1
                }
                .disabled(HookInstaller.runsFromTemporaryPlace)
            } else if isExtra {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(start, forType: .string)
                }
                .help("Copy: \(start)")
            }
        }
    }

    private func signIn(_ agent: AgentKind, _ label: String, home: String? = nil) {
        store.startSignIn(agent, label: label, home: home)
        Actions.signIn(agent, home: store.signingIn!.home)
    }
}
