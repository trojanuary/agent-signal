import Foundation

/// Several logins of one agent on this Mac. Claude Code and Codex keep each login in a folder of its own:
/// ~/.claude and ~/.codex, or another one named by CLAUDE_CONFIG_DIR and CODEX_HOME. One folder is signed in
/// to one account at a time, so Business and Personal each need their own, also when they share an email.
/// Everything here reads local files. The sign-in itself happens in Terminal and your browser.
enum Logins {
    struct Login: Equatable {
        var agent: AgentKind
        var home: String
        var email: String
        var isBusiness: Bool

        func isSameAccount(as other: Login) -> Bool {
            agent == other.agent && !email.isEmpty && email.lowercased() == other.email.lowercased() && isBusiness == other.isBusiness
        }
    }

    /// Every Claude and Codex login found on this Mac.
    static func all() -> [Login] {
        let homes = HookInstaller.claudeHomes.map { (AgentKind.claude, $0) } + HookInstaller.codexHomes.map { (AgentKind.codex, $0) }
        return homes.compactMap { read($0.0, home: $0.1) }
    }

    /// The account a folder is signed in to, or nil. (Codex with an API key has no email.)
    static func read(_ agent: AgentKind, home: String) -> Login? {
        let login = LocalLogin.read(agent: agent, configDir: home)
        let signedIn = agent == .claude ? login.email != nil : FileManager.default.fileExists(atPath: home + "/auth.json")
        return signedIn ? Login(agent: agent, home: home, email: login.email ?? "", isBusiness: login.isBusiness) : nil
    }

    /// Where to sign in to another account: ~/.claude-business, or ~/.claude-business-2 when that one has a login.
    /// The very first login goes in the agent's normal folder.
    static func newFolder(for agent: AgentKind, label: String) -> String {
        let normal = Paths.home + "/." + agent.rawValue
        // A ~/.claude without an account can still be in use with an API key, so that one is left alone.
        let unused = agent == .claude ? !FileManager.default.fileExists(atPath: normal) : !HookInstaller.codexHomes.contains(normal)
        if unused { return normal }
        let folder = normal + "-" + label.lowercased()
        return ([folder] + (2...99).map { "\(folder)-\($0)" }).first { read(agent, home: $0) == nil } ?? folder
    }

    /// A command that runs with one login, to show or copy: "CLAUDE_CONFIG_DIR=~/.claude-work claude auth login".
    static func command(_ command: String, _ agent: AgentKind, home: String) -> String {
        if home == Paths.home + "/." + agent.rawValue { return command }
        let short = home.replacingOccurrences(of: Paths.home + "/", with: "~/")
        let isPlain = short.range(of: "^[A-Za-z0-9~/._-]+$", options: .regularExpression) != nil
        return "\(agent == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME")=\(isPlain ? short : Actions.shellQuote(home)) \(command)"
    }
}

/// Reads which login an agent uses, from local files only. Antigravity is never touched:
/// its email is typed in by you, to avoid going anywhere near its credentials.
enum LocalLogin {
    /// `organization` is Claude's: the Claude app files its sessions under the same id.
    static func read(agent: AgentKind, configDir: String) -> (email: String?, isBusiness: Bool, organization: String?) {
        switch agent {
        case .claude:
            guard let raw = FileManager.default.contents(atPath: claudeFile(configDir)),
                  let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let account = json["oauthAccount"] as? [String: Any] else { return (nil, false, nil) }
            let type = account["organizationType"] as? String ?? ""
            return (account["emailAddress"] as? String, type.contains("team") || type.contains("enterprise"), account["organizationUuid"] as? String)
        case .codex:
            // The id_token in auth.json is a JWT; its middle part holds the email and plan.
            guard let raw = try? Data(contentsOf: URL(fileURLWithPath: configDir + "/auth.json")),
                  let json = try? JSONDecoder().decode(JSONValue.self, from: raw),
                  let token = json["tokens"]?["id_token"]?.string else { return (nil, false, nil) }
            let parts = token.split(separator: ".")
            guard parts.count > 1 else { return (nil, false, nil) }
            var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while base64.count % 4 != 0 { base64 += "=" }
            guard let payload = Data(base64Encoded: base64),
                  let claims = try? JSONDecoder().decode(JSONValue.self, from: payload) else { return (nil, false, nil) }
            let plan = claims["https://api.openai.com/auth"]?["chatgpt_plan_type"]?.string ?? ""
            return (claims["email"]?.string, ["team", "business", "enterprise", "edu"].contains { plan.contains($0) }, nil)
        case .agy, .opencode:
            return (nil, false, nil)
        }
    }

    /// Claude Code's own file: ~/.claude.json for the default folder, otherwise <CLAUDE_CONFIG_DIR>/.claude.json.
    static func claudeFile(_ configDir: String) -> String {
        configDir == Paths.claude ? Paths.home + "/.claude.json" : configDir + "/.claude.json"
    }
}
