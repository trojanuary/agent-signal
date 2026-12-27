import XCTest
@testable import AgentSignal

/// Which hook event puts a session in which status (Store.status(for:)).
final class StatusTests: AgentSignalTestCase {

    private func status(_ agent: AgentKind, _ name: String, _ payload: [String: JSONValue] = [:]) -> SessionStatus? {
        Store.status(for: HookEvent(agent: agent, event: name, time: Date(), payload: payload, configDir: ""))
    }

    func test_S01_claudeEventsMapToStatuses() {
        XCTAssertEqual(status(.claude, "SessionStart"), .starting)
        XCTAssertEqual(status(.claude, "UserPromptSubmit"), .working)
        XCTAssertEqual(status(.claude, "PreToolUse"), .working)
        XCTAssertEqual(status(.claude, "PostToolUse"), .working)
        XCTAssertEqual(status(.claude, "PermissionRequest"), .needsYou)
        XCTAssertEqual(status(.claude, "Stop"), .finished)
        XCTAssertEqual(status(.claude, "SessionEnd"), .stopped)
    }

    func test_S02_claudeIdleReminderIsNotAQuestion() {
        XCTAssertNil(status(.claude, "Notification", ["notification_type": .string("idle_prompt")]))
        XCTAssertEqual(status(.claude, "Notification", ["notification_type": .string("permission_prompt")]), .needsYou)
        XCTAssertEqual(status(.claude, "Notification"), .needsYou)
    }

    func test_S07_onlyRealQuestionsAndErrorsAreNeedsYou() {
        for type in ["elicitation_dialog", "agent_needs_input", "quota_auto_resume_stale"] {
            XCTAssertEqual(status(.claude, "Notification", ["notification_type": .string(type)]), .needsYou, type)
        }
        for type in ["auth_success", "elicitation_complete", "elicitation_response", "agent_completed", "plugin_notification", "something_new"] {
            XCTAssertNil(status(.claude, "Notification", ["notification_type": .string(type)]), type)
        }
        XCTAssertEqual(status(.claude, "Notification", ["notification_type": .string("quota_auto_resume_fired")]), .working)
        // A turn that ends on an API error (rate limit, sign-in) sends StopFailure, not Stop.
        XCTAssertEqual(status(.claude, "StopFailure", ["error": .string("rate_limit")]), .needsYou)
    }

    func test_S03_codexEventsMapToStatuses() {
        XCTAssertEqual(status(.codex, "SessionStart"), .starting)
        XCTAssertEqual(status(.codex, "UserPromptSubmit"), .working)
        XCTAssertEqual(status(.codex, "PermissionRequest"), .needsYou)
        XCTAssertEqual(status(.codex, "Stop"), .finished)
        XCTAssertEqual(status(.codex, "Interrupt"), .finished)
        XCTAssertEqual(status(.codex, "SessionEnd"), .stopped)
    }

    func test_S04_antigravityEventsMapToStatuses() {
        XCTAssertEqual(status(.agy, "SessionStart"), .starting)
        XCTAssertEqual(status(.agy, "PreInvocation"), .working)
        XCTAssertEqual(status(.agy, "PreToolUse"), .working)
        XCTAssertNil(status(.agy, "PostInvocation"), "only one model call of the turn is over")
        XCTAssertEqual(status(.agy, "Stop"), .finished)
    }

    func test_S05_unknownEventsKeepTheCurrentStatus() {
        XCTAssertNil(status(.claude, "SomethingNew"))
        XCTAssertNil(status(.codex, "PreCompactX"))
    }

    func test_S06_whereTheAgentRunsIsDetected() {
        XCTAssertEqual(RunsIn.from(bundleID: "com.apple.Terminal", termProgram: nil), .terminal)
        XCTAssertEqual(RunsIn.from(bundleID: nil, termProgram: "ghostty"), .ghostty)
        XCTAssertEqual(RunsIn.from(bundleID: "com.anthropic.claudefordesktop", termProgram: nil), .claudeApp)
        XCTAssertEqual(RunsIn.from(bundleID: "com.openai.codex", termProgram: nil), .codexApp)
        XCTAssertEqual(RunsIn.from(bundleID: "com.google.antigravity", termProgram: nil), .antigravityApp)
        XCTAssertEqual(RunsIn.from(bundleID: "com.microsoft.VSCode", termProgram: "vscode"), .vscode)
        XCTAssertEqual(RunsIn.from(bundleID: nil, termProgram: nil), .other)
    }

    @MainActor func test_S08_menuBarCountsAlertsAndWaitingSessionsButNotSnoozedOnes() {
        UserDefaults.standard.removeObject(forKey: "snoozed")
        defer { UserDefaults.standard.removeObject(forKey: "snoozed") }
        let store = Store(live: false)
        let now = Date()
        store.data.accounts = [Account(agent: .claude, configDir: "/c", usage: [
            UsageWindow(name: "Weekly", usedPercent: 92, resetsAt: now.addingTimeInterval(86400))])]
        var waiting = Session(id: "w1", agent: .claude, machine: "Mac", folder: "/w", title: "Add retries", runsIn: .ghostty)
        waiting.status = .needsYou
        store.data.sessions = [waiting]
        let alerts = store.attention.count
        XCTAssertGreaterThanOrEqual(alerts, 1, "the 92% limit is an alert")
        XCTAssertEqual(store.menuBarCount(now: now), alerts + 1, "alerts plus the waiting session")

        store.snooze(Store.snoozeKey(waiting), until: now.addingTimeInterval(3600))
        XCTAssertEqual(store.menuBarCount(now: now), alerts, "a snoozed session isn't counted")
        let limit = store.attention.first { $0.id.hasPrefix("usage ") }!
        store.snooze(Store.snoozeKey(limit), until: now.addingTimeInterval(3600))
        XCTAssertEqual(store.menuBarCount(now: now), alerts - 1, "nor is a snoozed alert")
        XCTAssertEqual(store.menuBarCount(now: now.addingTimeInterval(7200)), alerts + 1, "both count again once the snooze runs out")

        // A new request from the same session isn't snoozed.
        store.data.sessions[0].statusSince = now.addingTimeInterval(60)
        XCTAssertNil(store.snoozedUntil(Store.snoozeKey(store.data.sessions[0]), now: now))
        store.unsnooze(Store.snoozeKey(limit))
        XCTAssertNil(store.snoozedUntil(Store.snoozeKey(limit), now: now))
        store.expireSnoozes(now: now.addingTimeInterval(7200))
        XCTAssertTrue(store.snoozes.isEmpty, "run-out snoozes are dropped")
    }

    @MainActor func test_S09_aHiddenAlertStaysHiddenUntilSomethingReallyChanges() {
        UserDefaults.standard.removeObject(forKey: "hiddenAttention")
        defer { UserDefaults.standard.removeObject(forKey: "hiddenAttention") }
        let store = Store(live: false)
        let reset = Date().addingTimeInterval(86400)
        store.data.accounts = [Account(agent: .codex, configDir: "/c")]
        func limit(resets: Date) { store.data.accounts[0].usage = [UsageWindow(name: "Weekly", usedPercent: 93, resetsAt: resets)] }
        func shows(_ prefix: String) -> Bool { store.attention.contains { $0.id.hasPrefix(prefix) } }

        // A limit: the reset time read a few minutes off doesn't bring it back; the next window does.
        limit(resets: reset)
        store.hideAttention(store.attention.first { $0.id.hasPrefix("usage ") }!)
        for minutes in [-40.0, -3, 2, 40] {
            limit(resets: reset.addingTimeInterval(minutes * 60))
            XCTAssertFalse(shows("usage "), "reset read \(minutes) minutes off")
        }
        limit(resets: reset.addingTimeInterval(7 * 86400))
        XCTAssertTrue(shows("usage "), "a new week")

        // Stopped sessions: one leaving the list doesn't bring the line back; a new one joining does.
        func stopped(_ id: String, daysAgo: Double) {
            var s = Session(id: id, agent: .codex, machine: "m", folder: "/w", title: id)
            s.status = .stopped
            s.statusSince = Date().addingTimeInterval(-daysAgo * 86400)
            store.data.sessions.append(s)
        }
        stopped("old1", daysAgo: 5)
        stopped("old2", daysAgo: 3)
        store.hideAttention(store.attention.first { $0.id.hasPrefix("stopped") }!)
        XCTAssertFalse(shows("stopped"))
        store.remove(store.data.sessions.first { $0.id == "old2" }!)
        XCTAssertFalse(shows("stopped"), "fewer of the same sessions")
        stopped("old3", daysAgo: 2.5)
        XCTAssertTrue(shows("stopped"), "another session joined")
    }
}
