import XCTest
@testable import AgentSignal

/// Days with Antigravity: many model calls in one turn, no SessionEnd, and quota from its status line.
@MainActor
final class AgyDayTests: ReplayTestCase {
    /// One agy hook event, with the field names agy uses.
    func agy(_ name: String, _ id: String = "g1", in folders: [String] = ["/work/app"], minutesAgo: Double = 0, pid: Int32? = nil) {
        let event = HookEvent(agent: .agy, event: name, time: Date() - minutesAgo * 60, payload: [
            "hookEventName": .string(name), "conversationId": .string(id), "workspacePaths": .array(folders.map { .string($0) }),
        ], agentPid: pid, tty: "/dev/ttys002", termProgram: "Apple_Terminal", configDir: Paths.home + "/.gemini")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        appendRaw(try! encoder.encode(event))
    }

    /// The agy status line's quota: what is left of each bucket, and when it resets.
    func quota(_ buckets: [(String, Double, Date)], plan: String = "pro", minutesAgo: Double = 0, disabled: Bool = false) {
        let entries = buckets.map { name, left, reset -> (String, JSONValue) in
            (name, .object(["remaining_fraction": .number(left), "reset_time": .string(ISO8601DateFormatter().string(from: reset)),
                            "disabled": .bool(disabled)]))
        }
        let event = HookEvent(agent: .agy, event: "StatusLine", time: Date() - minutesAgo * 60,
                              payload: ["quota": .object(Dictionary(uniqueKeysWithValues: entries)), "plan_tier": .string(plan)],
                              configDir: Paths.home + "/.gemini")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        appendRaw(try! encoder.encode(event))
    }

    var account: Account? { store.data.accounts.first { $0.agent == .agy } }
    var bars: [String] { (account?.currentUsage ?? []).map { "\($0.name) \(Int($0.usedPercent))" } }
    var alertsSent: [String] { UserDefaults.standard.stringArray(forKey: "limitAlertsSent") ?? [] }

    // MARK: A long turn

    // You ask once; agy calls the model three times with tools in between. It is working until Stop.
    func test_agyStaysWorkingBetweenModelCallsOfOneTurn() {
        XCTExpectFailure("Known issue 7: Antigravity shows Finished, with an alert, after every model call")
        agy("SessionStart"); tick(); expect("app: starting")
        agy("PreInvocation"); tick(); expect("app: working")
        agy("PreToolUse"); agy("PostToolUse"); tick(); expect("app: working")
        agy("PostInvocation"); tick(); expect("app: working", because: "the turn goes on after the first model call")
        agy("PreInvocation"); agy("PreToolUse"); tick(); expect("app: working")
        agy("PostToolUse"); agy("PostInvocation"); tick(); expect("app: working", because: "second model call done")
        agy("PreInvocation"); agy("PostInvocation"); agy("Stop"); tick(); expect("app: finished")
    }

    // You look at the popover while a long turn runs: no "finished" alert until the turn has ended.
    func test_agyAlertsOnceWhenTheWholeTurnEnds() {
        XCTExpectFailure("Known issue 7: Antigravity shows Finished, with an alert, after every model call")
        agy("PreInvocation"); tick()
        for call in 1...3 {
            store.unread = []
            agy("PreToolUse"); agy("PostToolUse"); agy("PostInvocation"); tick()
            XCTAssertEqual(store.unread, [], "alert after model call \(call) of an unfinished turn")
            agy("PreInvocation"); tick()
        }
        store.unread = []
        agy("PostInvocation"); agy("Stop"); tick()
        XCTAssertEqual(store.unread, ["g1"])
    }

    // A half-hour turn: the card's time counts from your request, not from the latest model call.
    func test_agyTurnTimeCountsFromTheRequest() {
        XCTExpectFailure("Known issue 7: Antigravity shows Finished, with an alert, after every model call")
        agy("PreInvocation", minutesAgo: 30); tick()
        agy("PostInvocation", minutesAgo: 20); tick()
        agy("PreInvocation", minutesAgo: 19); agy("PreToolUse", minutesAgo: 19); tick()
        expect("app: working")
        XCTAssertEqual(Date().timeIntervalSince(card("g1")!.statusSince), 30 * 60, accuracy: 60)
    }

    // You hide the card in the middle of a turn, just as a model call has ended. It stays hidden.
    func test_agyHiddenBetweenModelCallsStaysHidden() {
        XCTExpectFailure("Known issue 7: Antigravity shows Finished, with an alert, after every model call")
        agy("PreInvocation"); agy("PreToolUse"); agy("PostToolUse"); agy("PostInvocation"); tick()
        store.setHidden(card("g1")!, true); expect()
        agy("PreInvocation"); tick(); expect(because: "the same turn's next model call")
        agy("PostInvocation"); agy("Stop"); tick(); expect()
        agy("PreInvocation"); tick(); expect("app: working")
    }

    // You remove the card between two model calls of one turn. It stays removed until you ask again.
    func test_agyRemovedBetweenModelCallsStaysRemoved() {
        XCTExpectFailure("Known issue 7: Antigravity shows Finished, with an alert, after every model call")
        agy("PreInvocation"); agy("PostInvocation"); tick()
        store.remove(card("g1")!); expect()
        agy("PreInvocation"); agy("PreToolUse"); tick(); expect(because: "the same turn goes on")
        agy("PostToolUse"); agy("PostInvocation"); agy("Stop"); tick(); expect()
    }

    // MARK: Hide and remove, then restart or quit

    // Hidden while working, then AgentSignal restarts (an update). The same turn must not bring it back.
    func test_agyHiddenMidTurnStaysHiddenAfterRestart() {
        XCTExpectFailure("Known issue 15: A card put away in the middle of a turn returns after AgentSignal restarts")
        agy("PreInvocation"); agy("PreToolUse"); tick(); expect("app: working")
        store.setHidden(card("g1")!, true); expect()
        restart(); expect()
        agy("PostToolUse"); tick(); expect()
        agy("PreInvocation"); tick(); expect(because: "still the turn you hid it in")
    }

    // You remove a working card, quit agy (no Stop comes), and resume the conversation tomorrow with a new request.
    func test_agyRemovedThenQuitMidTurnComesBackOnYourNextRequest() {
        XCTExpectFailure("Known issue 16: A card put away before its agent was closed or had started ignores your next request")
        let first = process()
        agy("PreInvocation", pid: first.processIdentifier); tick()
        store.remove(card("g1")!); expect()
        first.terminate(); first.waitUntilExit(); tick()
        letTimePass(hours: 20); expect()
        agy("SessionStart", pid: getpid()); tick()
        agy("PreInvocation", pid: getpid()); tick()
        expect("app: working")
    }

    // The same with hide: tomorrow's request in that conversation shows the card again.
    func test_agyHiddenThenQuitMidTurnComesBackOnYourNextRequest() {
        XCTExpectFailure("Known issue 16: A card put away before its agent was closed or had started ignores your next request")
        let first = process()
        agy("PreInvocation", pid: first.processIdentifier); tick()
        store.setHidden(card("g1")!, true); expect()
        first.terminate(); first.waitUntilExit(); tick()
        letTimePass(hours: 20); tick(); expect()
        agy("PreInvocation", pid: getpid()); tick()
        expect("app: working")
    }

    // MARK: Quitting, resuming, several conversations

    // Open agy and quit without asking: no card. Use it, quit, clear the list, resume tomorrow: one card again.
    func test_agyQuitClearAndResumeTomorrow() {
        let empty = process()
        agy("SessionStart", "empty", pid: empty.processIdentifier); tick()
        empty.terminate(); empty.waitUntilExit(); tick(); expect()
        let first = process()
        agy("PreInvocation", pid: first.processIdentifier); agy("Stop", pid: first.processIdentifier); tick()
        expect("app: finished")
        first.terminate(); first.waitUntilExit(); tick(); expect("app: stopped")
        store.hideStopped(); restart(); expect()
        letTimePass(hours: 24); tick(); expect()
        agy("PreInvocation", pid: getpid()); tick(); expect("app: working")
        agy("Stop", pid: getpid()); tick(); expect("app: finished")
        XCTAssertEqual(store.data.sessions.filter { $0.id == "g1" }.count, 1)
    }

    // Two conversations in one folder: rename one, restart, one finishes and quits, the other goes on.
    func test_twoAgyConversationsKeepTheirOwnStatusAndName() {
        let a = process()
        agy("PreInvocation", "a", pid: a.processIdentifier); agy("PreInvocation", "b", pid: getpid()); tick()
        var first = card("a")!; first.title = "Turbine tests"; store.update(first)
        restart()
        expect("Turbine tests: working", "app: working")
        agy("Stop", "a", pid: a.processIdentifier); tick()
        expect("Turbine tests: finished", "app: working")
        a.terminate(); a.waitUntilExit(); tick()
        expect("Turbine tests: stopped", "app: working")
        store.setStatus(card("b")!, .finished); restart()
        expect("Turbine tests: stopped", "app: finished")
        XCTAssertEqual(store.data.projects.count, 1)
    }

    // MARK: Workspaces

    // Two workspaces, then a later event lists them the other way round: the card stays in its project.
    func test_agyWithSeveralWorkspacesKeepsItsProject() {
        agy("PreInvocation", in: ["/work/api", "/work/web"]); tick()
        XCTAssertEqual(project(of: "g1"), "api")
        agy("PreToolUse", in: ["/work/web", "/work/api"]); agy("Stop", in: ["/work/web", "/work/api"]); tick()
        restart()
        XCTAssertEqual(project(of: "g1"), "api")
        expect("api: finished")
    }

    // Two chats without a workspace share one Unsorted project, also after a restart and a removal.
    func test_agyWithoutWorkspaceSharesOneUnsortedProject() {
        agy("PreInvocation", "a", in: []); tick()
        agy("PreInvocation", "b", in: []); tick()
        expect("Antigravity: working", "Antigravity: working")
        store.remove(card("a")!); restart()
        agy("Stop", "a", in: []); agy("Stop", "b", in: []); tick()
        expect("Antigravity: finished")
        XCTAssertEqual(store.data.projects.map(\.name), ["Unsorted"])
    }

    // A chat starts before its folder is set; the next request names the workspace. It moves to that project.
    func test_agyThatGetsAWorkspaceLaterLeavesUnsorted() {
        XCTExpectFailure("Known issue 44: Some folders get the wrong project: packages, worktrees, a typed slash, a renamed Unsorted")
        agy("PreInvocation", in: []); agy("Stop", in: []); tick()
        XCTAssertEqual(project(of: "g1"), "Unsorted")
        agy("PreInvocation", in: ["/work/site"]); tick()
        XCTAssertEqual(project(of: "g1"), "site")
    }

    // MARK: Three agents in one project

    // Claude, Codex and agy in one folder. You remove the project mid-turn: the turns under way don't bring it back.
    func test_removedProjectStaysRemovedWhileTurnsFinish() {
        claude("UserPromptSubmit"); codex("UserPromptSubmit"); agy("PreInvocation"); tick()
        XCTAssertEqual(store.data.projects.count, 1)
        store.remove(store.data.projects[0]); expect()
        claude("PostToolUse"); codex("Stop"); agy("PreToolUse"); agy("PostToolUse"); tick(); expect()
        agy("PreInvocation"); claude("Stop"); tick(); expect()
        agy("Stop"); tick(); expect()
        agy("PreInvocation"); tick(); expect("app: working")
        XCTAssertEqual(store.data.projects.count, 1)
    }

    // MARK: Quota over a day

    // Morning to next day: the bars follow, each window alerts once, a hidden alert stays hidden over a restart.
    func test_agyQuotaThroughADay() {
        let morning = Date() + 2 * 3600, week = Date() + 100 * 3600
        quota([("gemini-5h", 0.6, morning), ("gemini-weekly", 0.9, week), ("claude-gpt-weekly", 0.0, week)]); tick()
        XCTAssertEqual(bars, ["5-hour 40", "Weekly 10"])
        quota([("gemini-5h", 0.1, morning), ("gemini-weekly", 0.8, week)]); tick()
        XCTAssertEqual(store.attention.filter { $0.id.hasPrefix("usage ") }.count, 1)
        XCTAssertEqual(alertsSent.filter { $0.hasPrefix("full ") }.count, 1)
        store.hideAttention(store.attention.first { $0.id.hasPrefix("usage ") }!)
        restart()
        quota([("gemini-5h", 0.05, morning), ("gemini-weekly", 0.8, week)]); tick()
        XCTAssertEqual(store.attention.filter { $0.id.hasPrefix("usage ") }.count, 0)
        XCTAssertEqual(alertsSent.filter { $0.hasPrefix("full ") }.count, 1)
        quota([("gemini-5h", 0.05, morning + 5 * 3600), ("gemini-weekly", 0.8, week)]); tick()
        XCTAssertEqual(store.attention.filter { $0.id.hasPrefix("usage ") }.count, 1, "the next window")
        XCTAssertEqual(alertsSent.filter { $0.hasPrefix("full ") }.count, 2)
        quota([("gemini-5h", 1, Date() + 5 * 3600), ("gemini-weekly", 0.8, week)], plan: "ultra"); tick()
        XCTAssertEqual(bars, ["5-hour 0", "Weekly 20"])
        XCTAssertEqual(account?.plan, "Ultra")
    }

    // The same window is reported with a reset time one minute later: that is not a second alert.
    func test_agyResetTimeMovingAMinuteDoesNotAlertAgain() {
        XCTExpectFailure("Known issue 33: The same limit alerts again, or loses its snooze, when its reset time moves a little")
        let reset = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded() * 60 + 3600)
        quota([("gemini-5h", 0.1, reset)]); tick()
        XCTAssertEqual(alertsSent.filter { $0.hasPrefix("full ") }.count, 1)
        quota([("gemini-5h", 0.09, reset + 60)]); tick()
        XCTAssertEqual(alertsSent.filter { $0.hasPrefix("full ") }.count, 1)
    }

    // AgentSignal was closed; agy reported its quota three hours ago. The card says that age, not "just now".
    func test_agyQuotaReadWhileTheAppWasClosedKeepsItsTime() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        store.save()
        quota([("gemini-weekly", 0.5, Date() + 50 * 3600)], minutesAgo: 180)
        restart()
        XCTAssertEqual(bars, ["Weekly 50"])
        XCTAssertEqual(Date().timeIntervalSince(account!.usageAsOf!), 180 * 60, accuracy: 60)
    }

    // Your plan changes and agy marks both Gemini buckets disabled: the old 95% and its alert go.
    func test_agyDisabledBucketsDoNotKeepOldNumbers() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        let week = Date() + 50 * 3600
        quota([("gemini-5h", 0.05, Date() + 3600), ("gemini-weekly", 0.05, week)]); tick()
        XCTAssertEqual(bars, ["5-hour 95", "Weekly 95"])
        quota([("gemini-5h", 0.05, Date() + 3600), ("gemini-weekly", 0.05, week)], plan: "free", disabled: true); tick()
        XCTAssertEqual(account?.plan, "Free")
        XCTAssertEqual(bars, [])
    }

    // Two agy terminals: the idle one repeats what it heard earlier. The bar must not go back down.
    func test_idleAgyTerminalDoesNotLowerTheQuota() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        let reset = Date() + 3600
        quota([("gemini-5h", 0.7, reset)]); tick()
        quota([("gemini-5h", 0.1, reset)]); tick()
        XCTAssertEqual(bars, ["5-hour 90"])
        quota([("gemini-5h", 0.7, reset)]); tick()
        XCTAssertEqual(bars, ["5-hour 90"])
    }
}
