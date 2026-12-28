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
        XCTAssertTrue(store.claudeUsagePaused && store.claudeCloudPaused)
        XCTAssertEqual(runs, [], "↻ never runs claude")
        XCTAssertTrue(FakeServer.requests.isEmpty, "and never sends an old token")

        store.hardRefresh(.claude)
        XCTAssertTrue(store.refreshing.contains(.claude), "↻ spins while Claude Code runs")
        XCTAssertTrue(waitFor { self.claudeWeekly == 61 && self.card("cloud1") != nil }, "though ↻ was clicked seconds ago")
        XCTAssertEqual(runs, ["claude auth status"], "it signs nothing in and sends no message")
        XCTAssertFalse(store.claudeUsagePaused || store.claudeCloudPaused, "the note on the card goes away")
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
        XCTAssertTrue(waitFor { !self.store.claudeSignInExpired })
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
        XCTAssertTrue(waitFor { Online.backoffUntil["usage"] != nil })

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
        XCTAssertEqual(runs, ["claude auth status"])
    }

    /// A day goes by with a token that ran out, and the app restarts: nothing renews it until you ask.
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

    /// Every run of a fake program: "claude auth status".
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

    /// Like the real one, it saves a new token, or an empty one when the sign-in has ended.
    private func claudeProgram(renews: Bool) {
        let login = renews ? claudeLoginText("renewed", expiresIn: 3600) : #"{"claudeAiOauth":{"accessToken":"","expiresAt":0}}"#
        program("claude", "echo '\(login)' > \"$home/.claude/.credentials.json\"")
    }

    private func codexAuth(expiresIn seconds: Double) -> String {
        let claims = Data(#"{"exp":\#(Int(Date().timeIntervalSince1970 + seconds))}"#.utf8).base64EncodedString()
        return #"{"tokens":{"access_token":"x.\#(claims).y","account_id":"acc"}}"#
    }

    private func codexTokens(expiresIn seconds: Double, home: String = ".codex") {
        TestEnv.write(codexAuth(expiresIn: seconds), to: Paths.home + "/\(home)/auth.json")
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
