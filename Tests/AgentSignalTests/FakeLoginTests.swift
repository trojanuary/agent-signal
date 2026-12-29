import Foundation
import XCTest
@testable import AgentSignal

/// The online checks, end to end, with fake logins instead of real ones, so they run on GitHub too.
/// - Claude: a fake ~/.claude/.credentials.json and ~/.claude.json, and a fake Anthropic server
///   (FakeServer below) that answers every web request. No request leaves the test.
/// - Codex: a fake `codex` program in the fake home's ~/.local/bin that answers like the real one.
/// With a fake home, AgentSignal never reads the real keychain or runs the real Codex CLI.
@MainActor
final class FakeLoginTests: AgentSignalTestCase {
    let soon = Date().addingTimeInterval(3 * 3600)
    var claudeAccountUsage: [UsageWindow] = []

    override func setUp() {
        super.setUp()
        UserDefaults.standard.set(true, forKey: "setupDone")   // the checks wait for setup (see Store.setupDone)
        Online.offline = false          // CI sets AGENTSIGNAL_OFFLINE; nothing here leaves the test anyway
        MainActor.assumeIsolated {     // tests run on the main thread
            Online.lastRequest = [:]
            Online.backoffUntil = [:]
        }
        FakeServer.reset()
        MainActor.assumeIsolated { Online.session = Online.makeSession(protocols: [FakeServer.self]) }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            Online.session.invalidateAndCancel()
            Online.session = Online.makeSession()
        }
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        UserDefaults.standard.removeObject(forKey: "setupDone")
        super.tearDown()
    }

    // MARK: Claude

    func test_L01_liveClaudeUsageWithAFakeLogin() {
        fakeClaudeLogin(expiresIn: 3600)
        FakeServer.routes["/api/oauth/usage"] = (200, """
            {"five_hour":{"utilization":34,"resets_at":"\(iso(soon))"},"seven_day":{"utilization":91,"resets_at":"\(iso(soon))"}}
            """)
        let store = Store(live: false)
        store.discoverAccounts()
        store.fetchLiveClaudeUsage(now: true)

        XCTAssertTrue(waitFor { !self.claudeUsage(store).isEmpty }, "usage arrives from the fake server")
        XCTAssertEqual(claudeUsage(store).first { $0.name == "5-hour" }?.usedPercent, 34)
        XCTAssertEqual(claudeUsage(store).first { $0.name == "Weekly" }?.usedPercent, 91)
        XCTAssertTrue(store.attention.contains { $0.text.contains("Weekly 91%") }, "91% shows in Attention")

        let request = FakeServer.requests.first
        XCTAssertEqual(request?.httpMethod, "GET", "read-only")
        XCTAssertEqual(request?.url?.host, "api.anthropic.com")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer fake-token-123", "uses the login from the file")
    }

    func test_L02_oldClaudeTokenSendsNothingAndGivesNoAlert() {
        fakeClaudeLogin(expiresIn: -60)
        let store = Store(live: false)
        store.discoverAccounts()
        store.fetchLiveClaudeUsage(now: true)
        store.fetchCloudSessions(now: true)
        pause(1)
        XCTAssertTrue(FakeServer.requests.isEmpty, "an old token is never sent; AgentSignal waits for Claude Code to renew it")
        XCTAssertTrue(store.claudeUsagePaused.contains(Paths.claude), "the card says why it isn't updating")
        XCTAssertTrue(store.claudeCloudPaused.contains(Paths.claude), "and that cloud sessions wait too")
        XCTAssertTrue(Online.claudeLoginProblem(home: Paths.claude)?.contains("expired") == true, "AgentSignal check says so instead of \"no answer\"")
        XCTAssertFalse(store.attention.contains { $0.id.hasPrefix("claude sign-in") }, "it happens every day, so it's no alert")
    }

    func test_L15_cloudSessionsResumeOnceTheTokenIsRenewed() {
        fakeClaudeLogin(expiresIn: -60)
        let store = Store(live: false)
        store.fetchCloudSessions(now: true)
        XCTAssertTrue(store.claudeCloudPaused.contains(Paths.claude))

        fakeClaudeLogin(expiresIn: 3600)
        FakeServer.routes["/v1/code/sessions"] = (200, #"{"data":[]}"#)
        Online.lastRequest = [:]
        store.fetchCloudSessions(now: true)
        XCTAssertTrue(waitFor { store.claudeCloudPaused.isEmpty }, "the note goes away with the first answer")
        XCTAssertNil(Online.claudeLoginProblem(home: Paths.claude))
    }

    func test_L12_nothingIsSentBeforeSetupIsDone() {
        UserDefaults.standard.removeObject(forKey: "setupDone")   // first launch, setup window still open
        fakeClaudeLogin(expiresIn: 3600)
        FakeServer.routes["/api/oauth/usage"] = (200, #"{"five_hour":{"utilization":34}}"#)
        let store = Store(live: false)
        store.discoverAccounts()
        store.fetchLiveClaudeUsage(now: true)
        store.fetchCloudSessions(now: true)
        store.checkSignInEnds()
        pause(1)
        XCTAssertTrue(FakeServer.requests.isEmpty)
        XCTAssertEqual(store.claudeSignInEnds, [:], "the sign-in isn't even read")
    }

    func test_L10_warnsTwoDaysBeforeClaudeSignInEnds() {
        defer { UserDefaults.standard.removeObject(forKey: "signInWarned") }
        let store = Store(live: false)
        fakeClaudeLogin(expiresIn: 3600, signInEndsIn: 10)
        store.checkSignInEnds()
        XCTAssertFalse(store.attention.contains { $0.text.hasPrefix("Claude Code's sign-in ends") }, "ten days away: nothing yet")

        fakeClaudeLogin(expiresIn: 3600, signInEndsIn: 1.5)
        store.checkSignInEnds()
        let item = store.attention.first { $0.text.hasPrefix("Claude Code's sign-in ends") }
        XCTAssertNotNil(item, "inside two days: it shows in Attention")
        if case .copy(let command)? = item?.action { XCTAssertEqual(command, "claude auth login") } else { XCTFail("click copies the command") }
        XCTAssertTrue(FakeServer.requests.isEmpty, "read on this Mac only; nothing is sent")
    }

    func test_L03_claudeCloudSessionsWithAFakeLogin() {
        fakeClaudeLogin(expiresIn: 3600)
        FakeServer.routes["/v1/code/sessions"] = (200, """
            {"data":[{"id":"session_fake1","status":"active","worker_status":"running","last_event_at":"\(iso(Date()))",
                      "external_metadata":{"title":"Fix the login page","repo":"acme/web-app"}}]}
            """)
        let store = Store(live: false)
        store.fetchCloudSessions(now: true)

        XCTAssertTrue(waitFor { store.data.sessions.contains { $0.id == "session_fake1" } })
        let s = store.data.sessions.first { $0.id == "session_fake1" }
        XCTAssertEqual(s?.status, .working)
        XCTAssertEqual(s?.machine, "Cloud")
        XCTAssertEqual(s?.title, "Fix the login page")
        XCTAssertEqual(store.data.projects.first { $0.id == s?.projectID }?.name, "web-app", "the repo name becomes the project")
        let request = FakeServer.requests.first
        XCTAssertEqual(request?.value(forHTTPHeaderField: "x-organization-uuid"), "org-fake", "organization from ~/.claude.json")
        XCTAssertEqual(request?.httpMethod, "GET")

        // The session leaves the list: it becomes Stopped.
        FakeServer.routes["/v1/code/sessions"] = (200, #"{"data":[]}"#)
        Online.lastRequest = [:]
        store.fetchCloudSessions(now: true)
        XCTAssertTrue(waitFor { store.data.sessions.first { $0.id == "session_fake1" }?.status == .stopped })
    }

    func test_L11_claudeProjectThreadsAreAskedForByID() {
        fakeClaudeLogin(expiresIn: 3600)
        TestEnv.write(#"{"entries":[{"sessionId":"cse_t1","folders":["/Users/me/AgentFS"]}]}"#,
                      to: ClaudeApp.coworkFolder + "/acct/org/remote-session-spaces.json")
        FakeServer.routes["/v1/code/sessions"] = (200, #"{"data":[]}"#)   // the list leaves project threads out
        FakeServer.routes["/v1/code/sessions/cse_t1"] = (200, """
            {"response_shape":{"id":"cse_t1","title":"Speed up the mount","status":"active","worker_status":"idle",
                               "status_bucket":"blocked","post_turn_summary":{"needs_action":"approve the cache size"},"last_event_at":"\(iso(Date()))"}}
            """)
        let store = Store(live: false)
        store.syncClaudeProjects()
        XCTAssertEqual(store.sessions(status: .untracked).count, 1, "a grey card until the thread is looked up")
        store.fetchCloudSessions(now: true)

        // The grey card already has this id (the newest one in its folder): wait for the lookup to fill it in.
        XCTAssertTrue(waitFor { store.data.sessions.contains { $0.id == "cse_t1" && $0.status != .untracked } })
        let s = store.data.sessions.first { $0.id == "cse_t1" }
        XCTAssertEqual(s?.title, "Speed up the mount")
        XCTAssertEqual(s?.status, .needsYou, "blocked = waiting on you")
        XCTAssertEqual(s?.lastReport, "approve the cache size", "Anthropic's note replaces the grey card's")
        XCTAssertEqual(store.project(s?.projectID)?.name, "AgentFS", "under its Claude app project")
        XCTAssertTrue(FakeServer.requests.allSatisfy { $0.httpMethod == "GET" })

        store.syncClaudeProjects()
        XCTAssertTrue(store.sessions(status: .untracked).isEmpty, "the grey card is hidden once every thread has its own")
        pause(0.5)
        XCTAssertNotEqual(store.data.sessions.first { $0.id == "cse_t1" }?.status, .stopped, "missing from the list doesn't stop it")
    }

    func test_L04_tooManyRequestsBacksOffForAnHour() {
        fakeClaudeLogin(expiresIn: 3600)
        FakeServer.routes["/api/oauth/usage"] = (429, "{}")
        let store = Store(live: false)
        store.discoverAccounts()
        store.fetchLiveClaudeUsage(now: true)
        XCTAssertTrue(waitFor { Online.backoffUntil["usage " + Paths.claude] != nil })
        XCTAssertGreaterThan(Online.backoffUntil["usage " + Paths.claude]!.timeIntervalSinceNow, 3500)

        Online.lastRequest = [:]          // even the refresh button doesn't ask again
        store.fetchLiveClaudeUsage(now: true)
        pause(0.5)
        XCTAssertEqual(FakeServer.requests.count, 1)
    }

    // MARK: Codex

    func test_L05_liveCodexUsageFromAFakeCodexProgram() {
        fakeCodexProgram()
        fakeCodexLogin(TestEnv.home + "/.codex")
        let store = Store(live: false)
        store.fetchLiveCodexUsage(now: true)

        let codex = { store.data.accounts.first { $0.agent == .codex && !$0.usage.isEmpty } }
        XCTAssertTrue(waitFor { codex() != nil }, "limits arrive from the fake app server")
        XCTAssertEqual(codex()?.plan, "Business Prolite")
        XCTAssertEqual(codex()?.label, "Business")
        XCTAssertEqual(codex()?.usage.first { $0.name == "5-hour" }?.usedPercent, 40)
        XCTAssertEqual(codex()?.usage.first { $0.name == "Weekly" }?.usedPercent, 12)
    }

    func test_L06_codexCloudTasksAndAnExpiredCodexLogin() {
        fakeCodexProgram()
        fakeCodexLogin(TestEnv.home + "/.codex")
        fakeCodexLogin(TestEnv.home + "/.codex-old", expired: true)
        let store = Store(live: false)
        store.fetchCloudSessions(now: true)

        XCTAssertTrue(waitFor { store.data.sessions.contains { $0.id == "task_e_fake" } && !store.signInNeeded.isEmpty })
        let task = store.data.sessions.first { $0.id == "task_e_fake" }
        XCTAssertEqual(task?.status, .working)
        XCTAssertEqual(task?.agent, .codex)
        XCTAssertEqual(store.signInNeeded, [TestEnv.home + "/.codex-old"])
        let login = store.attention.first { $0.id.hasPrefix("login ") }
        XCTAssertEqual(login?.text, "Codex login in ~/.codex-old has expired")
        if case .copy(let command)? = login?.action {
            XCTAssertEqual(command, "CODEX_HOME=~/.codex-old codex login")
        } else {
            XCTFail("clicking it copies the sign-in command")
        }

        // The only things AgentSignal ever asks the Codex program for.
        let calls = (try? String(contentsOfFile: TestEnv.home + "/codex-calls.log")) ?? ""
        for call in calls.split(separator: "\n") {
            XCTAssertTrue(call.hasSuffix(" cloud list --json --limit 20") || call.hasSuffix(" app-server"), "unexpected: \(call)")
        }
        XCTAssertTrue(FakeServer.requests.isEmpty, "Codex checks go through Codex's own program, not AgentSignal's network code")
    }

    func test_L13_codexCloudSessionsShowWhenOneWaitsForYou() {
        turnOnCodexCloudSessions()
        fakeCodexLogin(TestEnv.home + "/.codex", accessToken: fakeToken(expiresIn: 3600))
        FakeServer.routes["/v1/threads"] = (200, codexThreads(status: #"{"type":"active","activeFlags":[]}"#))
        FakeServer.routes[Online.codexListenURL.path] = (200, news + question)
        let store = Store(live: false)
        let look = {
            Online.lastRequest = [:]
            store.fetchCloudSessions(now: true)
        }
        let status = { store.data.sessions.first { $0.id == "6b31cf4b" }?.status }

        look()
        XCTAssertTrue(waitFor { status() == .needsYou }, "the list only says active; the open question shows it waits")
        XCTAssertEqual(store.data.sessions.first { $0.id == "6b31cf4b" }?.title, "Ask permission to test")
        XCTAssertEqual(store.data.sessions.first { $0.id == "6b31cf4b" }?.machine, "Cloud")

        // Listening fails once: that says nothing about the question.
        FakeServer.routes[Online.codexListenURL.path] = (503, "")
        FakeServer.requests = []
        look()
        XCTAssertTrue(waitFor { FakeServer.requests.count == 2 })
        pause(0.5)
        XCTAssertEqual(status(), .needsYou)

        // You answered it: it works on, and only news arrives until AgentSignal hangs up.
        FakeServer.routes[Online.codexListenURL.path] = (200, news)
        FakeServer.staysConnected = [Online.codexListenURL.path]
        look()
        XCTAssertTrue(waitFor { status() == .working })

        // Its turn is over: nobody listens to it any more.
        FakeServer.routes["/v1/threads"] = (200, codexThreads(status: #"{"type":"idle"}"#))
        FakeServer.requests = []
        look()
        XCTAssertTrue(waitFor { status() == .finished })
        XCTAssertEqual(FakeServer.requests.map(\.httpMethod), ["GET"])
    }

    func test_L14_codexLoginIsOnlySentOnceYouTurnItOnAndWhileItIsValid() {
        FakeServer.routes["/v1/threads"] = (200, codexThreads(status: #"{"type":"idle"}"#))
        fakeCodexLogin(TestEnv.home + "/.codex", accessToken: fakeToken(expiresIn: 3600))
        let store = Store(live: false)
        store.fetchCloudSessions(now: true)
        pause(0.5)
        XCTAssertTrue(FakeServer.requests.isEmpty, "off by default")

        turnOnCodexCloudSessions()
        fakeCodexLogin(TestEnv.home + "/.codex", accessToken: fakeToken(expiresIn: -60))
        store.fetchCloudSessions(now: true)
        pause(0.5)
        XCTAssertTrue(FakeServer.requests.isEmpty, "an expired token is never sent; Codex renews it")
        XCTAssertTrue(store.signInNeeded.isEmpty)

        let token = fakeToken(expiresIn: 3600)
        fakeCodexLogin(TestEnv.home + "/.codex", accessToken: token)
        Online.lastRequest = [:]
        store.fetchCloudSessions(now: true)
        XCTAssertTrue(waitFor { !FakeServer.requests.isEmpty })
        let request = FakeServer.requests.first
        XCTAssertEqual(request?.url?.host, "codex-cloud-backend.chatgpt.com")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Chatgpt-Account-Id"), "acc-fake")
    }

    // MARK: Antigravity

    func test_L07_refreshAsksAgyForUsage() {
        let path = TestEnv.home + "/.local/bin/agy"
        TestEnv.write(#"""
            #!/bin/bash
            echo "$*" >> "$(dirname "$0")/agy-calls.log"
            printf 'Gemini Models\tWeekly Limit Remaining\t70%%\t\#(ISO8601DateFormatter().string(from: Date() + 6 * 86400))\n'
            printf 'Gemini Models\tFive Hour Limit Remaining\t100%%\t\#(ISO8601DateFormatter().string(from: Date() + 5 * 3600))\n'
            printf 'Claude and GPT models\tWeekly Limit Remaining\t10%%\t1970-01-01T00:00:00Z\n'
            """#, to: path)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)

        let store = Store(live: false)
        XCTAssertNil(try? String(contentsOfFile: TestEnv.home + "/.local/bin/agy-calls.log"), "nothing runs agy until you click refresh")
        UserDefaults.standard.removeObject(forKey: "agyUsage")
        defer { UserDefaults.standard.removeObject(forKey: "agyUsage") }
        store.refreshUsageNow()
        XCTAssertNil(try? String(contentsOfFile: TestEnv.home + "/.local/bin/agy-calls.log"), "nor until you allow it (off by default)")
        UserDefaults.standard.set(true, forKey: "agyUsage")
        store.refreshUsageNow()

        let agy = { store.data.accounts.first { $0.agent == .agy } }
        XCTAssertTrue(waitFor { !(agy()?.usage.isEmpty ?? true) })
        XCTAssertEqual(agy()?.usage.map(\.name), ["5-hour", "Weekly"], "only the Gemini models")
        XCTAssertEqual(agy()?.usage.first { $0.name == "Weekly" }?.usedPercent, 30)
        XCTAssertNotNil(agy()?.usage.first { $0.name == "Weekly" }?.resetsAt)
        XCTAssertEqual(agy()?.usage.first { $0.name == "5-hour" }?.usedPercent, 0)
        XCTAssertNil(agy()?.usage.first { $0.name == "5-hour" }?.resetsAt, "an unused window shows no reset time")
        XCTAssertEqual(try? String(contentsOfFile: TestEnv.home + "/.local/bin/agy-calls.log"), "-p /usage\n")
    }

    func test_L08_agyUsageInTerminalLayoutIsReadToo() {
        let text = """
            Quota:
            Gemini Models          Weekly Limit Remaining     70%  \(localTime(in: 6 * 86400, "yyyy-MM-dd HH:mm")) PST
            Gemini Models          Five Hour Limit Remaining  100%  \(localTime(in: 5 * 3600, "yyyy-MM-dd HH:mm")) PST
            Claude and GPT models  Weekly Limit Remaining     10%  1969-12-31 16:00 PST
            """
        let windows = Online.parseAgyUsage(text)
        XCTAssertEqual(windows.map(\.name), ["5-hour", "Weekly"])
        XCTAssertEqual(windows.last?.usedPercent, 30)
        XCTAssertNotNil(windows.last?.resetsAt)
    }

    func test_L09_aSecondCodexLoginForTheSameWorkspaceAddsNoCard() {
        fakeCodexProgram()
        fakeCodexLogin(TestEnv.home + "/.codex")
        fakeCodexLogin(TestEnv.home + "/.codex-work")
        // Both folders are logged in to Business, the workspace their limits are for.
        let claims = Data(#"{"https://api.openai.com/auth":{"chatgpt_plan_type":"business"}}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        for folder in ["/.codex", "/.codex-work"] {
            TestEnv.write(#"{"tokens":{"id_token":"eyJhbGciOiJub25lIn0.\#(claims).sig"}}"#, to: TestEnv.home + folder + "/auth.json")
        }
        let store = Store(live: false)
        store.fetchLiveCodexUsage(now: true)
        XCTAssertTrue(waitFor { store.data.accounts.contains { $0.agent == .codex && !$0.usage.isEmpty } })
        store.fetchCloudSessions(now: true)   // cloud tasks don't say their workspace
        XCTAssertTrue(waitFor { store.data.sessions.contains { $0.id == "task_e_fake" } })
        pause(0.5)
        XCTAssertEqual(store.data.accounts.filter { $0.agent == .codex }.count, 1, "both folders are the same Business workspace: one card")
    }

    // MARK: Fakes

    private func fakeClaudeLogin(expiresIn seconds: Double, signInEndsIn days: Double = 30) {
        let expires = Int((Date().timeIntervalSince1970 + seconds) * 1000)
        let ends = Int((Date().timeIntervalSince1970 + days * 86400) * 1000)
        TestEnv.write(#"{"claudeAiOauth":{"accessToken":"fake-token-123","expiresAt":\#(expires),"refreshTokenExpiresAt":\#(ends)}}"#,
                      to: TestEnv.home + "/.claude/.credentials.json")
        TestEnv.write(#"{"oauthAccount":{"emailAddress":"you@example.com","organizationUuid":"org-fake"}}"#,
                      to: TestEnv.home + "/.claude.json")
    }

    /// A Codex login folder. The fake program reads the files in it to decide what to answer.
    private func fakeCodexLogin(_ home: String, expired: Bool = false, accessToken: String? = nil) {
        let tokens = accessToken.map { #"{"access_token":"\#($0)","account_id":"acc-fake"}"# } ?? "{}"
        TestEnv.write(#"{"tokens":\#(tokens)}"#, to: home + "/auth.json")
        if expired { TestEnv.write("", to: home + "/fake-expired") }
        let resets = Int(soon.timeIntervalSince1970)
        TestEnv.write(#"""
            {"id":1,"result":{"rateLimits":{"limitId":"codex","planType":"self_serve_business_prolite","primary":{"usedPercent":40,"windowDurationMins":300,"resetsAt":\#(resets)},"secondary":{"usedPercent":12,"windowDurationMins":10080,"resetsAt":\#(resets)}},"rateLimitsByLimitId":{}}}
            """#, to: home + "/fake-limits.json")
        TestEnv.write(#"""
            {"tasks":[{"id":"task_e_fake","title":"Add tests","task_status_display":"in_progress","updated_at":"\#(iso(Date()))","environment_label":"acme/web-app"}],"cursor":null}
            """#, to: home + "/fake-tasks.json")
    }

    private func turnOnCodexCloudSessions() {
        UserDefaults.standard.set(true, forKey: "codexCloudSessions")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: "codexCloudSessions") }
    }

    private func fakeToken(expiresIn seconds: Double) -> String {
        let claims = Data(#"{"exp":\#(Int(Date().timeIntervalSince1970 + seconds))}"#.utf8).base64EncodedString()
        return "fake." + claims.replacingOccurrences(of: "=", with: "") + ".sig"
    }

    private func codexThreads(status: String) -> String {
        let now = Int(Date().timeIntervalSince1970)
        return #"{"data":[{"id":"6b31cf4b","name":"Ask permission to test","status":\#(status),"createdAt":\#(now - 60),"updatedAt":\#(now)}],"nextCursor":null}"#
    }

    /// What OpenAI sends to a listener: 5 bytes with the length, then field 1 (news) or field 2 (a question for you).
    private let news = "\0\0\0\0\u{4}\u{0A}\u{2}hi"
    private let question = "\0\0\0\0\u{4}\u{12}\u{2}ok"

    /// A stand-in for the `codex` program: answers `app-server` and `cloud list` like the real one.
    private func fakeCodexProgram() {
        let path = TestEnv.home + "/.local/bin/codex"
        TestEnv.write(#"""
            #!/bin/bash
            echo "$CODEX_HOME $*" >> "$(dirname "$CODEX_HOME")/codex-calls.log"
            case "$1" in
              app-server)
                while read -r line; do
                  case "$line" in
                    *'"id":0'*) echo '{"id":0,"result":{}}'; echo '{"method":"account/updated","params":{}}' ;;
                    *'"id":1'*) cat "$CODEX_HOME/fake-limits.json"; echo; exit 0 ;;
                  esac
                done ;;
              cloud)
                if [ -f "$CODEX_HOME/fake-expired" ]; then echo "Error: 401 Unauthorized" >&2; exit 1; fi
                cat "$CODEX_HOME/fake-tasks.json" ;;
            esac
            """#, to: path)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    private func claudeUsage(_ store: Store) -> [UsageWindow] {
        store.data.accounts.first { $0.agent == .claude }?.usage ?? []
    }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// Lets the main thread run (answers arrive there) until `condition` holds, for up to 10 seconds.
    private func waitFor(_ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(10)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return condition()
    }

    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}

/// Answers every web request inside the tests, so nothing reaches the internet.
/// `routes` maps a URL path to the status and body to answer with; anything else gets 404.
final class FakeServer: URLProtocol {
    nonisolated(unsafe) static var routes: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []

    /// Answers that depend on more than the path, such as which login asks. Tried before `routes`.
    nonisolated(unsafe) static var answers: (URLRequest) -> (Int, String)? = { _ in nil }

    /// Paths whose answer never ends, like a live connection.
    nonisolated(unsafe) static var staysConnected: Set<String> = []

    static func reset() { routes = [:]; requests = []; staysConnected = []; answers = { _ in nil } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        FakeServer.requests.append(request)
        let (status, body) = FakeServer.answers(request) ?? FakeServer.routes[request.url?.path ?? ""] ?? (404, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        if !FakeServer.staysConnected.contains(request.url?.path ?? "") { client?.urlProtocolDidFinishLoading(self) }
    }
}
