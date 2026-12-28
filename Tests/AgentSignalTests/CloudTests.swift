import XCTest
@testable import AgentSignal

/// Cloud sessions: Claude Code on the web and Codex cloud tasks. Only the parsing and how they
/// show up are tested here; no test goes online.
@MainActor
final class CloudTests: AgentSignalTestCase {
    let now = Date()
    private func iso(_ secondsAgo: Double) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-secondsAgo)) }

    func test_W01_claudeCloudSessionStatuses() {
        let json: [String: Any] = ["data": [
            ["id": "session_run", "status": "active", "worker_status": "running", "last_event_at": iso(10),
             "external_metadata": ["title": "Fix login", "repo": "trojanuary/ai-pm"]],
            ["id": "session_ask", "status": "SESSION_STATUS_ACTIVE", "worker_status": "WORKER_STATUS_REQUIRES_ACTION", "last_event_at": iso(10)],
            ["id": "session_idle", "status": "active", "worker_status": "idle", "last_event_at": iso(60)],
            ["id": "session_old", "status": "paused", "worker_status": "idle", "last_event_at": iso(5 * 3600)],
            ["id": "session_gone", "status": "archived", "last_event_at": iso(10)],
        ]]
        let byID = Dictionary(uniqueKeysWithValues: Online.parseClaudeCloudSessions(json, now: now).map { ($0.id, $0) })
        XCTAssertEqual(byID["session_run"]?.status, .working)
        XCTAssertEqual(byID["session_run"]?.title, "Fix login")
        XCTAssertEqual(byID["session_run"]?.repo, "trojanuary/ai-pm")
        XCTAssertEqual(byID["session_ask"]?.status, .needsYou)
        XCTAssertEqual(byID["session_idle"]?.status, .finished)
        XCTAssertEqual(byID["session_old"]?.status, .stopped)
        XCTAssertEqual(byID["session_gone"]?.status, .stopped)
    }

    func test_W02_codexCloudTaskStatuses() {
        let json: [String: Any] = ["tasks": [
            ["id": "task_e_run", "title": "Add tests", "task_status_display": "in_progress", "updated_at": iso(10), "environment_label": "trojanuary/ai-pm"],
            ["id": "task_e_ready", "title": "Fix bug", "task_status_display": "ready", "has_unread_turn": true, "updated_at": iso(60)],
            ["id": "task_e_seen", "title": "Docs", "task_status_display": "ready", "has_unread_turn": false, "updated_at": iso(60)],
            ["id": "task_e_arch", "title": "Old", "archived": true, "updated_at": iso(60)],
        ], "cursor": NSNull()]
        let byID = Dictionary(uniqueKeysWithValues: Online.parseCodexCloudTasks(json, now: now).map { ($0.id, $0) })
        XCTAssertEqual(byID["task_e_run"]?.status, .working)
        XCTAssertEqual(byID["task_e_ready"]?.status, .needsYou, "a finished task you haven't looked at needs you")
        XCTAssertEqual(byID["task_e_seen"]?.status, .finished)
        XCTAssertEqual(byID["task_e_arch"]?.status, .stopped)
        XCTAssertTrue(Online.parseCodexCloudTasks(["tasks": [], "cursor": NSNull()]).isEmpty)
    }

    func test_W06_codexCloudSessionStatuses() {
        let ago = { (seconds: Double) in self.now.timeIntervalSince1970 - seconds }
        let json: [String: Any] = ["data": [
            ["id": "run", "name": "Fix login", "status": ["type": "active", "activeFlags": [String]()], "updatedAt": ago(3 * 3600),
             "gitInfo": ["originUrl": "https://github.com/acme/web.git"]],
            ["id": "idle", "name": NSNull(), "preview": "Compare two watches\nwith prices", "status": ["type": "idle"], "updatedAt": ago(60)],
            ["id": "old", "status": ["type": "idle"], "updatedAt": ago(5 * 3600)],
            ["id": "broken", "status": ["type": "systemError"], "updatedAt": ago(60)],
            ["id": "helper", "parentThreadId": "run", "status": ["type": "active"], "updatedAt": ago(60)],
        ]]
        let byID = Dictionary(uniqueKeysWithValues: Online.parseCodexCloudSessions(json, now: now).map { ($0.id, $0) })
        XCTAssertEqual(byID["run"]?.status, .working, "active, however long ago its last message was")
        XCTAssertEqual(byID["run"]?.repo, "acme/web")
        XCTAssertEqual(byID["idle"]?.status, .finished)
        XCTAssertEqual(byID["idle"]?.title, "Compare two watches", "without a name: how your request starts")
        XCTAssertEqual(byID["old"]?.status, .stopped)
        XCTAssertEqual(byID["broken"]?.status, .stopped)
        XCTAssertNil(byID["helper"], "its sub-agents get no card")

        var session = Session(id: "6b31cf4b", agent: .codex, machine: "Cloud", folder: "", title: "", runsIn: .cloud, started: now)
        XCTAssertEqual(Online.webPage(of: session)?.absoluteString, "codex://threads/6b31cf4b", "opens in the Codex app")
        session.id = "task_e_1"
        XCTAssertEqual(Online.webPage(of: session)?.absoluteString, "https://chatgpt.com/codex/tasks/task_e_1")
    }

    func test_W03_cloudSessionsShowUpAndStopWhenTheyLeaveTheList() {
        let store = Store(live: false)
        let ai = store.newProject(named: "AI-PM", folder: "/Users/me/AI-PM")
        let running = Online.CloudSession(id: "session_1", title: "Fix login", repo: "trojanuary/ai-pm", status: .working,
                                          created: now.addingTimeInterval(-600), lastActivity: now)
        store.syncCloud([running], agent: .claude, home: TestEnv.home + "/.claude")
        let s = store.data.sessions.first { $0.id == "session_1" }
        XCTAssertEqual(s?.machine, "Cloud")
        XCTAssertEqual(s?.runsIn, .cloud)
        XCTAssertEqual(s?.projectID, ai.id, "the repo name finds the project with that name")
        XCTAssertEqual(Online.webPage(of: s!)?.absoluteString, "https://claude.ai/code/session_1")
        XCTAssertFalse(Actions.canResume(s!))

        store.syncCloud([], agent: .claude, home: TestEnv.home + "/.claude")
        XCTAssertEqual(store.data.sessions.first { $0.id == "session_1" }?.status, .stopped)
    }

    func test_W04_yourNamesStay() {
        let store = Store(live: false)
        var project = store.newProject(named: "AI-PM", folder: "/Users/me/AI-PM")
        project.name = "AgentSignal"
        store.update(project)
        XCTAssertEqual(store.project(project.id)?.name, "AgentSignal")

        let cloud = Online.CloudSession(id: "session_2", title: "Fix login", repo: "acme/web", status: .working,
                                        created: now.addingTimeInterval(-60), lastActivity: now)
        store.syncCloud([cloud], agent: .claude, home: TestEnv.home + "/.claude")
        var s = store.data.sessions.first { $0.id == "session_2" }!
        s.title = "Login bug"
        store.update(s)
        XCTAssertEqual(store.data.sessions.first { $0.id == "session_2" }?.renamed, true)

        store.syncCloud([cloud], agent: .claude, home: TestEnv.home + "/.claude")
        XCTAssertEqual(store.data.sessions.first { $0.id == "session_2" }?.title, "Login bug", "the agent's title doesn't replace yours")
    }

    func test_W05_remoteControlOnAnotherComputerFindsItsProject() {
        let item: [String: Any] = ["id": "cse_01uBES", "title": "ai-job-search-on-mac-mini", "status": "active",
                                   "worker_status": "running", "environment_kind": "bridge",
                                   "config": ["outcomes": [["type": "git_repository", "git_info": ["type": "github", "repo": "trojanuary/ai-jobsearch"]]]],
                                   "last_event_at": ISO8601DateFormatter().string(from: now)]
        let parsed = Online.parseClaudeCloudSessions(["data": [item]], now: now)
        XCTAssertEqual(parsed.first?.repo, "trojanuary/ai-jobsearch")
        XCTAssertEqual(parsed.first?.remoteControl, true)

        let store = Store(live: false)
        store.syncCloud(parsed, agent: .claude, home: TestEnv.home + "/.claude")
        let s = store.data.sessions.first { $0.id == "cse_01uBES" }
        XCTAssertEqual(store.project(s?.projectID)?.name, "ai-jobsearch", "not Unsorted")
        XCTAssertEqual(s?.machine, "Another computer")

        // Idle for hours but still connected: finished, not stopped. Disconnected: stopped.
        var idle = item; idle["worker_status"] = "idle"; idle["connection_status"] = "connected"
        idle["last_event_at"] = ISO8601DateFormatter().string(from: now.addingTimeInterval(-11 * 3600))
        XCTAssertEqual(Online.parseClaudeCloudSessions([idle], now: now).first?.status, .finished)
        idle["connection_status"] = "disconnected"
        XCTAssertEqual(Online.parseClaudeCloudSessions([idle], now: now).first?.status, .stopped)
    }

}
