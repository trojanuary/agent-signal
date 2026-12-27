import XCTest
@testable import AgentSignal

/// Stories around the app's own life: it is closed while agents keep working, the Mac reboots or sleeps
/// for a weekend, the app is updated or crashes, data.json comes from an older version. The same story
/// with and without a restart in the middle should end the same.
@MainActor
final class LifecycleTests: ReplayTestCase {
    var gemini: String { Paths.home + "/.gemini" }
    var claudeHome: String { Paths.home + "/.claude" }
    /// Cards that count in the menu bar number: waiting for you and not snoozed.
    var waiting: Int { store.menuBarCount() - store.attention.count }
    /// The "N sessions stopped for 2+ days" line in Attention, if it shows.
    var stoppedLine: Store.AttentionItem? {
        store.attention.first { if case .longStopped = $0.action { return true }; return false }
    }

    // MARK: What you put away stays away across a restart

    // You remove an opencode card in the middle of a turn, close opencode (no end of turn is sent), open it
    // again later and send that session a new request. AgentSignal was running the whole time.
    func test_removedOpencodeCardComesBackOnANewRequestAfterOpencodeWasClosedMidTurn() {
        XCTExpectFailure("Known issue 16: A card put away before its agent was closed or had started ignores your next request")
        opencode([(id: "o1", folder: "/work/oc", busy: true, minutesAgo: 0)])
        hook(.opencode, "UserPromptSubmit", "o1", folder: "/work/oc", configDir: OpenCode.configDir); tick()
        XCTAssertEqual(card("o1")?.status, .working)
        store.remove(card("o1")!); tick()
        expect()
        OpenCode.isRunning = { false }; tick(); tick()
        expect(because: "opencode was closed")
        OpenCode.isRunning = { true }
        opencode([(id: "o1", folder: "/work/oc", busy: true, minutesAgo: 0)])
        hook(.opencode, "UserPromptSubmit", "o1", folder: "/work/oc", configDir: OpenCode.configDir); tick()
        XCTAssertEqual(card("o1")?.status, .working, "a new request brings a removed card back")
        XCTAssertEqual(cards.count, 1)
    }

    // You hide a project while Claude works in it. The app restarts twice: the rest of the turn stays hidden,
    // a question shows the card and the project again.
    func test_hiddenProjectStaysHiddenAcrossRestartsUntilItsSessionAsksYouSomething() {
        claude("UserPromptSubmit", ask: "Refactor"); tick()
        expect("app: working")
        store.setHidden(store.data.projects[0], true)
        expect()
        restart()
        claude("PreToolUse", tool: "Edit"); claude("PostToolUse", tool: "Edit"); tick()
        expect(because: "the rest of the turn")
        XCTAssertEqual(card("s1")?.status, .working)
        restart(); tick()
        expect()
        claude("PermissionRequest", tool: "Bash", input: "git push"); tick()
        expect("app: needsYou (Allow Bash: git push?)")
        XCTAssertNil(store.data.projects[0].hidden)
        restart(); tick()
        expect("app: needsYou (Allow Bash: git push?)")
    }

    // You remove a finished card and quit AgentSignal. While it is closed you send that session a new
    // request and it finishes. You open AgentSignal again.
    func test_removedCardComesBackWhenYouSentItARequestWhileTheAppWasClosed() {
        claude("UserPromptSubmit", ask: "One"); claude("Stop"); tick()
        store.remove(card("s1")!)
        claude("Notification", more: ["notification_type": "idle_prompt"]); tick()
        expect()
        restart(); tick()
        expect(because: "still removed after a restart")
        claude("UserPromptSubmit", ask: "Two"); claude("PreToolUse", tool: "Read"); claude("Stop")
        restart()
        expect("app: finished")
        XCTAssertEqual(card("s1")?.lastAsk, "Two")
        XCTAssertFalse(store.wasRemoved("s1"))
        XCTAssertEqual(store.data.projects.count, 1, "no second project")
        restart(); tick()
        claude("Notification", more: ["notification_type": "idle_prompt"]); tick()
        expect("app: finished")
    }

    // Four sessions. You rename one, mark one finished, hide one, remove one and drag a project up. Then two
    // restarts, with the rest of each turn arriving in between, and at the end new requests.
    func test_renamedFinishedHiddenRemovedAndReorderedAllSurviveRestarts() {
        claude("UserPromptSubmit", "a", folder: "/work/alpha", pid: getpid())
        claude("UserPromptSubmit", "b", folder: "/work/beta")
        claude("UserPromptSubmit", "c", folder: "/work/gamma")
        codex("UserPromptSubmit", "d", folder: "/work/delta"); tick()
        expect("alpha: working", "beta: working", "gamma: working", "delta: working")
        var renamed = card("a")!; renamed.title = "Login fix"; store.update(renamed)
        store.setStatus(card("b")!, .finished)
        store.setHidden(card("c")!, true)
        store.remove(card("d")!)
        store.moveProject(store.data.projects.first { $0.name == "beta" }!.id, before: store.data.projects.first { $0.name == "alpha" }!.id)
        claudeApp("a", title: "Their name for it", folder: "/work/alpha")
        restart(); tick()
        expect("Login fix: working", "beta: finished")
        XCTAssertEqual(store.orderedProjects.map(\.name), ["beta", "alpha", "delta", "gamma"])
        claude("PostToolUse", "b", folder: "/work/beta"); tick()
        expect("Login fix: working", "beta: working", because: "it really is still working")
        claude("Stop", "b", folder: "/work/beta")
        claude("PreToolUse", "c", folder: "/work/gamma"); claude("Stop", "c", folder: "/work/gamma")
        codex("PostToolUse", "d", folder: "/work/delta"); codex("Stop", "d", folder: "/work/delta"); tick()
        expect("Login fix: working", "beta: finished")
        restart(); tick()
        expect("Login fix: working", "beta: finished")
        codex("UserPromptSubmit", "d", folder: "/work/delta", ask: "More"); claude("UserPromptSubmit", "c", folder: "/work/gamma", ask: "More"); tick()
        expect("Login fix: working", "beta: finished", "gamma: working", "delta: working")
        restart(); tick()
        expect("Login fix: working", "beta: finished", "gamma: working", "delta: working")
        XCTAssertEqual(store.orderedProjects.map(\.name), ["beta", "alpha", "delta", "gamma"])
        XCTAssertEqual(project(of: "d"), "delta")
    }

    // An older AgentSignal kept the list of removed sessions in the app's settings. You update: the list
    // moves into data.json and the Claude app's record doesn't bring the card back, now or later.
    func test_removedListFromAnOlderVersionStillKeepsCardsAway() {
        claudeApp("r1", title: "Old chat", minutesAgo: 30, more: turnSummary("completed")); tick()
        expect("Old chat: finished")
        store.remove(card("r1")!)
        UserDefaults.standard.set(store.data.removedSessions, forKey: "removedSessions")   // where the older version kept it
        store.data.removedSessions = nil
        restart(); tick()
        expect()
        XCTAssertNil(UserDefaults.standard.object(forKey: "removedSessions"))
        claudeApp("r1", title: "Old chat", minutesAgo: 1, more: turnSummary("completed"))
        restart(); tick(); tick()
        expect()
    }

    // MARK: Closed while agents keep working

    // AgentSignal is closed. A whole Claude session runs (start, request, work, finish) and its terminal
    // is closed without a goodbye. You open AgentSignal an hour later.
    func test_sessionThatRanWhileTheAppWasClosedShowsWhatReallyHappened() {
        let agent = process()
        agent.terminate(); agent.waitUntilExit()
        claude("SessionStart", minutesAgo: 60, pid: agent.processIdentifier, more: ["source": "startup"])
        claude("UserPromptSubmit", ask: "Fix the login bug", minutesAgo: 59, pid: agent.processIdentifier)
        claude("PreToolUse", tool: "Edit", minutesAgo: 58, pid: agent.processIdentifier)
        claude("Stop", minutesAgo: 30, pid: agent.processIdentifier)
        restart()
        expect("app: finished")
        XCTAssertEqual(card("s1")!.statusSince.timeIntervalSinceNow, -1800, accuracy: 60, "finished half an hour ago, not now")
        XCTAssertEqual(card("s1")?.lastAsk, "Fix the login bug")
        XCTAssertEqual(store.unread, [], "old news gets no dot")
        tick()
        expect("app: stopped", because: "its process is gone")
        XCTAssertEqual(store.unread, [], "it had finished long before")
        restart(); tick()
        expect("app: stopped")
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    // AgentSignal is closed. Claude asks for permission, you allow it in the terminal, it finishes.
    // Opening AgentSignal must not claim anything waits for you.
    func test_questionAskedAndAnsweredWhileTheAppWasClosedIsNotNeedsYou() {
        claude("UserPromptSubmit", ask: "Deploy", minutesAgo: 20)
        claude("PermissionRequest", tool: "Bash", input: "npm publish", minutesAgo: 19)
        claude("Notification", minutesAgo: 18.9, more: ["notification_type": "permission_prompt"])
        claude("PostToolUse", tool: "Bash", minutesAgo: 15)
        claude("Stop", minutesAgo: 14)
        restart()
        expect("app: finished")
        XCTAssertEqual(waiting, 0)
        XCTAssertNil(card("s1")?.waitingFor)
        tick(); restart(); tick()
        expect("app: finished")
    }

    // You press Esc on a working Claude session while AgentSignal is closed. No hook says so; Claude Code's
    // own file does. Opening the app later must not leave the card Working.
    func test_escPressedWhileTheAppWasClosedDoesNotLeaveTheCardWorking() {
        claude("UserPromptSubmit", ask: "Long job", pid: getpid()); tick()
        expect("app: working")
        claudeSays("busy"); tick()
        expect("app: working")
        claudeSays("idle")
        restart()
        expect("app: working", because: "nothing has looked at Claude Code's file yet")
        tick()
        expect("app: finished")
        restart(); tick()
        expect("app: finished")
        claude("UserPromptSubmit", ask: "Again", pid: getpid()); claudeSays("busy"); tick()
        expect("app: working", because: "the old idle note doesn't finish the new turn")
    }

    // A session was only opened. AgentSignal restarts, then you quit the session without asking anything:
    // it goes to Hidden. You bring it back by hand: it stays, also after more restarts.
    func test_emptySessionIsHiddenWhenItEndsAfterARestartAndStaysShownOnceYouBringItBack() {
        claude("SessionStart", more: ["source": "startup"]); tick()
        expect("app: starting")
        restart(); tick()
        expect("app: starting")
        claude("SessionEnd"); tick()
        expect(because: "opened and closed without any work")
        XCTAssertEqual(store.hiddenSessions.count, 1)
        store.setHidden(card("s1")!, false)
        expect("app: stopped")
        restart(); tick(); restart(); tick()
        expect("app: stopped")
        claude("SessionStart", more: ["source": "resume"]); claude("UserPromptSubmit", ask: "Hello"); tick()
        expect("app: working")
    }

    // MARK: Reboots, crashes and process numbers

    // Three sessions were open when the Mac rebooted, so nothing said goodbye. After the reboot their
    // process numbers belong to something else. Then you resume one of them.
    func test_afterARebootCardsWithReusedProcessNumbersStopAndAResumedOneWorksAgain() {
        let agent = process()      // the resumed Claude Code, after the reboot
        let someoneElse = process().processIdentifier   // started long after these events: stands for a reused number
        claude("UserPromptSubmit", "a", folder: "/work/alpha", minutesAgo: 30, pid: someoneElse)
        codex("UserPromptSubmit", "b", folder: "/work/beta", minutesAgo: 31, pid: someoneElse)
        codex("PermissionRequest", "b", folder: "/work/beta", tool: "shell", input: "make", minutesAgo: 30, pid: someoneElse, decision: UUID().uuidString)
        claude("UserPromptSubmit", "c", folder: "/work/gamma", minutesAgo: 40, pid: someoneElse)
        claude("Stop", "c", folder: "/work/gamma", minutesAgo: 30, pid: someoneElse)
        restart()
        expect("alpha: working", "beta: needsYou (Allow shell: make?)", "gamma: finished")
        tick()
        XCTAssertEqual(store.sessions.map(\.status), [.stopped, .stopped, .stopped])
        XCTAssertEqual(waiting, 0, "nothing waits for you any more")
        XCTAssertNil(card("b")?.pendingDecisionID, "no Allow button on a dead session")
        store.answer(card("b")!, allow: true)
        XCTAssertEqual(card("b")?.status, .stopped)
        claude("SessionStart", "a", folder: "/work/alpha", pid: agent.processIdentifier, more: ["source": "resume"]); tick()
        XCTAssertEqual(card("a")?.status, .starting)
        claude("UserPromptSubmit", "a", folder: "/work/alpha", ask: "Go on", pid: agent.processIdentifier); tick(); tick()
        XCTAssertEqual(card("a")?.status, .working)
        restart(); tick()
        XCTAssertEqual(card("a")?.status, .working)
        XCTAssertEqual(store.data.sessions.count, 3, "no doubles")
    }

    // Claude waits for Allow/Deny with a button in AgentSignal. The Mac reboots: the question is gone with
    // the session. No card may keep saying it needs you, and nothing is written for a hook that is gone.
    func test_permissionWaitingAtARebootIsNotStillWaitingAfterwards() {
        let agent = process(), id = UUID().uuidString
        claude("UserPromptSubmit", ask: "Clean up", pid: agent.processIdentifier)
        claude("PermissionRequest", tool: "Bash", input: "rm -r build", pid: agent.processIdentifier, decision: id); tick()
        expect("app: needsYou (Allow Bash: rm -r build?)")
        XCTAssertEqual(card("s1")?.pendingDecisionID, id)
        let before = card("s1")!
        agent.terminate(); agent.waitUntilExit()
        restart()
        expect("app: needsYou (Allow Bash: rm -r build?)", because: "as saved; the first check comes next")
        tick()
        XCTAssertEqual(card("s1")?.status, .stopped)
        XCTAssertEqual(waiting, 0)
        store.answer(before, allow: true)   // a click on the button of the card as it was drawn
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.decisions.appendingPathComponent(id).path))
        XCTAssertEqual(card("s1")?.status, .stopped)
    }

    // The app crashed while reading events: the batch it had taken is still there, and newer events came
    // after. Then it is quit again before reading the last ones. Order and nothing lost.
    func test_eventsLeftByACrashAndNewerOnesAreReadInOrderOverTwoLaunches() throws {
        claude("UserPromptSubmit", ask: "Ship it")
        claude("PermissionRequest", tool: "Bash", input: "git push")
        try FileManager.default.moveItem(at: Paths.events, to: Paths.support.appendingPathComponent("events.processing"))
        claude("PostToolUse", tool: "Bash")
        restart()
        expect("app: needsYou (Allow Bash: git push?)", because: "the batch from before the crash comes first")
        tick()
        expect("app: working", because: "then what came after")
        claude("Stop")
        restart()
        expect("app: finished")
        XCTAssertEqual(card("s1")?.lastAsk, "Ship it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.support.appendingPathComponent("events.processing").path))
    }

    // MARK: Permission buttons across an update

    // Claude asks for permission and the real hook helper waits for AgentSignal's answer. AgentSignal is
    // replaced by an update meanwhile. Allow in the new one still reaches the waiting hook.
    func test_allowAfterAnUpdateStillReachesTheHookThatWasWaiting() throws {
        try "20".write(to: Paths.answerPermissions, atomically: true, encoding: .utf8)
        let ask = #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm test"}}"#
        let result = runBinary(["hook", "claude"], stdin: ask) {
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: Paths.events.path) { usleep(50_000) }
            self.tick()
            self.expect("app: needsYou (Allow Bash: npm test?)")
            self.restart(); self.tick()
            self.expect("app: needsYou (Allow Bash: npm test?)")
            XCTAssertNotNil(self.card("s1")?.pendingDecisionID, "the buttons are still there")
            self.store.answer(self.card("s1")!, allow: true)
            self.expect("app: working")
        }
        XCTAssertTrue(result.output.contains(#""behavior":"allow""#), result.output)
        tick()
        expect("app: working", because: "the hook's own note that it is done changes nothing")
        claude("PostToolUse", tool: "Bash"); claude("Stop"); tick()
        expect("app: finished")
    }

    // The hook waited for AgentSignal's answer, but the app was closed, so it gave up and Claude asked in
    // the terminal instead. Opening the app: it still needs you, but without buttons that do nothing.
    func test_permissionWhoseHookGaveUpWhileTheAppWasClosedHasNoDeadButtons() {
        let id = UUID().uuidString
        claude("UserPromptSubmit", ask: "Deploy")
        claude("PermissionRequest", tool: "Bash", input: "npm publish", decision: id)
        claude("PermissionResolved", tool: "Bash", input: "npm publish", decision: id)
        restart()
        expect("app: needsYou (Allow Bash: npm publish?)")
        XCTAssertNil(card("s1")?.pendingDecisionID)
        store.answer(card("s1")!, allow: true)
        expect("app: needsYou (Allow Bash: npm publish?)", because: "only the terminal can answer now")
        claude("Stop"); tick()
        expect("app: finished", because: "you said no in the terminal")
    }

    // MARK: A weekend away

    // Friday evening: cards in every status, one hidden, one removed, one tracked by hand. The Mac sleeps
    // until Monday and AgentSignal restarts. Nothing is guessed, doubled or brought back; nothing pops up.
    func test_aWeekendAsleepLeavesEveryCardTrueAndWhereYouPutIt() {
        claude("UserPromptSubmit", "c-work", folder: "/work/web")
        claude("UserPromptSubmit", "c-done", folder: "/work/api"); claude("Stop", "c-done", folder: "/work/api")
        claude("UserPromptSubmit", "c-hid", folder: "/work/old"); claude("Stop", "c-hid", folder: "/work/old")
        claude("UserPromptSubmit", "c-gone", folder: "/work/tmp"); claude("Stop", "c-gone", folder: "/work/tmp")
        codex("UserPromptSubmit", "x1", folder: "/work/cli"); codex("PermissionRequest", "x1", folder: "/work/cli", tool: "shell", input: "make")
        opencode([(id: "o1", folder: "/work/oc", busy: false, minutesAgo: 1)])
        claudeApp("a1", title: "Docs", folder: "/work/docs", minutesAgo: 1, more: turnSummary("completed", "Wrote the docs"))
        store.addManualSession(title: "HPC job", agent: .codex, projectID: nil, machine: "hpc", folder: "", status: .working, note: "")
        tick()
        store.setHidden(card("c-hid")!, true)
        store.remove(card("c-gone")!)
        expect("web: working", "api: finished", "cli: needsYou (Allow shell: make?)", "o1: finished", "Docs: finished", "HPC job: working")
        store.unread = []   // you looked at the popover before leaving

        letTimePass(hours: 62)
        opencode([(id: "o1", folder: "/work/oc", busy: false, minutesAgo: 62 * 60)])
        claudeApp("a1", title: "Docs", folder: "/work/docs", minutesAgo: 62 * 60, more: turnSummary("completed", "Wrote the docs"))
        restart(); tick()
        expect("web: working", "api: finished", "cli: needsYou (Allow shell: make?)", "o1: stopped", "Docs: stopped", "HPC job: working")
        XCTAssertEqual(store.unread, [], "nothing happened over the weekend")
        XCTAssertEqual(card("x1")!.statusSince.timeIntervalSinceNow, -62 * 3600, accuracy: 120, "waiting since Friday")
        XCTAssertEqual(card("a1")!.statusSince.timeIntervalSinceNow, -62 * 3600, accuracy: 120, "went quiet on Friday")
        tick(); restart(); tick()
        expect("web: working", "api: finished", "cli: needsYou (Allow shell: make?)", "o1: stopped", "Docs: stopped", "HPC job: working")
        XCTAssertEqual(store.hiddenSessions.map(\.id), ["c-hid"])
        XCTAssertTrue(store.wasRemoved("c-gone"))
        claude("UserPromptSubmit", "c-done", folder: "/work/api", ask: "Monday's task"); tick()
        XCTAssertEqual(card("c-done")?.status, .working)
        XCTAssertEqual(store.data.sessions.count, 7, "no doubles")
    }

    // You snooze a waiting card for an hour and quit AgentSignal. Opened within the hour it is still
    // snoozed; opened after it, the card counts again, with the same question.
    func test_snoozeHoldsAcrossARestartAndRunsOutWhileTheAppIsClosed() {
        codex("UserPromptSubmit", ask: "Release"); codex("PermissionRequest", tool: "shell", input: "make release"); tick()
        expect("app: needsYou (Allow shell: make release?)")
        XCTAssertEqual(waiting, 1)
        store.snooze(Store.snoozeKey(card("x1")!), until: Date().addingTimeInterval(3600))
        XCTAssertEqual(waiting, 0)
        restart(); tick()
        XCTAssertEqual(waiting, 0, "still snoozed after a restart")
        XCTAssertNotNil(store.snoozedUntil(Store.snoozeKey(card("x1")!)))
        letTimePass(hours: 2)
        restart()
        XCTAssertEqual(waiting, 1, "the hour ran out while the app was closed")
        tick()
        XCTAssertEqual(store.snoozes.count, 0)
        expect("app: needsYou (Allow shell: make release?)")
        restart(); tick()
        XCTAssertEqual(waiting, 1)
    }

    // A weekly limit passes 85%: one pop-up. You hide its line. Restarts neither repeat the pop-up nor
    // bring the line back. Next week's window gets its own line and pop-up.
    func test_limitAlertIsSentOnceAndStaysHiddenAcrossRestartsUntilTheNextWindow() {
        claude("Stop"); tick()
        let resets = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3 * 86400)
        store.data.accounts[0].usage = [UsageWindow(name: "Weekly", usedPercent: 90, resetsAt: resets)]; tick()
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 1)
        store.hideAttention(store.attention.first { $0.text.contains("Weekly") }!)
        restart(); store.checkLimitAlerts(); tick()
        XCTAssertNil(store.attention.first { $0.text.contains("Weekly") })
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 1)
        store.data.accounts[0].usage = [UsageWindow(name: "Weekly", usedPercent: 93, resetsAt: resets.addingTimeInterval(0.4))]
        restart(); store.checkLimitAlerts(); tick()
        XCTAssertNil(store.attention.first { $0.text.contains("Weekly") }, "the same window, a later reading")
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 1)
        store.data.accounts[0].usage = [UsageWindow(name: "Weekly", usedPercent: 4, resetsAt: resets.addingTimeInterval(7 * 86400))]
        restart(); tick()
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 1)
        store.data.accounts[0].usage = [UsageWindow(name: "Weekly", usedPercent: 88, resetsAt: resets.addingTimeInterval(7 * 86400))]; tick()
        XCTAssertNotNil(store.attention.first { $0.text.contains("Weekly") }, "next week's window")
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 2)
    }

    // MARK: Cloud cards

    // A cloud session works, you hide it, AgentSignal restarts, the turn ends (still hidden), another
    // restart, then you send it a new request: it is back.
    func test_cloudCardHiddenMidTurnStaysHiddenAcrossRestartsUntilYourNextRequest() {
        store.syncCloud([cloud("c1", .working, minutesAgo: 5)], agent: .claude, home: claudeHome)
        expect("c1: working")
        store.setHidden(card("c1")!, true)
        restart(); tick()
        store.syncCloud([cloud("c1", .working, minutesAgo: 1)], agent: .claude, home: claudeHome)
        expect(because: "the same turn, a little later")
        store.syncCloud([cloud("c1", .finished)], agent: .claude, home: claudeHome)
        expect(because: "the turn you hid it in ended")
        restart(); tick()
        store.syncCloud([cloud("c1", .finished)], agent: .claude, home: claudeHome)
        expect()
        XCTAssertEqual(card("c1")?.status, .finished)
        store.syncCloud([cloud("c1", .working)], agent: .claude, home: claudeHome)
        expect("c1: working", because: "a new turn")
        XCTAssertEqual(store.unread, [])
    }

    // You hide a working cloud session and close AgentSignal. Its turn ends and you send it a new request
    // before AgentSignal is open again, so the app never saw it finished.
    func test_cloudCardHiddenMidTurnComesBackForANewRequestSentWhileTheAppWasClosed() {
        XCTExpectFailure("Known issue 53: Cloud threads that were quiet, or behind 30 newer ones, are no longer followed")
        store.syncCloud([cloud("c1", .working, minutesAgo: 90)], agent: .claude, home: claudeHome)
        store.setHidden(card("c1")!, true)
        expect()
        letTimePass(hours: 3)
        restart(); tick()
        store.syncCloud([cloud("c1", .working, minutesAgo: 0)], agent: .claude, home: claudeHome)
        expect("c1: working", because: "three hours later it works again: that is a new request")
    }

    // MARK: Accounts and old data

    // Codex signs in with an API key, so its logs never carry a plan. Its card has an account; after a
    // restart it should still have one.
    func test_codexCardKeepsItsAccountAcrossARestart() {
        XCTExpectFailure("Known issue 37: Codex accounts without a plan, or added by hand, disappear at every restart")
        codex("UserPromptSubmit", ask: "Hello"); codex("Stop"); tick()
        XCTAssertNotNil(store.account(card("x1")?.accountID))
        let before = store.data.accounts
        restart(); tick()
        XCTAssertNotNil(store.account(card("x1")?.accountID), "the card's account was dropped at launch")
        XCTAssertEqual(store.data.accounts.map(\.id), before.map(\.id))
    }

    // You remove the Claude usage card and drag Codex above Antigravity. Restarts, new events and a new
    // reading of the limits keep both the removal and the order.
    func test_removedUsageCardAndCardOrderSurviveRestartsAndNewEvents() {
        codexLogin("me@example.com", plan: "pro")
        codexLog("one", plan: "pro", used: 20)
        claude("Stop"); hook(.agy, "Stop", "g1", folder: "/work/app", configDir: gemini); codex("Stop"); tick()
        XCTAssertEqual(Set(store.data.accounts.map(\.agent)), [.claude, .agy, .codex])
        store.remove(store.data.accounts.first { $0.agent == .claude }!)
        let codexID = store.data.accounts.first { $0.agent == .codex }!.id
        store.moveAccount(codexID, to: store.data.accounts.first { $0.agent == .agy }!.id)
        XCTAssertEqual(store.orderedAccounts.map(\.agent), [.codex, .agy])
        restart(); tick()
        claude("UserPromptSubmit", ask: "Hi"); claude("Stop"); codex("UserPromptSubmit"); codex("Stop")
        codexLog("two", plan: "pro", used: 35); tick()
        restart(); tick()
        XCTAssertEqual(store.orderedAccounts.map(\.agent), [.codex, .agy])
        XCTAssertEqual(store.orderedAccounts.first?.id, codexID, "the same account, not a new one")
        XCTAssertEqual(store.orderedAccounts.first?.usage.first?.usedPercent, 35)
        XCTAssertEqual(card("s1")?.status, .finished, "the session still has its card, only the usage card is gone")
    }

    // A data.json from an early version: a machine name with a number, two "Unsorted" projects, sessions
    // without titles, a Codex account from before workspaces. It goes through three launches, then an event.
    func test_dataFromAnEarlyVersionSettlesOnTheFirstLaunchAndThenStaysTheSame() throws {
        let day = "2026-12-20T10:00:00Z"
        func session(_ id: String, _ agent: String, _ project: String, _ account: String, folder: String, title: String, status: String) -> String {
            #"{"id":"\#(id)","agent":"\#(agent)","projectID":"\#(project)","accountID":"\#(account)","machine":"MacBook Pro (38)","folder":"\#(folder)","title":"\#(title)","runsIn":"terminal","status":"\#(status)","statusSince":"\#(day)","lastActivity":"\#(day)","started":"\#(day)","note":""}"#
        }
        func oldProject(_ id: String, _ name: String, _ folders: String) -> String {
            #"{"id":"\#(id)","name":"\#(name)","folders":[\#(folders)],"note":"","created":"\#(day)"}"#
        }
        let p1 = "11111111-1111-1111-1111-111111111111", p2 = "22222222-2222-2222-2222-222222222222", p3 = "33333333-3333-3333-3333-333333333333"
        let a1 = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", a2 = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
        let old = """
        {"projects":[\(oldProject(p1, "app", #""/work/app""#)),\(oldProject(p2, "Unsorted", "")),\(oldProject(p3, "Unsorted", ""))],
         "sessions":[\(session("old1", "claude", p1, a1, folder: "/work/app", title: "app", status: "working")),
                     \(session("old2", "codex", p2, a2, folder: "", title: "", status: "finished")),
                     \(session("old3", "agy", p3, a1, folder: "", title: "", status: "stopped"))],
         "accounts":[{"id":"\(a1)","agent":"claude","label":"Personal","email":"me@example.com","configDir":"\(claudeHome)","usage":[]},
                     {"id":"\(a2)","agent":"codex","label":"Personal","email":"","configDir":"\(Paths.home)/.codex","usage":[]}]}
        """
        try old.write(to: Paths.data, atomically: true, encoding: .utf8)
        store = Store(live: false)
        restart(); tick()
        expect("app: working", "Codex: finished", "Antigravity: stopped")
        XCTAssertEqual(Set(store.data.sessions.map(\.machine)), ["MacBook Pro"])
        XCTAssertEqual(store.data.projects.map(\.name).sorted(), ["Unsorted", "app"])
        XCTAssertEqual(project(of: "old2"), "Unsorted"); XCTAssertEqual(project(of: "old3"), "Unsorted")
        let files = try FileManager.default.contentsOfDirectory(atPath: Paths.support.path)
        XCTAssertFalse(files.contains { $0.hasPrefix("data-partly-read") || $0.hasPrefix("data-unreadable") }, "everything was read")
        let settled = store.data
        restart(); tick(); restart(); tick()
        XCTAssertEqual(store.data, settled, "later launches change nothing")
        claude("Stop", "old1"); tick()
        expect("app: finished", "Codex: finished", "Antigravity: stopped")
        XCTAssertEqual(store.data.accounts.filter { $0.agent == .claude }.count, 1)
        XCTAssertEqual(store.data.projects.count, 2)
    }

    // AgentSignal is closed (an update is replacing it). In those seconds Claude asks for permission and
    // is still waiting when the app is back. That is news: you should get the alert you would have got.
    func test_questionStillWaitingWhenTheAppOpensIsAlerted() {
        XCTExpectFailure("Known issue 76: A question asked while AgentSignal was closed gives no alert when it opens")
        claude("UserPromptSubmit", ask: "Deploy"); tick()
        expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "npm publish")
        restart()
        expect("app: needsYou (Allow Bash: npm publish?)")
        XCTAssertEqual(waiting, 1)
        tick()
        XCTAssertEqual(store.unread, ["s1"], "a question that is still open got no alert because it arrived while the app was closed")
    }
}
