import XCTest
@testable import AgentSignal

/// People with more than one Claude and Codex account: Business and Personal, with the same email or different ones.
/// Each login has its own folder. Anthropic is the fake server from FakeLoginTests: it answers by the token it gets.
@MainActor
final class SeveralAccountsTests: ReplayTestCase {
    private static let switches = ["liveClaudeUsageOptIn", "liveCodexUsage", "cloudSessions", "codexCloudSessions", "signInWarned"]
    private var work: String { Paths.home + "/.claude-business" }

    /// What Anthropic has for each token: the weekly limit used, and the cloud sessions.
    private var weekly: [String: Int] = [:]
    private var cloudOf: [String: [String]] = [:]
    private var refused: Set<String> = []

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            Self.switches.forEach(UserDefaults.standard.removeObject)
            UserDefaults.standard.set(true, forKey: "setupDone")
            Online.offline = false
            Online.lastRequest = [:]
            Online.backoffUntil = [:]
            FakeServer.reset()
            Online.session = Online.makeSession(protocols: [FakeServer.self])
            answer()
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            Online.session.invalidateAndCancel()
            Online.session = Online.makeSession()
            (Self.switches + ["signInWarned \(work)"]).forEach(UserDefaults.standard.removeObject)
        }
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        super.tearDown()
    }

    // MARK: Two logins side by side

    /// One email with a Max plan and a Team seat. Each login shows its own limits and cloud sessions, minute after
    /// minute and after a restart, and neither one's list stops the other's sessions.
    func test_businessAndPersonalWithTheSameEmail() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@example.com", business: true, token: "b")
        weekly = ["p": 20, "b": 70]
        cloudOf = ["p": ["Side project"], "b": ["Work task"]]
        store.discoverAccounts(); tick()
        XCTAssertEqual(claudes, ["Business me@example.com", "Personal me@example.com"])

        for _ in 1...3 {
            aMinuteLater(); tick()
            online()
            expect("Side project: working", "Work task: working")
            XCTAssertEqual(used, ["Business 70", "Personal 20"])
            XCTAssertEqual(account(of: "Side project"), "Personal")
            XCTAssertEqual(account(of: "Work task"), "Business")
            restart()
        }
        XCTAssertEqual(organizations, ["org-p", "org-b"], "each list is asked for its own organization")
        XCTAssertEqual(store.data.accounts.count, 2)

        cloudOf["b"] = []   // archived at work
        aMinuteLater(); online()
        expect("Side project: working", "Work task: stopped")
    }

    /// Two different emails, both Personal: alerts name the email, so you know which one is nearly used up.
    func test_twoPersonalAccountsAreToldApart() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(Paths.home + "/.claude-personal", "other@example.com", token: "o")
        weekly = ["p": 20, "o": 90]
        store.discoverAccounts(); tick(); online()
        XCTAssertEqual(claudes, ["Personal me@example.com", "Personal other@example.com"])
        XCTAssertEqual(store.attention.map(\.text), ["Claude · Personal (other@example.com): Weekly 90% used"])
    }

    /// In your browser you picked the account you already had. Both folders show the same numbers, its cloud session
    /// gets one card, and that card doesn't jump between them.
    func test_theSameAccountTwice() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@example.com", token: "p")
        weekly = ["p": 20]
        cloudOf = ["p": ["Side project"]]
        store.discoverAccounts(); tick(); online()
        let first = card("Side project")?.accountID
        for _ in 1...3 { aMinuteLater(); online(); XCTAssertEqual(card("Side project")?.accountID, first) }
        expect("Side project: working")
        let logins = Logins.all()
        XCTAssertTrue(logins.count == 2 && logins[0].isSameAccount(as: logins[1]), "the setup window says so")
    }

    /// You only have a second folder; ~/.claude was never made.
    func test_onlyASecondFolder() throws {
        signIn(work, "me@company.com", business: true, token: "b")
        weekly = ["b": 5]
        store.discoverAccounts(); tick(); online()
        XCTAssertEqual(used, ["Business 5"])
        try HookInstaller.install(.claude)
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.claude), "no folder is made for a login you don't have")
    }

    /// Terminal sessions of both logins, in the same project.
    func test_terminalSessionsGoWithTheirLogin() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b")
        store.discoverAccounts()
        claude("UserPromptSubmit", "s1", ask: "Mine")
        hook(.claude, "UserPromptSubmit", "s2", folder: "/work/app", ask: "Theirs", configDir: work)
        tick(); restart(); tick()
        XCTAssertEqual(account(of: "s1"), "Personal")
        XCTAssertEqual(account(of: "s2"), "Business")
        XCTAssertEqual(project(of: "s1"), project(of: "s2"))
    }

    /// The Claude app is signed in to Business while ~/.claude is Personal: its sessions and project threads are Business.
    func test_theClaudeAppIsSignedInToTheOther() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@example.com", business: true, token: "b")
        store.discoverAccounts()
        let at = Date().timeIntervalSince1970 * 1000
        TestEnv.write(#"{"sessionId":"local_a1","cliSessionId":"a1","cwd":"/work/app","title":"In the app","lastActivityAt":\#(at)}"#,
                      to: ClaudeApp.codeFolder + "/acct/org-b/local_a1.json")
        TestEnv.write(#"{"entries":[{"sessionId":"cse_t1","folders":["/Users/me/Launch"]}]}"#, to: ClaudeApp.coworkFolder + "/acct/org-b/remote-session-spaces.json")
        let answers = FakeServer.answers
        FakeServer.answers = { request in
            guard request.url?.path == "/v1/code/sessions/cse_t1" else { return answers(request) }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer b" else { return (404, "{}") }
            return (200, #"{"response_shape":{"id":"cse_t1","title":"Plan the launch","worker_status":"running","last_event_at":"\#(self.isoTime(in: 0))"}}"#)
        }
        for _ in 1...2 {
            aMinuteLater(); tick(); online()
            expect("In the app: working", "Plan the launch: working")
            XCTAssertEqual(account(of: "a1"), "Business")
            XCTAssertEqual(account(of: "cse_t1"), "Business")
        }
    }

    // MARK: Claude and Codex, both with Business and Personal

    /// Four logins with two emails. Every card has its own numbers, every cloud and terminal session its own account,
    /// also after restarts, and no login is sent to the other company.
    func test_claudeAndCodexBusinessAndPersonalAtOnce() {
        fourLogins()
        for _ in 1...3 {
            aMinuteLater(); tick(); online(); codexOnline()
            XCTAssertTrue(waitFor { self.codexes == ["Business me@company.com 30", "Personal me@example.com 55"] }, "\(codexes)")
            XCTAssertEqual(used, ["Business 70", "Personal 20"])
            restart()
        }
        claude("UserPromptSubmit", "s1", ask: "Claude mine")
        hook(.claude, "UserPromptSubmit", "s2", folder: "/work/app", ask: "Claude theirs", configDir: work)
        codex("UserPromptSubmit", "x1", ask: "Codex mine")
        codex("UserPromptSubmit", "x2", ask: "Codex theirs", home: ".codex-business"); tick(); restart(); tick()
        for id in ["Claude side project", "Codex side project", "s1", "x1"] { XCTAssertEqual(account(of: id), "Personal", id) }
        for id in ["Claude work task", "Codex work task", "s2", "x2"] { XCTAssertEqual(account(of: id), "Business", id) }
        XCTAssertEqual(Set(["s1", "s2", "x1", "x2"].map(project)).count, 1, "one folder is one project, whoever works in it")
        XCTAssertEqual(store.data.accounts.count, 4)
        for request in FakeServer.requests {
            let isCodex = request.url!.host()!.contains("chatgpt.com"), token = request.value(forHTTPHeaderField: "Authorization") ?? ""
            XCTAssertEqual(token.hasPrefix("Bearer c"), isCodex, "\(request.url!)")
        }
    }

    /// You sign out of Codex Business (`codex logout`), then in again. The other three go on, and its card keeps its numbers.
    func test_signingOutOfOneOfFour() {
        fourLogins()
        tick(); online(); codexOnline()
        XCTAssertTrue(waitFor { self.codexes == ["Business me@company.com 30", "Personal me@example.com 55"] }, "\(codexes)")
        try! FileManager.default.removeItem(atPath: Paths.home + "/.codex-business/auth.json")
        FakeServer.requests = []
        TestEnv.write("60 pro", to: Paths.home + "/.codex/limits")
        aMinuteLater(); tick(); online(); codexOnline(); restart(); tick()
        XCTAssertTrue(waitFor { self.codexes == ["Business me@company.com 30", "Personal me@example.com 60"] }, "\(codexes)")
        XCTAssertFalse(tokens.contains { $0.hasPrefix("cb") })
        XCTAssertEqual(used, ["Business 70", "Personal 20"])
        XCTAssertEqual(Logins.all().count, 3)

        codexSignIn(".codex-business", "me@company.com", plan: "business", token: "cb", weekly: 31)
        aMinuteLater(); tick(); codexOnline()
        XCTAssertTrue(waitFor { self.codexes == ["Business me@company.com 31", "Personal me@example.com 60"] }, "\(codexes)")
        XCTAssertEqual(store.data.accounts.count, 4)
    }

    /// You remove Codex Business: its login isn't used anymore and its cloud card doesn't say "working" forever.
    /// The other three don't notice. Adding it again brings it back.
    func test_removingOneOfFour() {
        fourLogins()
        tick(); online(); codexOnline()
        XCTAssertTrue(waitFor { self.card("Codex work task") != nil && self.codexes.first == "Business me@company.com 30" })
        store.remove(store.data.accounts.first { $0.agent == .codex && $0.label == "Business" }!)
        XCTAssertEqual(card("Codex work task")?.status, .stopped)
        FakeServer.requests = []
        aMinuteLater(); restart(); tick(); online(); codexOnline()
        XCTAssertFalse(tokens.contains { $0.hasPrefix("cb") }, "a removed login isn't sent")
        XCTAssertEqual(codexes, ["Personal me@example.com 55"])
        XCTAssertEqual(card("Codex side project")?.status, .working)
        XCTAssertEqual(used, ["Business 70", "Personal 20"])

        store.signingIn = .init(agent: .codex, home: Paths.home + "/.codex-business", label: "Business", before: nil)
        store.finishSignIn()
        aMinuteLater(); codexOnline()
        XCTAssertTrue(waitFor { self.codexes == ["Business me@company.com 30", "Personal me@example.com 55"] }, "\(codexes)")
    }

    // MARK: One login has a problem, the other goes on

    /// Business hasn't run since yesterday, so its token is old. Only its card says so, and a hard refresh renews it there.
    func test_onlyOneTokenRanOut() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b", expiresIn: -60)
        weekly = ["p": 20, "b": 70, "renewed": 71]
        claudeProgram(renewsIn: work)
        store.discoverAccounts(); tick(); online()
        XCTAssertEqual(used, ["Business -", "Personal 20"])
        XCTAssertEqual(store.claudeUsagePaused, [work])
        XCTAssertEqual(store.claudeCloudPaused, [work])
        XCTAssertFalse(tokens.contains("b"), "an old token is never sent")
        XCTAssertEqual(store.attention.count, 0)

        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.used == ["Business 71", "Personal 20"] && self.store.claudeCloudPaused.isEmpty })
        XCTAssertEqual(store.claudeUsagePaused, [])
        let renewal = "claude " + Online.renewClaude.joined(separator: " ")
        XCTAssertEqual(runs.sorted(), ["\(renewal) in \(work)", "\(renewal) in default"], "each in its own folder")
        XCTAssertEqual(store.hardRefreshProblems, [:])
    }

    /// The Business sign-in has ended. The hard refresh message and command are for that folder only.
    func test_onlyOneSignInEnded() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b", expiresIn: -60)
        weekly = ["p": 20]
        claudeProgram(renewsIn: "nowhere")
        store.discoverAccounts()
        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.store.hardRefreshProblems[self.work] != nil && self.used.contains("Personal 20") })
        pause(0.5)
        XCTAssertEqual(Array(store.hardRefreshProblems.keys), [work])
        XCTAssertTrue(store.hardRefreshProblems[work]!.contains("run CLAUDE_CONFIG_DIR=~/.claude-business claude auth login"))
    }

    /// Anthropic refuses one login, then says "too many requests" to it: the other's numbers keep coming.
    func test_oneLoginIsRefusedOrHasToWait() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b")
        weekly = ["p": 20, "b": 70]
        refused = ["b"]
        store.discoverAccounts(); online()
        XCTAssertEqual(store.claudeSignInExpired, [work])
        let alert = store.attention.first
        XCTAssertEqual(alert?.text, "Claude Code's sign-in in ~/.claude-business has expired")
        guard case .copy("CLAUDE_CONFIG_DIR=~/.claude-business claude")? = alert?.action else { return XCTFail("the command names its folder") }
        store.hideAttention(alert!)
        XCTAssertEqual(store.attention.count, 0)

        refused = []
        aMinuteLater(); online()
        XCTAssertEqual(store.claudeSignInExpired, [])
        refused = ["b"]
        aMinuteLater(); online()
        XCTAssertEqual(store.attention.count, 1, "the next time shows again")
        refused = []

        Online.backoffUntil["usage " + work] = Date() + 3600
        weekly = ["p": 25, "b": 75]
        aMinuteLater(); online()
        XCTAssertEqual(used, ["Business 70", "Personal 25"])
    }

    /// Both sign-ins end this week: one warning each, with its own command.
    func test_eachSignInWarnsBeforeItEnds() {
        signIn(Paths.claude, "me@example.com", token: "p", endsInDays: 10)
        signIn(work, "me@company.com", business: true, token: "b", endsInDays: 1)
        store.discoverAccounts()
        store.checkSignInEnds()
        XCTAssertEqual(store.attention.count, 1)
        XCTAssertTrue(store.attention[0].text.hasPrefix("Claude Code's sign-in in ~/.claude-business ends"))
        guard case .copy("CLAUDE_CONFIG_DIR=~/.claude-business claude auth login") = store.attention[0].action else { return XCTFail("its own command") }
        signIn(Paths.claude, "me@example.com", token: "p", endsInDays: 1)
        store.checkSignInEnds()
        XCTAssertEqual(store.attention.count, 2)
    }

    // MARK: Signing out, switching, removing

    /// ~/.claude goes from Personal to Business (same email). The old numbers aren't Business's, so they go, and the
    /// saved copy of them stays out. Then you sign Personal in again in its own folder: its cloud session follows.
    func test_aFolderSwitchesAccount() {
        signIn(Paths.claude, "me@example.com", token: "p")
        weekly = ["p": 90, "b": 10]
        cloudOf = ["p": ["Side project"], "b": ["Work task"]]
        store.discoverAccounts(); tick(); online()
        XCTAssertEqual(used, ["Personal 90"])

        signIn(Paths.claude, "me@example.com", business: true, token: "b", savedWeekly: 90)
        tick()
        XCTAssertEqual(used, ["Business -"])
        XCTAssertEqual(store.attention.count, 0, "no alert about the other account's limit")
        online()
        XCTAssertEqual(used, ["Business 10"], "asked right away, not in ten minutes")
        aMinuteLater(); online()
        expect("Side project: stopped", "Work task: working")

        signIn(Paths.home + "/.claude-personal", "me@example.com", token: "p")
        for _ in 1...3 {
            tick(); aMinuteLater(); online()
            expect("Side project: working", "Work task: working")
        }
        XCTAssertEqual(used, ["Business 10", "Personal 90"])
        XCTAssertEqual(account(of: "Side project"), "Personal")
        XCTAssertEqual(account(of: "Work task"), "Business")
    }

    /// A label and email you typed: the label stays when the folder switches, and nothing changes while it doesn't.
    func test_yourOwnLabelStays() {
        signIn(Paths.claude, "me@example.com", token: "p")
        store.discoverAccounts()
        var a = store.data.accounts[0]
        a.label = "Studio"
        store.update(a)
        statusLine(work: 40); tick(); tick(); restart(); tick()
        XCTAssertEqual(used, ["Studio 40"])
        signIn(Paths.claude, "me@company.com", business: true, token: "b"); tick()
        XCTAssertEqual(claudes, ["Studio me@company.com"])
        XCTAssertEqual(used, ["Studio -"])
    }

    /// An account saved by an earlier version, with a label of your own choice from the list: updating changes nothing.
    func test_updatingFromAnEarlierVersion() {
        signIn(Paths.claude, "me@example.com", token: "p")
        var a = Account(agent: .claude, label: "Business", configDir: Paths.claude)
        a.email = "typed@example.com"
        a.usage = [UsageWindow(name: "Weekly", usedPercent: 33, resetsAt: Date() + 3600)]
        a.usageAsOf = Date()
        store.data.accounts = [a]
        tick(); restart(); tick()
        XCTAssertEqual(claudes, ["Business typed@example.com"])
        XCTAssertEqual(used, ["Business 33"])
    }

    /// You sign out of Business (`claude auth logout`), then in again. Its card stays, and nothing is asked meanwhile.
    func test_signingOutOfOne() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b")
        weekly = ["p": 20, "b": 70]
        store.discoverAccounts(); online()
        TestEnv.write("{}", to: work + "/.claude.json")
        try! FileManager.default.removeItem(atPath: work + "/.credentials.json")
        FakeServer.requests = []
        weekly = ["p": 21, "b": 71]
        aMinuteLater(); tick(); online(); restart(); tick()
        XCTAssertEqual(used, ["Business 70", "Personal 21"])
        XCTAssertEqual(Set(tokens), ["p"])
        XCTAssertEqual(Logins.all().map(\.home), [Paths.claude])

        signIn(work, "me@company.com", business: true, token: "b")
        aMinuteLater(); tick(); online()
        XCTAssertEqual(used, ["Business 71", "Personal 21"])
        XCTAssertEqual(store.data.accounts.count, 2)
    }

    /// You remove the Business account in AgentSignal. It stays away, its login isn't used anymore, and its cloud card
    /// doesn't say "working" forever. Adding it again in the setup window brings it back.
    func test_removingOneAccount() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b", expiresIn: 3600, endsInDays: 1)
        weekly = ["p": 20, "b": 70]
        cloudOf = ["b": ["Work task"]]
        store.discoverAccounts(); online(); store.checkSignInEnds()
        XCTAssertEqual(store.attention.count, 1)
        store.remove(store.data.accounts.first { $0.configDir == work }!)
        FakeServer.requests = []
        aMinuteLater(); tick(); restart(); tick(); online(); store.checkSignInEnds()
        XCTAssertEqual(claudes, ["Personal me@example.com"])
        XCTAssertEqual(Set(tokens), ["p"])
        XCTAssertEqual(store.attention.count, 0)
        expect("Work task: stopped")

        store.signingIn = .init(agent: .claude, home: work, label: "Business", before: nil)
        store.finishSignIn()
        XCTAssertTrue(waitFor { self.used == ["Business 70", "Personal 20"] })
    }

    // MARK: Adding a login in the setup window

    /// You add Business while Claude is connected. It waits until you finished in the browser, then the new login gets
    /// a card, the hooks and the status line like the first one, and its limits.
    func test_addingABusinessLogin() throws {
        signIn(Paths.claude, "me@example.com", token: "p")
        TestEnv.write(#"{"statusLine":{"type":"command","command":"echo mine"},"theme":"dark"}"#, to: Paths.claude + "/settings.json")
        store.discoverAccounts()
        try HookInstaller.install(.claude)
        try HookInstaller.installStatusline()
        weekly = ["p": 20, "b": 70]

        store.startSignIn(.claude, label: "Business")
        XCTAssertEqual(store.signingIn?.home, work)
        store.finishSignIn()
        XCTAssertNotNil(store.signingIn, "you're still in the browser")
        TestEnv.write(#"{"numStartups":1}"#, to: work + "/.claude.json")   // Claude Code makes this before you're signed in
        tick(); store.finishSignIn()
        XCTAssertNotNil(store.signingIn)
        XCTAssertEqual(claudes.count, 1)

        TestEnv.write(#"{"statusLine":{"type":"command","command":"echo theirs"}}"#, to: work + "/settings.json")
        signIn(work, "me@example.com", business: true, token: "b")
        store.finishSignIn()
        XCTAssertNil(store.signingIn)
        XCTAssertTrue(waitFor { self.used == ["Business 70", "Personal 20"] })
        XCTAssertEqual(HookInstaller.claudeHomesNotConnected, [])
        XCTAssertEqual(statusLineShows(home: work), "theirs\n", "your own status line there keeps running")
        XCTAssertEqual(statusLineShows(home: Paths.claude), "mine\n")

        try HookInstaller.uninstallStatusline()
        try HookInstaller.uninstall(.claude)
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
        let settings = TestEnv.readJSON(work + "/settings.json")
        XCTAssertEqual((settings["statusLine"] as? [String: Any])?["command"] as? String, "echo theirs")
        XCTAssertEqual((settings["hooks"] as? [String: Any])?.count ?? 0, 0)
        XCTAssertEqual(TestEnv.readJSON(Paths.claude + "/settings.json")["theme"] as? String, "dark")
    }

    /// You added Business, but the browser signed you in to Personal again. You sign in again and pick the right one.
    func test_theBrowserPickedTheWrongAccount() {
        signIn(Paths.claude, "me@example.com", token: "p")
        store.discoverAccounts()
        store.startSignIn(.claude, label: "Business")
        signIn(work, "me@example.com", token: "p")
        store.finishSignIn()
        XCTAssertEqual(claudes, ["Personal me@example.com", "Personal me@example.com"], "it isn't called Business: it isn't")

        store.startSignIn(.claude, label: "Business", home: work)
        store.finishSignIn()
        XCTAssertNotNil(store.signingIn, "the old login there doesn't count as the new one")
        signIn(work, "me@example.com", business: true, token: "b")
        store.finishSignIn()
        XCTAssertNil(store.signingIn)
        XCTAssertEqual(claudes, ["Business me@example.com", "Personal me@example.com"])
    }

    /// Your company pays for a Max plan: nothing in the login says Business, but you did.
    func test_aMaxPlanForWork() {
        signIn(Paths.claude, "me@example.com", token: "p")
        store.discoverAccounts()
        store.startSignIn(.claude, label: "Business")
        signIn(work, "me@company.com", token: "b")
        store.finishSignIn(); tick(); restart(); tick()
        XCTAssertEqual(claudes, ["Business me@company.com", "Personal me@example.com"])
    }

    /// The first login goes in the normal folder, a later one in a folder that has no login yet.
    func test_whichFolderANewLoginGets() {
        XCTAssertEqual(Logins.newFolder(for: .claude, label: "Business"), Paths.claude)
        XCTAssertEqual(Logins.newFolder(for: .codex, label: "Personal"), Paths.home + "/.codex")
        TestEnv.write("{}", to: Paths.claude + "/settings.json")   // in use with an API key
        XCTAssertEqual(Logins.newFolder(for: .claude, label: "Business"), work)
        signIn(work, "a@company.com", business: true, token: "a")
        XCTAssertEqual(Logins.newFolder(for: .claude, label: "Business"), work + "-2")
        codexLogin("me@example.com", plan: "pro")
        codexLogin("me@example.com", plan: "business", home: ".codex-business")
        XCTAssertEqual(Logins.newFolder(for: .codex, label: "Personal"), Paths.home + "/.codex-personal")
        XCTAssertEqual(Logins.newFolder(for: .codex, label: "Business"), Paths.home + "/.codex-business-2")
        XCTAssertEqual(Logins.command("codex login", .codex, home: Paths.home + "/.codex"), "codex login")
        XCTAssertEqual(Logins.command("claude", .claude, home: Paths.home + "/.claude-my team"), "CLAUDE_CONFIG_DIR='\(Paths.home)/.claude-my team' claude")
    }

    /// Codex the same way: a second workspace with the same email gets its card, its hooks, and waits for your approval.
    func test_addingACodexLogin() throws {
        codexLogin("me@example.com", plan: "business"); codexLog("b", plan: "business", used: 20); tick()
        try HookInstaller.install(.codex)
        store.startSignIn(.codex, label: "Personal")
        store.finishSignIn()
        XCTAssertNotNil(store.signingIn)
        codexLogin("me@example.com", plan: "pro", home: ".codex-personal")
        store.finishSignIn()
        XCTAssertNil(store.signingIn)
        XCTAssertEqual(HookInstaller.codexHomesNotConnected, [])
        codexLog("p", plan: "pro", used: 55, home: ".codex-personal"); tick(); restart(); tick()
        let cards = store.data.accounts.filter { $0.agent == .codex }.map { "\($0.label) \(Int($0.usage.first?.usedPercent ?? -1)) \(tildePath($0.configDir))" }
        XCTAssertEqual(cards.sorted(), ["Business 20 ~/.codex", "Personal 55 ~/.codex-personal"])
    }

    /// After weeks with one Codex account you add one with another email from Settings. The first one keeps its name,
    /// its numbers and its chats, and each login is asked for its own limits.
    func test_addingCodexWithAnotherEmailMuchLater() throws {
        codexProgram()
        codexSignIn(".codex", "me@example.com", plan: "pro", token: "cp", weekly: 55)
        try HookInstaller.install(.codex)
        codex("UserPromptSubmit", "x1", ask: "Mine", more: ["transcript_path": codexLog("x1", plan: "pro", used: 50, readMinutesAgo: 60)]); tick()
        var mine = store.data.accounts[0]; mine.label = "Side projects"; store.update(mine)
        for _ in 1...3 { restart(); letTimePass(hours: 24 * 7); tick() }

        store.startSignIn(.codex, label: "Business")
        XCTAssertEqual(store.signingIn?.home, Paths.home + "/.codex-business")
        codexSignIn(".codex-business", "me@company.com", plan: "business", token: "cb", weekly: 30)
        store.finishSignIn()
        XCTAssertNil(store.signingIn)
        codexOnline()
        XCTAssertTrue(waitFor { self.codexes == ["Business me@company.com 30", "Side projects me@example.com 55"] }, "\(codexes)")
        codex("UserPromptSubmit", "x2", ask: "Theirs", home: ".codex-business"); tick(); restart(); tick()
        XCTAssertEqual(account(of: "x1"), "Side projects")
        XCTAssertEqual(account(of: "x2"), "Business")
        XCTAssertEqual(codexes, ["Business me@company.com 30", "Side projects me@example.com 55"])
    }

    /// The browser signed the new Codex folder in to the workspace you already had: the setup window says so and there is
    /// still one card. You sign in again and pick the other workspace, with the same email.
    func test_theBrowserPickedTheWrongCodexWorkspace() {
        codexSignIn(".codex", "me@example.com", plan: "pro", token: "cp", weekly: 55)
        codexLog("a", plan: "pro", used: 55); tick()
        store.startSignIn(.codex, label: "Business")
        let home = store.signingIn!.home
        codexSignIn(".codex-business", "me@example.com", plan: "pro", token: "cp", weekly: 55)
        store.finishSignIn(); tick()
        XCTAssertEqual(codexes, ["Personal me@example.com 55"])
        let logins = Logins.all()
        XCTAssertTrue(logins.count == 2 && logins[0].isSameAccount(as: logins[1]))

        store.startSignIn(.codex, label: "Business", home: home)
        store.finishSignIn()
        XCTAssertNotNil(store.signingIn, "the old login there doesn't count as the new one")
        codexSignIn(".codex-business", "me@example.com", plan: "business", token: "cb", weekly: 30)
        store.finishSignIn(); tick()
        XCTAssertNil(store.signingIn)
        XCTAssertEqual(codexes, ["Business me@example.com -", "Personal me@example.com 55"])
    }

    /// You removed Personal while it was in ~/.codex, which is Business now. Adding it in a folder of its own brings it back.
    func test_addingARemovedCodexAccountInAnotherFolder() {
        codexSignIn(".codex", "me@example.com", plan: "pro", token: "cp", weekly: 55)
        codexLog("a", plan: "pro", used: 55, readMinutesAgo: 60); tick()
        codexSignIn(".codex", "me@example.com", plan: "business", token: "cb", weekly: 30)
        codexLog("b", plan: "business", used: 30); tick()
        store.remove(store.data.accounts.first { $0.label == "Personal" }!); restart(); tick()
        XCTAssertEqual(codexes, ["Business me@example.com 30"])
        store.startSignIn(.codex, label: "Personal")
        codexSignIn(".codex-personal", "me@example.com", plan: "pro", token: "cp", weekly: 55)
        store.finishSignIn(); tick(); restart(); tick()
        XCTAssertEqual(codexes, ["Business me@example.com 30", "Personal me@example.com 55"])
    }

    /// A login you made yourself in Terminal, after Claude was connected: Attention says its sessions aren't seen yet.
    func test_aLoginMadeInTerminalIsNoticed() throws {
        signIn(Paths.claude, "me@example.com", token: "p")
        store.discoverAccounts()
        try HookInstaller.install(.claude)
        signIn(work, "me@company.com", business: true, token: "b"); tick()
        XCTAssertEqual(claudes.count, 2)
        XCTAssertEqual(store.attention.map(\.text), ["Claude login in ~/.claude-business isn't connected yet"])
        try HookInstaller.install(.claude)
        XCTAssertEqual(store.attention.count, 0)
    }

    /// Both folders share one settings file through a link: it's connected once, and your status line stays yours.
    func test_twoFoldersShareOneSettingsFile() throws {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b")
        TestEnv.write(#"{"statusLine":{"type":"command","command":"echo mine"}}"#, to: Paths.claude + "/settings.json")
        try FileManager.default.createSymbolicLink(atPath: work + "/settings.json", withDestinationPath: Paths.claude + "/settings.json")
        try HookInstaller.install(.claude)
        try HookInstaller.installStatusline()
        XCTAssertEqual(statusLineShows(home: work), "mine\n")
        let stop = (TestEnv.readJSON(Paths.claude + "/settings.json")["hooks"] as? [String: Any])?["Stop"] as? [Any]
        XCTAssertEqual(stop?.count, 1)
        try HookInstaller.uninstallStatusline()
        try HookInstaller.uninstall(.claude)
        XCTAssertEqual((TestEnv.readJSON(work + "/settings.json")["statusLine"] as? [String: Any])?["command"] as? String, "echo mine")
    }

    /// A settings file that can't be read in one folder: nothing is changed in the other.
    func test_oneBrokenSettingsFile() {
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b")
        TestEnv.write("{ not json", to: work + "/settings.json")
        XCTAssertThrowsError(try HookInstaller.install(.claude))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.claude + "/settings.json"))
    }

    /// Until you click Start in the setup window, no login is read or sent, however many there are.
    func test_nothingGoesOnlineDuringSetup() {
        UserDefaults.standard.set(false, forKey: "setupDone")
        signIn(Paths.claude, "me@example.com", token: "p")
        store.discoverAccounts()
        store.startSignIn(.claude, label: "Business")
        signIn(work, "me@company.com", business: true, token: "b", endsInDays: 1)
        store.finishSignIn(); store.checkSignInEnds()
        pause(0.5)
        XCTAssertEqual(claudes.count, 2)
        XCTAssertTrue(FakeServer.requests.isEmpty)
        XCTAssertEqual(store.claudeSignInEnds, [:])
    }

    /// The names Claude Code 2.1.358 uses: they end in a hash of CLAUDE_CONFIG_DIR as typed, without and with a slash at the end.
    func test_whereClaudeCodeKeepsASecondSignIn() {
        XCTAssertEqual(Online.keychainNames(claudeHome: Paths.claude), ["Claude Code-credentials"])
        XCTAssertEqual(Online.keychainNames(claudeHome: "/Users/you/.claude-work"), ["Claude Code-credentials-f7aef36f", "Claude Code-credentials-b7a6f164"])
    }

    // MARK: Fakes

    /// Signs a Claude login folder in, as Claude Code saves it. The organization is "org-<token>".
    private func signIn(_ home: String, _ email: String, business: Bool = false, token: String, expiresIn: Double = 3600,
                        endsInDays: Double = 30, savedWeekly: Int? = nil) {
        let ms = { (seconds: Double) in Int((Date().timeIntervalSince1970 + seconds) * 1000) }
        let saved = savedWeekly.map { #","cachedUsageUtilization":{"fetchedAtMs":\#(ms(-60)),"utilization":{"seven_day":{"utilization":\#($0)}}}"# } ?? ""
        TestEnv.write(#"{"oauthAccount":{"emailAddress":"\#(email)","organizationUuid":"org-\#(token)","organizationType":"\#(business ? "claude_team" : "claude_max")"}\#(saved)}"#,
                      to: LocalLogin.claudeFile(home))
        TestEnv.write(#"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":\#(ms(expiresIn)),"refreshTokenExpiresAt":\#(ms(endsInDays * 86400))}}"#,
                      to: home + "/.credentials.json")
    }

    private func answer() {
        FakeServer.answers = { request in
            let token = String(request.value(forHTTPHeaderField: "Authorization")?.dropFirst("Bearer ".count) ?? "")
            if self.refused.contains(token) { return (401, "{}") }
            switch request.url?.path {
            case "/api/oauth/usage":
                return (200, #"{"seven_day":{"utilization":\#(self.weekly[token] ?? 0),"resets_at":"\#(self.isoTime(in: 86400))"}}"#)
            case "/v1/code/sessions":
                let list = (self.cloudOf[token] ?? []).map { #"{"id":"\#($0)","title":"\#($0)","worker_status":"running","last_event_at":"\#(self.isoTime(in: 0))"}"# }
                return (200, #"{"data":[\#(list.joined(separator: ","))]}"#)
            case "/v1/threads":   // Codex
                let list = (self.cloudOf[String(token.prefix { $0 != "." })] ?? [])
                    .map { #"{"id":"\#($0)","name":"\#($0)","status":{"type":"active"},"updatedAt":\#(Int(Date().timeIntervalSince1970))}"# }
                return (200, #"{"data":[\#(list.joined(separator: ","))]}"#)
            default: return nil
            }
        }
    }

    /// The checks the app does every few minutes, until their answers are in.
    private func online() {
        store.fetchLiveClaudeUsage()
        store.fetchCloudSessions()
        pause(0.4)
    }

    /// Claude and Codex, each with a Personal and a Business login, a weekly limit and a cloud session of its own.
    private func fourLogins() {
        UserDefaults.standard.set(true, forKey: "codexCloudSessions")
        codexProgram()
        signIn(Paths.claude, "me@example.com", token: "p")
        signIn(work, "me@company.com", business: true, token: "b")
        codexSignIn(".codex", "me@example.com", plan: "pro", token: "cp", weekly: 55)
        codexSignIn(".codex-business", "me@company.com", plan: "business", token: "cb", weekly: 30)
        weekly = ["p": 20, "b": 70]
        cloudOf = ["p": ["Claude side project"], "b": ["Claude work task"], "cp": ["Codex side project"], "cb": ["Codex work task"]]
        store.discoverAccounts()
    }

    /// Signs a Codex login folder in. `weekly` is what its app server says is used.
    private func codexSignIn(_ home: String, _ email: String, plan: String, token: String, weekly: Int) {
        let who = Data(#"{"email":"\#(email)","https://api.openai.com/auth":{"chatgpt_plan_type":"\#(plan)"}}"#.utf8).base64EncodedString()
        let expires = Data(#"{"exp":\#(Int(Date().timeIntervalSince1970 + 3600))}"#.utf8).base64EncodedString()
        TestEnv.write(#"{"tokens":{"id_token":"x.\#(who).y","access_token":"\#(token).\#(expires).y","account_id":"acc-\#(token)"}}"#,
                      to: Paths.home + "/\(home)/auth.json")
        TestEnv.write("\(weekly) \(plan)", to: Paths.home + "/\(home)/limits")
    }

    /// A `codex app-server` that answers with the limits of the folder it was started for.
    private func codexProgram() {
        let path = Paths.home + "/.local/bin/codex"
        TestEnv.write("""
            #!/bin/bash
            [ "$1" = app-server ] || exit 1
            read -r used plan < <(cat "$CODEX_HOME/limits"; echo)
            while read -r line; do
              case "$line" in *'"id":1'*)
                echo '{"id":1,"result":{"rateLimits":{"planType":"'$plan'","primary":{"usedPercent":'$used',"windowDurationMins":10080,"resetsAt":'$(($(date +%s) + 86400))'}}}}'
                exit 0 ;;
              esac
            done
            """, to: path)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    private func codexOnline() { store.fetchLiveCodexUsage(); pause(0.6) }

    private func claudeProgram(renewsIn home: String) {
        let path = Paths.home + "/.local/bin/claude"
        let login = #"{"claudeAiOauth":{"accessToken":"renewed","expiresAt":\#(Int((Date().timeIntervalSince1970 + 3600) * 1000))}}"#
        TestEnv.write("""
            #!/bin/bash
            echo "claude $* in ${CLAUDE_CONFIG_DIR:-default}" >> '\(Paths.home)/runs.log'
            [ "$1 $2" = "-p /usage" ] && [ "$CLAUDE_CONFIG_DIR" = '\(home)' ] && echo '\(login)' > "$CLAUDE_CONFIG_DIR/.credentials.json"
            exit 0
            """, to: path)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    private func statusLine(work used: Int) {
        runBinary(["statusline"], stdin: #"{"session_id":"s","rate_limits":{"seven_day":{"used_percentage":\#(used),"resets_at":\#(Int(Date().timeIntervalSince1970 + 86400))}}}"#)
    }

    /// What Claude Code would show under its prompt with this login.
    private func statusLineShows(home: String) -> String {
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = home == Paths.claude ? nil : home
        return runBinary(["statusline"], stdin: "{}", environment: environment).output
    }

    private var claudes: [String] { store.data.accounts.filter { $0.agent == .claude }.map { "\($0.label) \($0.email)" }.sorted() }
    private var used: [String] {
        store.data.accounts.filter { $0.agent == .claude }
            .map { a in a.label + " " + (a.currentUsage.first { $0.name == "Weekly" }.map { String(Int($0.usedPercent)) } ?? "-") }.sorted()
    }
    /// The Codex cards: name, email and weekly limit used.
    private var codexes: [String] {
        store.data.accounts.filter { $0.agent == .codex }.map { a in
            "\(a.label) \(a.email) " + (a.currentUsage.first { $0.name == "Weekly" }.map { String(Int($0.usedPercent)) } ?? "-")
        }.sorted()
    }
    private func account(of id: String) -> String? { store.account(card(id)?.accountID)?.label }
    private var tokens: [String] { FakeServer.requests.map { String($0.value(forHTTPHeaderField: "Authorization")?.dropFirst("Bearer ".count) ?? "") } }
    private var organizations: Set<String> { Set(FakeServer.requests.compactMap { $0.value(forHTTPHeaderField: "x-organization-uuid") }) }
    private var runs: [String] { ((try? String(contentsOfFile: Paths.home + "/runs.log", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    /// Forgets when each check last ran, as if that was a while ago.
    private func aMinuteLater() { Online.lastRequest = [:] }

    private func waitFor(_ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(10)
        while !condition(), Date() < end { pause(0.05) }
        return condition()
    }

    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}
