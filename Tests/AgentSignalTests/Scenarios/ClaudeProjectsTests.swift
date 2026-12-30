import XCTest
@testable import AgentSignal

/// Claude projects whose threads never got a folder on this Mac. A fake Anthropic server answers with
/// made-up projects and threads, shaped like the real answers. No request leaves the test.
@MainActor
final class ClaudeProjectsTests: AgentSignalTestCase {
    override func setUp() {
        super.setUp()
        UserDefaults.standard.set(true, forKey: "setupDone")
        Online.offline = false
        FakeServer.reset()
        MainActor.assumeIsolated {
            Online.lastRequest = [:]
            Online.backoffUntil = [:]
            Online.session = Online.makeSession(protocols: [FakeServer.self])
        }
        let expires = Int(Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        TestEnv.write(#"{"claudeAiOauth":{"accessToken":"fake-token","expiresAt":\#(expires)}}"#, to: TestEnv.home + "/.claude/.credentials.json")
        FakeServer.routes["/v1/code/sessions"] = (200, #"{"data":[]}"#)   // the list leaves project threads out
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

    // MARK: The fake server's answers

    private func project(_ name: String, id: String = "chan_1", ago: Double = 60, more: String = "") -> String {
        #"{"id":"\#(id)","name":"\#(name)","last_activity_at":"\#(isoTime(in: -ago))","archived_at":null\#(more)}"#
    }

    private func serve(projects: String..., cursor: String = "") {
        FakeServer.routes["/v1/code/channels"] = (200, #"{"data":[\#(projects.joined(separator: ","))],"next_cursor":"\#(cursor)"}"#)
    }

    /// A thread in the cloud, with its session row.
    private func thread(_ id: String, _ title: String, worker: String = "running", bucket: String = "working", ago: Double = 30, resolved: Bool = false, note: String = "") -> String {
        """
        {"id":"cmsg_\(id)","body":"SECRET MESSAGE","resolved_at":\(resolved ? "\"\(isoTime(in: -ago))\"" : "null"),"bound_sessions":[
          {"id":"\(id)","title":"\(title)","status":"active","status_bucket":"\(bucket)","device_state":"connected","device_route":"desktop_link",
           "session":{"id":"\(id)","title":"\(title)","status":"active","worker_status":"\(worker)","status_bucket":"\(bucket)","environment_kind":"ccs",
                      "connection_status":"connected","created_at":"\(isoTime(in: -7200))","last_event_at":"\(isoTime(in: -ago))",
                      "external_metadata":{"post_turn_summary":{"status_detail":"\(note)"}}}}]}
        """
    }

    /// A thread on a computer: the answer has no session row for it.
    private func remoteThread(_ id: String, _ title: String, bucket: String = "working", state: String = "connected") -> String {
        """
        {"id":"cmsg_\(id)","created_at":"\(isoTime(in: -600))","last_reply_at":"\(isoTime(in: -40))","bound_sessions":[
          {"id":"\(id)","title":"\(title)","status":"active","status_bucket":"\(bucket)","device_state":"\(state)","device_route":"remote_control"}]}
        """
    }

    private func serve(threads: String..., of project: String = "chan_1", cursor: String = "") {
        FakeServer.routes["/v1/code/channels/\(project)/timeline"] = (200, #"{"data":[\#(threads.joined(separator: ","))],"next_cursor":"\#(cursor)"}"#)
    }

    private func refresh(_ store: Store, file: StaticString = #filePath, line: UInt = #line, until done: @escaping () -> Bool) {
        Online.lastRequest = [:]
        store.fetchCloudSessions(now: true)
        XCTAssertTrue(waitFor(done), file: file, line: line)
    }

    /// Lets a refresh finish when nothing is expected to change.
    private func refresh(_ store: Store) {
        Online.lastRequest = [:]
        store.fetchCloudSessions(now: true)
        pause(0.5)
    }

    private func waitFor(_ done: () -> Bool) -> Bool {
        let end = Date() + 5
        while !done(), Date() < end { pause(0.02) }
        return done()
    }

    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date() + seconds) }

    private func card(_ store: Store, _ id: String) -> Session? { store.data.sessions.first { $0.id == id } }

    // MARK: Tests

    func test_aThreadWithNoFolderOnThisMacShowsUp() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_a", "Plan the solver"), thread("cse_b", "Check the grids", worker: "idle", bucket: "blocked", note: "pick a grid"))
        let store = Store(live: false)
        refresh(store) { store.data.sessions.count == 2 }

        XCTAssertEqual(card(store, "cse_a")?.status, .working)
        XCTAssertEqual(card(store, "cse_a")?.title, "Plan the solver")
        XCTAssertEqual(card(store, "cse_a")?.machine, "Cloud")
        XCTAssertEqual(store.project(card(store, "cse_a")?.projectID)?.name, "Wind-Tunnel")
        XCTAssertEqual(card(store, "cse_b")?.status, .needsYou)
        XCTAssertEqual(card(store, "cse_b")?.lastReport, "pick a grid")
        XCTAssertEqual(store.data.projects.count, 1)

        XCTAssertTrue(FakeServer.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "api.anthropic.com" })
        let saved = String(decoding: (try? JSONEncoder().encode(store.data)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(saved.contains("SECRET MESSAGE"), "messages in the answer are never kept")
    }

    func test_itFollowsTheThreadAndTheOtherListDoesNotStopIt() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_a", "Plan the solver"))
        let store = Store(live: false)
        refresh(store) { self.card(store, "cse_a")?.status == .working }
        store.syncCloud([], agent: .claude, home: Paths.claude)
        XCTAssertEqual(card(store, "cse_a")?.status, .working, "missing from the cloud list says nothing about it")

        serve(threads: thread("cse_a", "Solver plan", worker: "idle", bucket: "completed", ago: 1))
        refresh(store) { self.card(store, "cse_a")?.status == .finished }
        XCTAssertEqual(card(store, "cse_a")?.title, "Solver plan")

        // After a restart, the cloud list may answer first.
        store.save()
        let again = Store(live: false)
        again.syncCloud([], agent: .claude, home: Paths.claude)
        XCTAssertEqual(card(again, "cse_a")?.status, .finished)
    }

    func test_resolvedOldAndDeletedThreads() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_done", "Resolved", worker: "idle", bucket: "completed", resolved: true),
              thread("cse_busy", "Resolved but working", resolved: true),
              thread("cse_old", "From last week", worker: "idle", bucket: "blocked", ago: 7 * 86400),
              thread("cse_a", "Plan the solver"))
        let store = Store(live: false)
        refresh(store) { self.card(store, "cse_a") != nil }
        XCTAssertEqual(Set(store.data.sessions.map(\.id)), ["cse_a", "cse_busy"])

        // Half a list proves nothing; a whole one without the thread does.
        serve(threads: thread("cse_busy", "Resolved but working"), cursor: "page2")
        refresh(store)
        XCTAssertEqual(card(store, "cse_a")?.status, .working)
        serve(threads: thread("cse_busy", "Resolved but working"))
        refresh(store) { self.card(store, "cse_a")?.status == .stopped }

        // The project was archived.
        serve(projects: project("Wind-Tunnel").replacingOccurrences(of: "null", with: "\"\(isoTime(in: -5))\""))
        refresh(store) { self.card(store, "cse_busy")?.status == .stopped }
    }

    func test_onlyBusyProjectsAreLookedInto() {
        serve(projects: project("Wind-Tunnel"), project("Last year", id: "chan_2", ago: 9 * 86400))
        serve(threads: thread("cse_a", "Plan the solver"))
        serve(threads: thread("cse_z", "Old"), of: "chan_2")
        let store = Store(live: false)
        refresh(store) { self.card(store, "cse_a") != nil }
        pause(0.2)
        XCTAssertFalse(FakeServer.requests.contains { $0.url?.path.contains("chan_2") == true })

        // Quiet for days, but a card of it is still going: it is followed.
        serve(projects: project("Wind-Tunnel", ago: 3 * 86400))
        serve(threads: thread("cse_a", "Plan the solver", worker: "idle", bucket: "blocked", ago: 1))
        refresh(store) { self.card(store, "cse_a")?.status == .needsYou }
    }

    func test_aThreadOnThisMacGetsNoSecondCard() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: remoteThread("cse_mine", "Runs here"), remoteThread("cse_other", "Runs elsewhere"), remoteThread("cse_off", "Computer off", bucket: "completed", state: "disconnected"))
        let store = Store(live: false)
        let folder = store.newProject(named: "My tunnel", folder: "/Users/me/tunnel")
        var local = Session(id: "local-1", agent: .claude, machine: "This Mac", folder: "/Users/me/tunnel", title: "Runs here", runsIn: .claudeApp, started: Date())
        local.bridgeID = "mine"
        local.projectID = folder.id
        local.status = .working
        store.data.sessions = [local]
        refresh(store) { self.card(store, "cse_other") != nil }

        XCTAssertEqual(Set(store.data.sessions.map(\.id)), ["local-1", "cse_other"])
        XCTAssertEqual(card(store, "cse_other")?.machine, "Another computer")
        XCTAssertEqual(card(store, "cse_other")?.projectID, folder.id, "joins the project that already holds this Claude project's threads")
    }

    /// A session on this Mac that a project thread started. The Claude app never titled it; its first message names the thread.
    private func sessionOnThisMac(_ id: String, thread: String, in store: Store) {
        let relay = #"<relay from="coordinator" session="session_\#(thread)" current-time="2026-12-29T00:18:44Z" reason="spawn"><note>Read-only check, change nothing.</note></relay>"#
        let line = try! JSONSerialization.data(withJSONObject: ["type": "user", "isMeta": true, "message": ["role": "user", "content": relay]])
        let path = TestEnv.home + "/.claude/projects/-w-tunnel/\(id).jsonl"
        TestEnv.write(String(decoding: line, as: UTF8.self) + "\n" + #"{"type":"ai-title","aiTitle":"Local session (from a project)","sessionId":"x"}"# + "\n", to: path)
        var s = Session(id: id, agent: .claude, machine: "This Mac", folder: "/w/tunnel", title: "tunnel", runsIn: .claudeApp)
        s.transcriptPath = path
        store.data.sessions.append(s)
    }

    func test_aSessionOnThisMacTakesTheTitleOfItsThread() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_a", "Plan the solver"), thread("cse_b", "Local session (from a project)"))
        let store = Store(live: false)
        for (id, thread) in [("one", "a"), ("two", "a"), ("untitled", "b"), ("unknown", "zzz"), ("mine", "a")] { sessionOnThisMac(id, thread: thread, in: store) }
        store.nameClaudeSessions()
        XCTAssertEqual(card(store, "one")?.title, "Read-only check, change nothing", "until the title is looked up")
        store.edit("mine") { $0.title = "My name" }

        refresh(store) { self.card(store, "one")?.cloudTitle != nil }
        store.nameClaudeSessions()
        XCTAssertEqual(card(store, "one")?.title, "Plan the solver")
        XCTAssertEqual(card(store, "two")?.title, "Plan the solver", "one thread can run several sessions here")
        XCTAssertEqual(card(store, "untitled")?.title, "Read-only check, change nothing", "the default name is no title")
        XCTAssertEqual(card(store, "unknown")?.title, "Read-only check, change nothing")
        XCTAssertEqual(card(store, "mine")?.title, "My name")
        XCTAssertEqual(card(store, "cse_a")?.title, "Plan the solver", "the thread's own cloud card stays")

        // The thread is renamed, and the app restarts.
        serve(threads: thread("cse_a", "Solver plan"))
        refresh(store) { self.card(store, "one")?.cloudTitle == "Solver plan" }
        store.nameClaudeSessions()
        XCTAssertEqual(card(store, "one")?.title, "Solver plan")
        store.save()
        let again = Store(live: false)
        again.nameClaudeSessions()
        XCTAssertEqual(card(again, "one")?.title, "Solver plan", "kept without asking again")
    }

    func test_aThreadThatRunsOnThisMacUsesItsOwnTitleFirst() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_a", "The thread that started it"), remoteThread("cse_y", "Install the build"))
        let store = Store(live: false)
        sessionOnThisMac("one", thread: "a", in: store)
        store.data.sessions[0].bridgeID = "y"
        store.nameClaudeSessions()
        refresh(store) { self.card(store, "one")?.cloudTitle != nil }
        store.nameClaudeSessions()
        XCTAssertEqual(card(store, "one")?.title, "Install the build")
    }

    func test_aRemovedThreadStaysAway() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_a", "Plan the solver"))
        let store = Store(live: false)
        refresh(store) { self.card(store, "cse_a") != nil }
        store.remove(card(store, "cse_a")!)
        refresh(store)
        XCTAssertNil(card(store, "cse_a"))
    }

    func test_aThreadThatGetsAFolderLaterKeepsItsOneCard() {
        serve(projects: project("Wind-Tunnel"))
        serve(threads: thread("cse_a", "Plan the solver"))
        let store = Store(live: false)
        refresh(store) { self.card(store, "cse_a") != nil }

        // The Claude app names the same thread session_a.
        TestEnv.write(#"{"entries":[{"sessionId":"session_a","folders":["/Users/me/tunnel-data"]}]}"#, to: ClaudeApp.coworkFolder + "/acct/org/remote-session-spaces.json")
        FakeServer.routes["/v1/code/sessions/session_a"] = (200, #"{"response_shape":{"id":"cse_a","title":"Plan the solver","status":"active","worker_status":"idle","status_bucket":"blocked","last_event_at":"\#(isoTime(in: 0))"}}"#)
        refresh(store) { self.card(store, "session_a")?.status == .needsYou }
        XCTAssertEqual(store.data.sessions.count, 1)
        XCTAssertEqual(store.project(store.data.sessions[0].projectID)?.name, "Wind-Tunnel")
    }

    func test_nothingIsAskedWithCloudSessionsOff() {
        UserDefaults.standard.set(false, forKey: "cloudSessions")
        defer { UserDefaults.standard.removeObject(forKey: "cloudSessions") }
        serve(projects: project("Wind-Tunnel"))
        refresh(Store(live: false))
        XCTAssertTrue(FakeServer.requests.isEmpty)
    }
}
