import XCTest
@testable import AgentSignal

/// Hard refresh (hold or right-click ↻): a login ran out, Claude Code or Codex renews it, and the numbers come back.
/// `claude`, `codex` and `agy` are small scripts in the fake home that write down how they were run, and
/// Anthropic and OpenAI are the fake server from FakeLoginTests.
@MainActor
final class HardRefreshTests: ReplayTestCase {
    private static let switches = ["setupDone", "liveClaudeUsageOptIn", "liveCodexUsage", "cloudSessions", "codexCloudSessions", "agyUsage"]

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
            FakeServer.routes["/api/oauth/usage"] = (200, #"{"five_hour":{"utilization":34},"seven_day":{"utilization":61}}"#)
            FakeServer.routes["/v1/code/sessions"] = (200, """
                {"data":[{"id":"cloud1","worker_status":"running","last_event_at":"\(isoTime(in: 0))","external_metadata":{"title":"Fix the login page"}}]}
                """)
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            Online.session.invalidateAndCancel()
            Online.session = Online.makeSession()
            Self.switches.forEach(UserDefaults.standard.removeObject)
        }
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        super.tearDown()
    }

    // MARK: Claude

    /// You only used the Claude app since yesterday, so Claude Code's token ran out. ↻ can't help. You hold ↻ and
    /// pick Hard refresh: Claude Code renews its login, and limits and cloud sessions are back right away.
    func test_claudeTokenRanOutOvernight() {
        claudeLogin(expiresIn: -8 * 3600)
        claudeProgram(renews: true)
        store.discoverAccounts()

        store.refreshUsageNow()
        pause(0.5)
        XCTAssertTrue(store.claudeUsagePaused == [Paths.claude] && store.cloudPaused == [Paths.claude])
        XCTAssertEqual(runs, [], "↻ never runs claude")
        XCTAssertTrue(FakeServer.requests.isEmpty, "and never sends an old token")

        store.hardRefresh(.claude)
        XCTAssertTrue(store.refreshing.contains(.claude), "↻ spins while Claude Code runs")
        XCTAssertTrue(waitFor { self.claudeWeekly == 61 && self.card("cloud1") != nil }, "though ↻ was clicked seconds ago")
        XCTAssertEqual(runs, [renewal], "it signs nothing in and sends no message")
        XCTAssertTrue(store.claudeUsagePaused.isEmpty && store.cloudPaused.isEmpty, "the note on the card goes away")
        XCTAssertEqual(store.hardRefreshProblems, [:])
        XCTAssertTrue(FakeServer.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer renewed" })
        expect("Fix the login page: working")
    }

    /// The sign-in itself has ended, so Claude Code can't renew anything. The card says what to do. You sign in
    /// and click ↻: the numbers are back and the message is gone.
    func test_claudeSignInHasEnded() {
        claudeLogin(expiresIn: -60)
        claudeProgram(renews: false)
        store.discoverAccounts()

        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.claudeProblem != nil })
        XCTAssertTrue(claudeProblem!.contains("claude auth login"))
        XCTAssertTrue(FakeServer.requests.isEmpty, "the old token isn't sent")

        claudeLogin(expiresIn: 3600)
        aMinuteLater()
        store.refreshUsageNow(.claude)
        XCTAssertTrue(waitFor { self.claudeWeekly == 61 })
        XCTAssertNil(claudeProblem)
    }

    /// Anthropic refuses a token that hasn't run out yet, and Attention says so. A hard refresh gets a new one.
    func test_anthropicRefusesTheToken() {
        claudeLogin(expiresIn: 3600)
        claudeProgram(renews: true)
        store.discoverAccounts()
        let answer = FakeServer.routes["/api/oauth/usage"]
        FakeServer.routes["/api/oauth/usage"] = (401, "{}")
        store.refreshUsageNow(.claude)
        XCTAssertTrue(waitFor { self.store.attention.contains { $0.id == "claude sign-in" } })

        FakeServer.routes["/api/oauth/usage"] = answer
        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.store.claudeSignInExpired.isEmpty })
        XCTAssertEqual(claudeWeekly, 61)
        XCTAssertFalse(store.attention.contains { $0.id == "claude sign-in" })
    }

    /// Claude Code isn't on this Mac as a command: the card says so instead of doing nothing.
    func test_noClaudeCommand() {
        claudeLogin(expiresIn: -60)
        store.discoverAccounts()
        store.hardRefresh(.claude)
        XCTAssertTrue(claudeProblem?.contains("can't find it") == true)
    }

    /// You pick Hard refresh again and again: Claude Code runs at most once a minute.
    func test_impatientClicks() {
        claudeLogin(expiresIn: -60)
        claudeProgram(renews: true)
        store.discoverAccounts()
        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.claudeWeekly == 61 })

        store.hardRefresh(.claude)
        store.hardRefresh(.claude)
        XCTAssertTrue(claudeProblem?.contains("Try again in a minute") == true)
        pause(0.5)
        XCTAssertEqual(runs.count, 1)

        aMinuteLater()
        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.runs.count == 2 })
        XCTAssertNil(claudeProblem)
    }

    /// Anthropic said "too many requests": a hard refresh doesn't get around the hour's wait.
    func test_tooManyRequestsStillWaits() {
        claudeLogin(expiresIn: 3600)
        claudeProgram(renews: true)
        store.discoverAccounts()
        FakeServer.routes["/api/oauth/usage"] = (429, "{}")
        store.refreshUsageNow(.claude)
        XCTAssertTrue(waitFor { Online.backoffUntil["usage " + Paths.claude] != nil })

        store.hardRefresh(.claude)
        XCTAssertTrue(waitFor { self.card("cloud1") != nil }, "the other checks go on")
        XCTAssertEqual(FakeServer.requests.filter { $0.url?.path == "/api/oauth/usage" }.count, 1)
    }

    // MARK: Codex

    /// Two Codex logins ran out. Codex renews one; the other needs a new sign-in, and only its folder gets the message.
    func test_twoCodexLoginsRanOut() {
        UserDefaults.standard.set(true, forKey: "codexCloudSessions")
        let work = Paths.home + "/.codex-work"
        codexTokens(expiresIn: -60)
        codexTokens(expiresIn: -60, home: ".codex-work")
        codexProgram(renews: ".codex")
        FakeServer.routes["/v1/threads"] = (200, #"{"data":[{"id":"thread1","name":"Add tests","status":{"type":"idle"},"updatedAt":\#(Int(Date().timeIntervalSince1970))}]}"#)

        store.fetchCloudSessions(now: true)
        pause(0.5)
        XCTAssertTrue(FakeServer.requests.isEmpty, "an old token is never sent")

        store.hardRefresh(.codex)
        XCTAssertTrue(waitFor { self.card("thread1") != nil && !self.store.hardRefreshProblems.isEmpty })
        XCTAssertEqual(Array(store.hardRefreshProblems.keys), [work])
        XCTAssertTrue(store.hardRefreshProblems[work]!.contains("run CODEX_HOME=~/.codex-work codex login"))
        let asked = (try? String(contentsOfFile: Paths.home + "/codex-asked.log")) ?? ""
        XCTAssertEqual(asked.components(separatedBy: #""method":"account/read","id":1,"params":{"refreshToken":true}"#).count, 3, "once for each login")
        XCTAssertFalse(asked.contains("turn/start"), "no message is sent")
        expect("Add tests: finished")
    }

    /// A Codex cloud session works while Codex's token runs out: Codex renews it without a click, and the card hears
    /// that the session finished.
    func test_codexRenewsItselfWhileACloudSessionWorks() {
        UserDefaults.standard.set(true, forKey: "codexCloudSessions")
        let thread = { (status: String) in
            (200, #"{"data":[{"id":"thread1","name":"Add tests","status":{"type":"\#(status)"},"updatedAt":\#(Int(Date().timeIntervalSince1970))}]}"#)
        }
        codexTokens(expiresIn: 3600)
        codexProgram(renews: ".codex")
        FakeServer.routes["/v1/threads"] = thread("active")
        store.fetchCloudSessions()
        XCTAssertTrue(waitFor { self.card("thread1")?.status == .working })

        codexTokens(expiresIn: -60)
        FakeServer.routes["/v1/threads"] = thread("idle")
        aMinuteLater()
        store.fetchCloudSessions()
        XCTAssertTrue(store.isOutdated(card("thread1")!), "until Codex has renewed it")
        XCTAssertTrue(waitFor { self.card("thread1")?.status == .finished })
        XCTAssertTrue(store.cloudPaused.isEmpty)
    }

    /// ~/.codex went from Personal to Business. You sign Personal in again in a folder of its own and hard refresh:
    /// each cloud session comes up under its own account, and checking one login leaves the other's alone.
    func test_personalAndBusinessCloudSessionsStayApart() {
        UserDefaults.standard.set(true, forKey: "codexCloudSessions")
        codexProgram(renews: "none")
        codexLogin("me@example.com", plan: "pro"); codexLog("a", plan: "pro", used: 10, readMinutesAgo: 60); tick()
        codexLogin("me@example.com", plan: "business"); codexLog("b", plan: "business", used: 20); tick()
        let personal = codexAccount("Personal"), business = codexAccount("Business")
        XCTAssertEqual(store.workspaceSignedInInstead(of: personal), "Business", "the Personal card says why it's stuck")
        XCTAssertNil(store.workspaceSignedInInstead(of: business))

        codexWorkspace("business", token: "b", home: ".codex")
        codexWorkspace("pro", token: "p", home: ".codex-personal")
        FakeServer.answers = { request in
            guard request.url?.path == "/v1/threads" else { return nil }
            let mine = request.value(forHTTPHeaderField: "Chatgpt-Account-Id") == "acc-p"
            return (200, #"{"data":[{"id":"\#(mine ? "p1" : "b1")","name":"\#(mine ? "My side project" : "Work task")","status":{"type":"active"},"updatedAt":\#(Int(Date().timeIntervalSince1970))}]}"#)
        }
        for _ in 1...2 {
            aMinuteLater()
            store.hardRefresh(.codex)
            XCTAssertTrue(waitFor { FakeServer.requests.filter { $0.url?.path == "/v1/threads" }.count == 2 && self.card("p1") != nil && self.card("b1") != nil })
            pause(0.5)
            FakeServer.requests = []
            expect("My side project: working", "Work task: working")
            XCTAssertEqual(card("p1")?.accountID, personal.id)
            XCTAssertEqual(card("b1")?.accountID, business.id)
        }
        XCTAssertEqual(store.data.accounts.filter { $0.agent == .codex }.count, 2, "no extra card")
        XCTAssertNil(store.workspaceSignedInInstead(of: codexAccount("Personal")), "its note is gone")
        XCTAssertFalse(store.codexCloudSkipped)
    }

    /// The Codex cloud switch is off: a hard refresh sends no login, and the card says why no cloud sessions came up.
    func test_codexCloudSwitchIsOff() {
        codexTokens(expiresIn: 3600)
        codexProgram(renews: ".codex")
        store.hardRefresh(.codex)
        XCTAssertTrue(waitFor { self.store.codexCloudSkipped })
        pause(0.5)
        XCTAssertTrue(FakeServer.requests.isEmpty)
        store.refreshUsageNow(.codex)
        XCTAssertFalse(store.codexCloudSkipped, "the next refresh clears it")
    }

    /// Codex signed in with an API key has no token that runs out, so there is nothing to complain about.
    func test_codexWithAnAPIKey() {
        TestEnv.write(#"{"OPENAI_API_KEY":"fake","tokens":null}"#, to: Paths.home + "/.codex/auth.json")
        codexProgram(renews: "none")
        store.hardRefresh(.codex)
        XCTAssertTrue(waitFor { self.runs.contains("codex app-server") })
        pause(1)
        XCTAssertEqual(store.hardRefreshProblems, [:])
    }

    // MARK: All of them

    /// Hard refresh on "all": Claude Code and Codex each run, and agy only once you allowed it.
    func test_everyAgentAtOnce() {
        claudeLogin(expiresIn: -60)
        claudeProgram(renews: true)
        codexTokens(expiresIn: -60)
        codexProgram(renews: ".codex")
        codexLog("a", plan: "pro", used: 20)
        program("agy", "")
        store.discoverAccounts()
        hook(.agy, "PreInvocation", "g1", folder: "/work/app", configDir: Paths.home + "/.gemini")
        tick()

        store.hardRefresh()
        XCTAssertTrue(waitFor { self.claudeWeekly == 61 && self.runs.contains("codex app-server") })
        pause(0.5)
        XCTAssertFalse(runs.contains { $0.hasPrefix("agy") }, "not until you allow it")
        XCTAssertEqual(store.hardRefreshProblems, [:])

        UserDefaults.standard.set(true, forKey: "agyUsage")
        aMinuteLater()
        store.hardRefresh()
        XCTAssertTrue(waitFor { self.runs.contains("agy -p /usage") })
    }

    /// You only use Claude: a hard refresh of everything leaves the others alone, though they are installed.
    func test_agentsYouDoNotUseAreNotRun() {
        claudeLogin(expiresIn: -60)
        claudeProgram(renews: true)
        codexProgram(renews: "none")
        program("agy", "")
        UserDefaults.standard.set(true, forKey: "agyUsage")
        store.discoverAccounts()
        store.hardRefresh()
        XCTAssertTrue(waitFor { self.claudeWeekly == 61 })
        pause(0.5)
        XCTAssertEqual(runs, [renewal])
    }

    /// A cloud session works while Claude Code's token runs out: Claude Code renews it without a click, and the card
    /// hears that the session finished.
    func test_renewsItselfWhileACloudSessionWorks() {
        cloudSessionWorksAsTheTokenRunsOut(renews: true)
        FakeServer.routes["/v1/code/sessions"] = (200, """
            {"data":[{"id":"cloud1","worker_status":"idle","last_event_at":"\(isoTime(in: 0))","external_metadata":{"title":"Fix the login page"}}]}
            """)
        store.fetchCloudSessions()
        XCTAssertTrue(waitFor { self.card("cloud1")?.status == .finished })
        XCTAssertEqual(runs, [renewal])
        XCTAssertTrue(store.cloudPaused.isEmpty)

        // The next time it runs out nothing is going, so nothing is renewed.
        claudeLogin(expiresIn: -60)
        aMinuteLater()
        store.fetchCloudSessions()
        pause(0.5)
        XCTAssertEqual(runs, [renewal])
    }

    /// The sign-in has ended, so renewing fails: it isn't tried again every 2 minutes, and the card says its status is old.
    func test_failedRenewalIsNotRepeated() {
        cloudSessionWorksAsTheTokenRunsOut(renews: false)
        store.fetchCloudSessions()
        XCTAssertTrue(waitFor { self.runs == [self.renewal] })
        pause(0.5)
        for _ in 1...3 {
            Online.lastRequest["claudeCloud " + Paths.claude] = nil   // 2 minutes later
            store.fetchCloudSessions()
            pause(0.3)
        }
        XCTAssertEqual(runs, [renewal])
        XCTAssertTrue(store.isOutdated(card("cloud1")!))
    }

    private func cloudSessionWorksAsTheTokenRunsOut(renews: Bool) {
        claudeLogin(expiresIn: 3600)
        claudeProgram(renews: renews)
        store.discoverAccounts()
        store.fetchCloudSessions()
        XCTAssertTrue(waitFor { self.card("cloud1")?.status == .working })
        claudeLogin(expiresIn: -60)
        aMinuteLater()
    }

    /// A day goes by with a token that ran out and no cloud session going, and the app restarts: nothing renews it until you ask.
    func test_neverOnItsOwn() {
        claudeLogin(expiresIn: -60)
        claudeProgram(renews: true)
        codexTokens(expiresIn: -60)
        store.discoverAccounts()
        for _ in 1...3 {
            aMinuteLater()
            tick()
            store.fetchLiveClaudeUsage()
            store.fetchCloudSessions()
            letTimePass(hours: 8)
        }
        restart()
        pause(0.5)
        XCTAssertEqual(runs, [])

        UserDefaults.standard.set(false, forKey: "setupDone")   // the setup window is still open
        store.hardRefresh()
        pause(0.5)
        XCTAssertEqual(runs, [])
    }

    // MARK: Fakes

    /// How a hard refresh runs Claude Code.
    private let renewal = "claude " + Online.renewClaude.joined(separator: " ")
    /// Every run of a fake program, such as "codex app-server".
    private var runs: [String] {
        ((try? String(contentsOfFile: Paths.home + "/runs.log")) ?? "").split(separator: "\n").map(String.init)
    }
    private var claudeWeekly: Double? {
        store.data.accounts.first { $0.agent == .claude }?.usage.first { $0.name == "Weekly" }?.usedPercent
    }
    private var claudeProblem: String? { store.hardRefreshProblems[Paths.home + "/.claude"] }

    /// Forgets when each check last ran, as if that was a while ago.
    private func aMinuteLater() { Online.lastRequest = [:] }

    private func claudeLoginText(_ token: String, expiresIn seconds: Double) -> String {
        #"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":\#(Int((Date().timeIntervalSince1970 + seconds) * 1000))}}"#
    }

    private func claudeLogin(expiresIn seconds: Double) {
        TestEnv.write(claudeLoginText("old", expiresIn: seconds), to: Paths.home + "/.claude/.credentials.json")
    }

    /// Like the real one, only a command that goes online (/usage) saves a new token, or an empty one when the sign-in
    /// has ended. `claude auth status` just reads the login.
    private func claudeProgram(renews: Bool) {
        let login = renews ? claudeLoginText("renewed", expiresIn: 3600) : #"{"claudeAiOauth":{"accessToken":"","expiresAt":0}}"#
        program("claude", "case \"$*\" in *'-p /usage'*) echo '\(login)' > \"$home/.claude/.credentials.json\" ;; esac")
    }

    private func codexAuth(expiresIn seconds: Double) -> String {
        let claims = Data(#"{"exp":\#(Int(Date().timeIntervalSince1970 + seconds))}"#.utf8).base64EncodedString()
        return #"{"tokens":{"access_token":"x.\#(claims).y","account_id":"acc"}}"#
    }

    private func codexTokens(expiresIn seconds: Double, home: String = ".codex") {
        TestEnv.write(codexAuth(expiresIn: seconds), to: Paths.home + "/\(home)/auth.json")
    }

    private func codexAccount(_ label: String) -> Account { store.data.accounts.first { $0.agent == .codex && $0.label == label }! }

    /// A full login, with the email and plan that tell accounts apart and a valid token for the cloud list.
    private func codexWorkspace(_ plan: String, token: String, home: String) {
        let who = Data(#"{"email":"me@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"\#(plan)"}}"#.utf8).base64EncodedString()
        let expires = Data(#"{"exp":\#(Int(Date().timeIntervalSince1970 + 3600))}"#.utf8).base64EncodedString()
        TestEnv.write(#"{"tokens":{"id_token":"x.\#(who).y","access_token":"\#(token).\#(expires).y","account_id":"acc-\#(token)"}}"#,
                      to: Paths.home + "/\(home)/auth.json")
    }

    /// An app server that renews the login in one folder and answers every question.
    private func codexProgram(renews folder: String) {
        program("codex", """
            [ "$1" = app-server ] || exit 1
            while read -r line; do
              echo "$line" >> "$home/codex-asked.log"
              case "$line" in *account/read*) [ "$CODEX_HOME" = "$home/\(folder)" ] && echo '\(codexAuth(expiresIn: 3600))' > "$CODEX_HOME/auth.json" ;; esac
              case "$line" in *'"id":1'*) echo '{"id":1,"result":{}}'; exit 0 ;; esac
            done
            """)
    }

    private func program(_ name: String, _ script: String) {
        let path = Paths.home + "/.local/bin/" + name
        TestEnv.write("#!/bin/bash\nhome='\(Paths.home)'\necho \"\(name) $*\" >> \"$home/runs.log\"\n\(script)\n", to: path)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// Lets the main thread run until `condition` holds, for up to 10 seconds.
    private func waitFor(_ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(10)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return condition()
    }

    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}
