import XCTest
@testable import AgentSignal

/// Stories about requests and answers: Allow, Deny, the hook helper that waits, and questions.
@MainActor
final class PermissionsTests: ReplayTestCase {
    private func only() -> Session { store.sessions[0] }
    private var buttons: String? { store.sessions.first?.pendingDecisionID }
    /// What the waiting helper would read.
    private func received(_ id: String) -> String? { try? String(contentsOf: Paths.decisions.appendingPathComponent(id)) }
    private func answerWaitsFor(_ seconds: Int) { try! "\(seconds)".write(to: Paths.answerPermissions, atomically: true, encoding: .utf8) }
    private func waitForRequest() {
        for _ in 0..<80 {
            if pendingEvents().contains(where: { $0.decisionID != nil }) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("the helper queued no request")
    }

    // Three requests in a row: one allowed here, one denied in the terminal, one nobody answers in time.
    func test_threeRequestsInARowEachGetTheirOwnButtons() {
        let a = UUID().uuidString, b = UUID().uuidString, c = UUID().uuidString
        claude("UserPromptSubmit", ask: "Ship it"); claude("PreToolUse", tool: "Bash"); claude("PermissionRequest", tool: "Bash", input: "npm test", decision: a); tick()
        expect("app: needsYou (Allow Bash: npm test?)"); XCTAssertEqual(buttons, a); XCTAssertEqual(store.unread, ["s1"])
        store.unread = []; store.answer(only(), allow: true)
        expect("app: working"); XCTAssertEqual(received(a), "allow"); XCTAssertNil(buttons)
        claude("PermissionResolved", decision: a); claude("PostToolUse", tool: "Bash"); claude("PreToolUse", tool: "Bash")
        claude("PermissionRequest", tool: "Bash", input: "npm run build", decision: b); tick()
        expect("app: needsYou (Allow Bash: npm run build?)"); XCTAssertEqual(buttons, b); XCTAssertEqual(store.unread, ["s1"])
        store.unread = []; claude("PreToolUse", tool: "Read"); tick()   // denied in the terminal, it went on
        expect("app: working"); XCTAssertNil(buttons)
        claude("PermissionResolved", decision: b); claude("PermissionRequest", tool: "Bash", input: "git push", decision: c); tick()
        expect("app: needsYou (Allow Bash: git push?)"); XCTAssertEqual(buttons, c); XCTAssertEqual(store.unread, ["s1"])
        claude("PermissionResolved", decision: c); tick()
        expect("app: needsYou (Allow Bash: git push?)"); XCTAssertNil(buttons, "the helper gave up, the prompt is still there")
        claude("PostToolUse", tool: "Bash"); claude("Stop"); tick()
        expect("app: finished")
    }

    // Two subagents of one session ask at once. You allow the newer one; the older one is still waiting.
    func test_answeringOneSubagentsRequestLeavesTheOtherWaiting() {
        XCTExpectFailure("Known issue 2: When two requests wait, answering one hides the other")
        let a = UUID().uuidString, b = UUID().uuidString
        claude("UserPromptSubmit", ask: "Audit both services"); tick()
        claude("PreToolUse", tool: "Bash", more: ["agent_id": "one"]); claude("PermissionRequest", tool: "Bash", input: "rm -r build", decision: a, more: ["agent_id": "one"]); tick()
        claude("PreToolUse", tool: "Bash", more: ["agent_id": "two"]); claude("PermissionRequest", tool: "Bash", input: "npm publish", decision: b, more: ["agent_id": "two"]); tick()
        expect("app: needsYou (Allow Bash: npm publish?)"); XCTAssertEqual(buttons, b)
        store.answer(only(), allow: true); claude("PermissionResolved", decision: b); tick()
        XCTAssertEqual(received(b), "allow"); XCTAssertNil(received(a))
        XCTAssertEqual(only().status, .needsYou, "the first subagent still waits for you")
        XCTAssertEqual(buttons, a, "and can still be answered")
    }

    // You Deny. Claude reads "Denied from AgentSignal", carries on, and answers in text.
    func test_afterDenyTheAgentIsStillWorkingAndYouHearWhenItFinishes() {
        XCTExpectFailure("Known issue 4: Deny shows Finished at once, though the agent goes on")
        let a = UUID().uuidString
        claude("UserPromptSubmit", ask: "Clean up"); claude("PreToolUse", tool: "Bash"); claude("PermissionRequest", tool: "Bash", input: "rm -r build", decision: a); tick()
        store.unread = []; store.answer(only(), allow: false)
        XCTAssertEqual(received(a), "deny")
        XCTAssertEqual(only().status, .working, "a denied tool doesn't end the turn")
        claude("PermissionResolved", decision: a); tick()
        claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"], "the turn ended now, you weren't told")
    }

    // Codex: you allow, it runs, asks again, you press Esc (Codex reports Interrupt).
    func test_codexAllowThenInterruptOnTheNextRequest() {
        let a = UUID().uuidString, b = UUID().uuidString
        codex("UserPromptSubmit", ask: "Build"); codex("PermissionRequest", tool: "shell", input: "make", decision: a); tick()
        store.answer(only(), allow: true); XCTAssertEqual(received(a), "allow"); expect("app: working")
        codex("PermissionResolved", decision: a); codex("PostToolUse", tool: "shell"); codex("PermissionRequest", tool: "shell", input: "make install", decision: b); tick()
        expect("app: needsYou (Allow shell: make install?)"); XCTAssertEqual(buttons, b)
        codex("Interrupt"); tick()
        expect("app: finished"); XCTAssertNil(buttons)
        codex("PermissionResolved", decision: b); restart()
        expect("app: finished"); XCTAssertNil(buttons)
    }

    // Claude asks you a multiple-choice question. The real helper reports it while answering is on.
    func test_aQuestionFromClaudeShowsTheQuestionAndNoAllowButton() {
        XCTExpectFailure("Known issue 20: Claude's questions and plans read \"Allow AskUserQuestion: questions?\" with Allow and Deny")
        answerWaitsFor(3)
        let json = #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which database should I use?","header":"DB","options":[{"label":"Postgres"},{"label":"SQLite"}]}]}}"#
        runBinary(["hook", "claude"], stdin: json) {
            for _ in 0..<80 where self.pendingEvents().isEmpty { Thread.sleep(forTimeInterval: 0.1) }
            self.tick()
            XCTAssertEqual(self.only().status, .needsYou)
            XCTAssertTrue(self.only().waitingFor?.contains("Which database") == true, self.only().waitingFor ?? "nil")
            XCTAssertNil(self.buttons, "Allow / Deny can't pick an answer")
        }
    }

    // Claude finishes planning and asks you to approve the plan.
    func test_planApprovalSaysWhatThePlanIs() {
        XCTExpectFailure("Known issue 20: Claude's questions and plans read \"Allow AskUserQuestion: questions?\" with Allow and Deny")
        let json = #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"ExitPlanMode","tool_input":{"plan":"Move the login to OAuth\n1. add the client\n2. migrate users"}}"#
        runBinary(["hook", "claude"], stdin: json)
        tick()
        XCTAssertEqual(only().status, .needsYou)
        XCTAssertTrue(only().waitingFor?.contains("OAuth") == true, only().waitingFor ?? "nil")
    }

    // A request waits; you click the card's check mark instead. No button may be left that does nothing.
    func test_markingAWaitingCardFinishedTakesItsButtonsAway() {
        XCTExpectFailure("Known issue 32: Allow and Deny stay on a card that can't be answered anymore")
        let a = UUID().uuidString
        claude("UserPromptSubmit", ask: "Deploy"); claude("PermissionRequest", tool: "Bash", input: "./deploy.sh", decision: a); tick()
        store.setStatus(only(), .finished)
        XCTAssertEqual(only().status, .finished)
        restart()
        XCTAssertNil(buttons, "Allow / Deny still drawn, and answer() ignores them on a finished card")
    }

    // You answer in the terminal; Claude Code stops the waiting helper, so it never says it is done.
    func test_buttonsGoAwayWhenTheWaitingHelperIsStopped() throws {
        XCTExpectFailure("Known issue 32: Allow and Deny stay on a card that can't be answered anymore")
        answerWaitsFor(2)
        let helper = Process(), input = Pipe()
        helper.executableURL = binary; helper.arguments = ["hook", "claude"]
        helper.standardInput = input; helper.standardOutput = Pipe()
        try helper.run()
        input.fileHandleForWriting.write(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm run e2e"}}"#.utf8))
        try input.fileHandleForWriting.close()
        waitForRequest(); tick()
        let id = try XCTUnwrap(buttons)
        helper.terminate(); helper.waitUntilExit()
        Thread.sleep(forTimeInterval: 3)   // past the helper's own limit
        tick(); tick(); restart()
        XCTAssertNil(buttons, "nothing is waiting to read an answer")
        if buttons != nil { store.answer(only(), allow: true); XCTAssertNil(received(id), "a file nobody will ever read") }
    }

    // The app is quit while a request waits, the helper gives up, you open the app again.
    func test_restartAfterTheHelperGaveUpShowsNeedsYouWithoutButtons() {
        answerWaitsFor(1)
        claude("UserPromptSubmit", ask: "Test"); tick()
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm test"}}"#)
        XCTAssertEqual(result.output, "", "Claude shows its own prompt")
        restart()
        expect("app: needsYou (Allow Bash: npm test?)"); XCTAssertNil(buttons)
        letTimePass(hours: 2); restart()
        expect("app: needsYou (Allow Bash: npm test?)")
    }

    // A long multi-line command: all of it is on the card, you restart, Deny, and the helper prints it.
    func test_aLongCommandAnsweredAfterARestartReachesTheAgent() throws {
        answerWaitsFor(20)
        let command = "set -e\\n" + String(repeating: "echo deploy-step && ", count: 300) + "rm -rf dist"
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#) {
            self.waitForRequest(); self.tick(); self.restart()
            XCTAssertTrue(self.only().waitingFor?.hasSuffix("rm -rf dist?") == true)
            XCTAssertTrue(self.only().waitingFor?.contains("set -e\n") == true)
            self.store.answer(self.only(), allow: false)
        }
        XCTAssertTrue(result.output.contains(#""behavior":"deny""#), result.output)
        tick(); XCTAssertNil(buttons)
        XCTAssertEqual((try FileManager.default.contentsOfDirectory(atPath: Paths.decisions.path)), [], "no leftover answer")
    }

    // Esc on a request, then you ask again and it wants the same command.
    func test_escThenTheSameCommandAgainAlertsAgain() {
        let a = UUID().uuidString, b = UUID().uuidString
        claude("UserPromptSubmit", ask: "Test", pid: getpid()); claude("PermissionRequest", tool: "Bash", input: "npm test", pid: getpid(), decision: a); tick()
        claudeSays("idle"); tick()
        expect("app: finished"); XCTAssertNil(buttons)
        store.unread = []; claudeSays("busy")
        claude("UserPromptSubmit", ask: "Test again", pid: getpid()); claude("PreToolUse", tool: "Bash", pid: getpid())
        claude("PermissionRequest", tool: "Bash", input: "npm test", pid: getpid(), decision: b); tick()
        expect("app: needsYou (Allow Bash: npm test?)"); XCTAssertEqual(buttons, b); XCTAssertEqual(store.unread, ["s1"])
    }

    // The terminal is closed while a request waits; the card you still see is clicked, then the app restarts.
    func test_closingTheTerminalOnARequestStopsTheCard() {
        let agent = process(), a = UUID().uuidString
        claude("UserPromptSubmit", ask: "Test", pid: agent.processIdentifier); claude("PermissionRequest", tool: "Bash", input: "npm test", pid: agent.processIdentifier, decision: a); tick()
        let shown = only()
        agent.terminate(); agent.waitUntilExit(); tick()
        XCTAssertEqual(only().status, .stopped); XCTAssertNil(buttons)
        store.answer(shown, allow: true)
        XCTAssertEqual(only().status, .stopped); XCTAssertNil(received(a))
        claude("PermissionResolved", decision: a); restart()
        XCTAssertEqual(only().status, .stopped); XCTAssertNil(buttons)
    }

    // You hid the card and its project; a request brings both back with buttons; answering keeps it listed.
    func test_aHiddenCardThatAsksComesBackWithButtons() {
        let a = UUID().uuidString
        claude("UserPromptSubmit", ask: "Test"); tick()
        store.setHidden(only(), true); store.setHidden(store.data.projects[0], true); restart()
        expect()
        claude("PermissionRequest", tool: "Bash", input: "npm test", decision: a); tick()
        expect("app: needsYou (Allow Bash: npm test?)"); XCTAssertEqual(buttons, a); XCTAssertEqual(store.unread, ["s1"])
        store.answer(only(), allow: true)
        expect("app: working"); XCTAssertEqual(received(a), "allow")
    }

    // A removed card stays away through a request and its timeout, and returns with your next message.
    func test_aRemovedCardStaysAwayThroughARequestAndItsTimeout() {
        let a = UUID().uuidString
        claude("UserPromptSubmit", ask: "Test"); tick()
        store.remove(only())
        claude("PreToolUse", tool: "Bash"); claude("PermissionRequest", tool: "Bash", input: "npm test", decision: a); tick(); expect()
        claude("PermissionResolved", decision: a); restart(); expect()
        claude("UserPromptSubmit", ask: "Again"); tick()
        expect("app: working"); XCTAssertNil(buttons)
    }

    // You snooze a waiting card; the helper gives up and Claude repeats itself; a different request wakes it.
    func test_aSnoozedRequestStaysSnoozedUntilItAsksSomethingElse() {
        let a = UUID().uuidString, b = UUID().uuidString
        claude("UserPromptSubmit", ask: "Test"); claude("PermissionRequest", tool: "Bash", input: "npm test", minutesAgo: 5, decision: a); tick()
        store.snooze(Store.snoozeKey(only()), until: Date() + 3600)
        claude("PermissionResolved", decision: a); claude("Notification", more: ["notification_type": "permission_prompt"]); tick(); restart()
        XCTAssertNotNil(store.snoozedUntil(Store.snoozeKey(only()))); XCTAssertNil(buttons)
        claude("PermissionRequest", tool: "Bash", input: "git push", decision: b); tick()
        XCTAssertNil(store.snoozedUntil(Store.snoozeKey(only()))); XCTAssertEqual(buttons, b)
    }

    // An MCP server asks you to fill in a form; "still idle" reminders don't change it; then the tool runs.
    func test_anElicitationNeedsYouUntilTheToolRuns() {
        claude("UserPromptSubmit", ask: "File the ticket"); claude("PreToolUse", tool: "mcp__jira__create")
        claude("Notification", more: ["notification_type": "elicitation_dialog", "message": "Jira needs a project key"]); tick()
        expect("app: needsYou (Jira needs a project key)"); XCTAssertNil(buttons); XCTAssertEqual(store.unread, ["s1"])
        claude("Notification", more: ["notification_type": "idle_prompt"]); tick(); restart()
        expect("app: needsYou (Jira needs a project key)")
        claude("PostToolUse", tool: "mcp__jira__create"); claude("Stop"); tick()
        expect("app: finished")
    }

    // Codex, first with its own reviewer (nothing to answer), then you switch it to ask you.
    func test_codexReviewerThenYouAsTheReviewer() {
        answerWaitsFor(3)
        let log = Paths.home + "/.codex/sessions/r.jsonl"
        let stdin = #"{"hook_event_name":"PermissionRequest","session_id":"x1","cwd":"/work/app","transcript_path":"\#(log)","tool_name":"Bash","tool_input":{"command":"make"}}"#
        codex("UserPromptSubmit", ask: "Build"); tick()
        TestEnv.write(#"{"approvals_reviewer":"auto_review"}"#, to: log)
        XCTAssertEqual(runBinary(["hook", "codex"], stdin: stdin).output, "")
        tick(); expect("app: working"); XCTAssertNil(buttons); XCTAssertTrue(store.unread.isEmpty)
        TestEnv.write(#"{"approvals_reviewer":"auto_review"}"# + "\n" + #"{"approvals_reviewer":"user"}"#, to: log)
        let result = runBinary(["hook", "codex"], stdin: stdin) {
            self.waitForRequest(); self.tick()
            self.expect("app: needsYou (Allow Bash: make?)")
            self.store.answer(self.only(), allow: true)
        }
        XCTAssertTrue(result.output.contains(#""behavior":"allow""#), result.output)
        tick(); expect("app: working")
    }

    // opencode asks, you allow in opencode, it asks again, you reject and it goes idle.
    func test_opencodePermissionAnsweredInOpencode() {
        opencode([("ses_1", "/work/app", true, 0)]); tick()
        hook(.opencode, "PermissionRequest", "ses_1", folder: "/work/app", tool: "bash", configDir: OpenCode.configDir); tick(); tick()
        expect("ses_1: needsYou (Allow bash?)"); XCTAssertNil(buttons)
        hook(.opencode, "PostToolUse", "ses_1", folder: "/work/app", configDir: OpenCode.configDir); tick()
        expect("ses_1: working")
        hook(.opencode, "PermissionRequest", "ses_1", folder: "/work/app", tool: "edit", configDir: OpenCode.configDir); tick()
        expect("ses_1: needsYou (Allow edit?)")
        opencode([("ses_1", "/work/app", false, 0)])
        hook(.opencode, "Stop", "ses_1", folder: "/work/app", configDir: OpenCode.configDir); tick(); restart()
        expect("ses_1: finished")
    }
}
