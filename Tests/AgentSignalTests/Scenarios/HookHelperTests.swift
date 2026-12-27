import XCTest
@testable import AgentSignal

/// Whole sessions sent through the real hook helper (runBinary), then read by the app with tick().
@MainActor
final class HookHelperTests: ReplayTestCase {

    /// The helper's environment with extra variables (CLAUDE_CONFIG_DIR, CODEX_HOME, AGENTSIGNAL_SUPPORT…).
    private func withEnv(_ extra: [String: String]) -> [String: String] {
        ProcessInfo.processInfo.environment.merging(extra) { _, new in new }
    }

    /// Sends one event through the real helper and checks it exits 0 and prints nothing.
    private func send(_ json: String, agent: String = "claude", env: [String: String]? = nil) {
        let result = runBinary(["hook", agent], stdin: json, environment: env)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.output, "")
    }

    /// Starts the helper without waiting, so many can run at the same moment. Finish with `finish`.
    private func startHelper(_ args: [String], _ stdin: Data, env: [String: String]? = nil) -> (process: Process, output: Pipe) {
        let process = Process()
        process.executableURL = binary
        process.arguments = args
        process.environment = env ?? ProcessInfo.processInfo.environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try! process.run()
        input.fileHandleForWriting.write(stdin)
        try? input.fileHandleForWriting.close()
        return (process, output)
    }

    private func finish(_ helpers: [(process: Process, output: Pipe)]) {
        for h in helpers {
            h.process.waitUntilExit()
            XCTAssertEqual(h.process.terminationStatus, 0)
            XCTAssertEqual(h.output.fileHandleForReading.readDataToEndOfFile().count, 0)
        }
    }

    private var queueText: String { (try? String(contentsOf: Paths.events)) ?? "" }

    // Story: a complete Claude session with every hook event, a 2.7 MB tool output, nested tool input,
    // null and unknown fields, and an unknown event at the end. The card is checked after every step.
    func test_claudeSessionWithEveryEventShowsTheRightCardAtEachStep() {
        let big = String(repeating: "log line\n", count: 300_000)
        send(#"{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/work/app","source":"startup","model":"x","future_field":{"a":[1,2,null]}}"#)
        tick()
        expect("app: starting")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/work/app","prompt":"Fix the login bug 🐛 café naïve 中文"}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm test","description":null,"timeout":"120000"}}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"PostToolUse","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"\#(big)","stderr":""}}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm test"}}"#)
        tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        send(#"{"hook_event_name":"Notification","session_id":"s1","cwd":"/work/app","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}"#)
        tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        send(#"{"hook_event_name":"PostToolUse","session_id":"s1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm test"},"tool_response":"ok"}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Stop","session_id":"s1","cwd":"/work/app","stop_hook_active":false,"last_assistant_message":null}"#)
        tick()
        expect("app: finished")
        send(#"{"hook_event_name":"SessionEnd","session_id":"s1","cwd":"/work/app","reason":"other"}"#)
        tick()
        expect("app: stopped")
    }

    // Story: tool output and a long prompt go through the helper. The queue and the saved data keep
    // only the promised preview of the prompt, and no tool output.
    func test_toolOutputIsNotKeptAndLongPromptKeepsOnlyAPreview() {
        let prompt = (1...400).map { "word\($0)" }.joined(separator: " ") + " PROMPT-TAIL-MARKER"
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"p1","cwd":"/work/app","prompt":"\#(prompt)"}"#)
        send(#"{"hook_event_name":"PostToolUse","session_id":"p1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"cat big.txt"},"tool_response":"TOOLOUT-MARKER\#(String(repeating: "x", count: 2_000_000))"}"#)
        XCTAssertFalse(queueText.contains("TOOLOUT-MARKER"))
        XCTAssertFalse(queueText.contains("PROMPT-TAIL-MARKER"))
        tick()
        store.save()
        let saved = (try? String(contentsOf: Paths.data)) ?? ""
        XCTAssertFalse(saved.isEmpty)
        XCTAssertFalse(saved.contains("TOOLOUT-MARKER"))
        XCTAssertFalse(saved.contains("PROMPT-TAIL-MARKER"))
        XCTAssertLessThanOrEqual(card("p1")?.lastAsk?.count ?? 0, 201)
        expect("app: working")
    }

    // Story: a permission prompt, the app restarts, two hours pass, the answer comes from the terminal, then the turn ends.
    func test_permissionWaitSurvivesRestartAndTwoHoursThenFinishes() {
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s3","cwd":"/work/app","prompt":"Clean the build folder"}"#)
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s3","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#)
        tick()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        restart()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        letTimePass(hours: 2)
        restart()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        send(#"{"hook_event_name":"PostToolUse","session_id":"s3","cwd":"/work/app","tool_name":"Bash","tool_response":"done"}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Stop","session_id":"s3","cwd":"/work/app"}"#)
        tick()
        restart()
        expect("app: finished")
        XCTAssertNil(card("s3")?.waitingFor)
        XCTAssertNil(card("s3")?.pendingDecisionID)
    }

    // Story: a permission is refused in the terminal, Claude ends the turn, then a new request is asked and refused again.
    func test_refusedPermissionThenStopClearsTheButtons() {
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s4","cwd":"/work/app","prompt":"Push it"}"#)
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s4","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"git push"}}"#)
        tick()
        expect("app: needsYou (Allow Bash: git push?)")
        send(#"{"hook_event_name":"Stop","session_id":"s4","cwd":"/work/app"}"#)
        tick()
        expect("app: finished")
        XCTAssertNil(card("s4")?.waitingFor)
        XCTAssertNil(card("s4")?.pendingDecisionID)
        send(#"{"hook_event_name":"PreToolUse","session_id":"s4","cwd":"/work/app","tool_name":"Read","tool_input":{"file_path":"README.md"}}"#)
        tick()
        expect("app: working")
    }

    // Story: idle_prompt is not a question, an elicitation with no text still asks for you, the answer ends the wait.
    func test_onlyRealQuestionNotificationsWakeTheCard() {
        send(#"{"hook_event_name":"Stop","session_id":"s5","cwd":"/work/app"}"#)
        tick()
        expect("app: finished")
        send(#"{"hook_event_name":"Notification","session_id":"s5","cwd":"/work/app","notification_type":"idle_prompt","message":"Claude is waiting"}"#)
        tick()
        expect("app: finished")
        send(#"{"hook_event_name":"Notification","session_id":"s5","cwd":"/work/app","notification_type":"elicitation_dialog","message":null}"#)
        tick()
        expect("app: needsYou (Waiting for your input)")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s5","cwd":"/work/app","prompt":"Use postgres"}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Stop","session_id":"s5","cwd":"/work/app"}"#)
        tick()
        expect("app: finished")
    }

    // Story: a Codex request that Codex's own reviewer answers never shows needs-you. The reviewer
    // setting is read from the session log; the card follows the log as it changes.
    func test_codexRequestsItsOwnReviewerAnswersNeverShowNeedsYou() {
        let home = Paths.home + "/codex-work"
        codexChat("cx1", title: "Refactor parser", project: "tools", home: "codex-work")
        let log = home + "/sessions/2026/12/27/rollout-cx1.jsonl"
        TestEnv.write(#"{"type":"turn_context","payload":{"approvals_reviewer":"user"}}"# + "\n", to: log)
        let codex = withEnv(["CODEX_HOME": home])
        let request = #"{"hook_event_name":"PermissionRequest","session_id":"cx1","cwd":"/work/app","transcript_path":"\#(log)","tool_name":"Bash","tool_input":{"command":"node build.js"}}"#
        send(#"{"hook_event_name":"SessionStart","session_id":"cx1","cwd":"/work/app","source":"startup","transcript_path":"\#(log)"}"#, agent: "codex", env: codex)
        tick()
        expect("Refactor parser: starting")
        send(request, agent: "codex", env: codex)
        tick()
        expect("Refactor parser: needsYou (Allow Bash: node build.js?)")
        send(#"{"hook_event_name":"PostToolUse","session_id":"cx1","cwd":"/work/app","transcript_path":"\#(log)","tool_name":"Bash"}"#, agent: "codex", env: codex)
        tick()
        expect("Refactor parser: working")
        TestEnv.write(#"{"type":"turn_context","payload":{"approvals_reviewer":"auto_review"}}"# + "\n", to: log)
        send(request, agent: "codex", env: codex)
        tick()
        expect("Refactor parser: working")
        send(#"{"hook_event_name":"Stop","session_id":"cx1","cwd":"/work/app","transcript_path":"\#(log)"}"#, agent: "codex", env: codex)
        tick()
        expect("Refactor parser: finished")
        XCTAssertEqual(project(of: "cx1"), "tools")
    }

    // Story: Codex sub-agent and Guardian helper threads never get a card, even when they ask for permission.
    func test_codexHelperThreadsNeverGetACardEvenWhenTheyAskForPermission() {
        let codex = withEnv(["CODEX_HOME": Paths.home + "/codex-work"])
        codexChat("sub1", title: "Helper", source: "subagent", home: "codex-work")
        codexChat("guard1", title: "Guardian", source: "guardian", home: "codex-work")
        send(#"{"hook_event_name":"PermissionRequest","session_id":"sub1","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"ls"}}"#, agent: "codex", env: codex)
        send(#"{"hook_event_name":"PreToolUse","session_id":"guard1","cwd":"/","tool_name":"Bash"}"#, agent: "codex", env: codex)
        send(#"{"hook_event_name":"Stop","session_id":"sub1","cwd":"/work/app"}"#, agent: "codex", env: codex)
        tick()
        expect()
    }

    // Story: ten Claude and ten Codex helpers start at the same moment. Every line is whole and every card is right.
    func test_twentyHelpersAtTheSameMomentLoseNoEventAndMixNoCard() {
        let codex = withEnv(["CODEX_HOME": Paths.home + "/codex-none"])
        var helpers: [(process: Process, output: Pipe)] = []
        for i in 1...10 {
            helpers.append(startHelper(["hook", "claude"], Data(#"{"hook_event_name":"PreToolUse","session_id":"c\#(i)","cwd":"/work/c\#(i)","tool_name":"Bash","tool_input":{"command":"echo \#(i)"}}"#.utf8)))
        }
        for i in 1...10 {
            helpers.append(startHelper(["hook", "codex"], Data(#"{"hook_event_name":"PreToolUse","session_id":"x\#(i)","cwd":"/work/x\#(i)","tool_name":"Bash"}"#.utf8), env: codex))
        }
        finish(helpers)
        XCTAssertEqual(pendingEvents().count, 20)
        tick()
        let expected = (1...10).map { "c\($0): working" } + (1...10).map { "x\($0): working" }
        XCTAssertEqual(cards, expected.sorted())
    }

    // Story: twenty helpers each write a 2 MB tool output at once. Each line is still one whole event.
    func test_twentyBigHelpersAtOnceKeepEveryLineWhole() {
        let big = String(repeating: "y", count: 2_000_000)
        var helpers: [(process: Process, output: Pipe)] = []
        for i in 1...20 {
            helpers.append(startHelper(["hook", "claude"], Data(#"{"hook_event_name":"PostToolUse","session_id":"b\#(i)","cwd":"/work/b\#(i)","tool_name":"Bash","tool_response":"\#(big)"}"#.utf8)))
        }
        finish(helpers)
        XCTAssertEqual(pendingEvents().count, 20)
        for i in 1...20 {
            XCTAssertEqual(queueText.components(separatedBy: "\"session_id\":\"b\(i)\"").count, 2, "session b\(i)")
        }
        tick()
        XCTAssertEqual(cards, (1...20).map { "b\($0): working" }.sorted())
    }

    // Story: empty, broken and odd stdin arrives between real events. None of it breaks the helper or the cards.
    func test_emptyAndBrokenStdinNeverBreakTheAgentOrTheCards() {
        send(#"{"hook_event_name":"SessionStart","session_id":"s6","cwd":"/work/app"}"#)
        tick()
        expect("app: starting")
        for junk in ["", "   ", "[1,2]", "null", "{", #"{"hook_event_name":"#] {
            let result = runBinary(["hook", "claude"], stdin: junk)
            XCTAssertEqual(result.code, 0, "stdin \(junk)")
            XCTAssertEqual(result.output, "")
        }
        tick()
        expect("app: starting")
        send(#"{"session_id":"s6","cwd":"/work/app"}"#)
        tick()
        expect("app: starting")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s6","cwd":"/work/app","prompt":"Go"}"#)
        tick()
        expect("app: working")
    }

    // Story: one byte that is not UTF-8 sits inside a Stop event. The session still finishes.
    func test_invalidUTF8InsideAStopStillFinishesTheCard() {
        XCTExpectFailure("Known issue 57: Half an emoji or a broken character drops the whole event")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s7","cwd":"/work/app","prompt":"Read the file"}"#)
        tick()
        expect("app: working")
        var bytes = Array(#"{"hook_event_name":"Stop","session_id":"s7","cwd":"/work/app","last_assistant_message":"done "#.utf8)
        bytes += [0xFF, 0xFE, 0xC3]
        bytes += Array(#" end"}"#.utf8)
        finish([startHelper(["hook", "claude"], Data(bytes))])
        tick()
        expect("app: finished")
    }

    // Story: a half emoji written as a JSON escape (a lone surrogate) sits in a field the helper never keeps.
    // A whole emoji in the same place is fine. Only the whole one is queued.
    func test_loneSurrogateDropsTheWholeEventWhileAWholeEmojiPasses() {
        XCTExpectFailure("Known issue 57: Half an emoji or a broken character drops the whole event")
        send(#"{"hook_event_name":"Stop","session_id":"d1","cwd":"/w","x":"\ud83d"}"#)
        send(#"{"hook_event_name":"Stop","session_id":"d2","cwd":"/w","x":"\ud83d\ude00"}"#)
        XCTAssertEqual(pendingEvents().map { $0.payload["session_id"]?.string ?? "-" }, ["d2"], "only the whole emoji is queued")
    }

    // Story: a turn ends on an error. The last message has a half emoji written as a JSON escape (what a
    // JavaScript tool writes for a cut-off character). The card still asks for you.
    func test_stopFailureWithAnEscapedHalfEmojiStillNeedsYou() {
        XCTExpectFailure("Known issue 57: Half an emoji or a broken character drops the whole event")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s8","cwd":"/work/app","prompt":"Deploy"}"#)
        tick()
        send(#"{"hook_event_name":"StopFailure","session_id":"s8","cwd":"/work/app","last_assistant_message":"Rate limit reached \ud83d"}"#)
        tick()
        XCTAssertEqual(card("s8")?.status, .needsYou)
        XCTAssertNotNil(card("s8")?.waitingFor)
    }

    // Story: the folder was deleted while the session ran. The card keeps its name and goes on through the whole session.
    func test_folderThatWasDeletedStillShowsItsCardThroughTheWholeSession() {
        let gone = "/Users/x/deleted-project"
        send(#"{"hook_event_name":"SessionStart","session_id":"s9","cwd":"\#(gone)","source":"startup"}"#)
        tick()
        expect("deleted-project: starting")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s9","cwd":"\#(gone)","prompt":"Tidy up"}"#)
        tick()
        expect("deleted-project: working")
        send(#"{"hook_event_name":"Stop","session_id":"s9","cwd":"\#(gone)"}"#)
        tick()
        restart()
        expect("deleted-project: finished")
        XCTAssertNotNil(project(of: "s9"))
    }

    // Story: the support folder is read-only. The helper must still exit 0 and print nothing.
    func test_helperWithAReadOnlySupportFolderExitsZeroAndPrintsNothing() {
        let folder = Paths.home + "/readonly-support"
        try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try! FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"Stop","session_id":"ro1","cwd":"/work/app"}"#,
                               environment: withEnv(["AGENTSIGNAL_SUPPORT": folder]))
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.output, "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/events.jsonl"))
    }

    // Story: the support folder is missing, several levels deep. The helper makes it and writes the event.
    func test_helperCreatesAMissingSupportFolderAndWritesTheEvent() {
        let folder = Paths.home + "/not/yet/there"
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"Stop","session_id":"m1","cwd":"/work/app"}"#,
                               environment: withEnv(["AGENTSIGNAL_SUPPORT": folder]))
        XCTAssertEqual(result.code, 0)
        let text = (try? String(contentsOfFile: folder + "/events.jsonl", encoding: .utf8)) ?? ""
        XCTAssertEqual(text.split(separator: "\n").count, 1)
    }

    // Story: an Antigravity session from its status line to finished. The email in the status line never reaches the queue.
    func test_antigravitySessionFromItsStatusLineToFinished() {
        let statusLine = #"{"quota":{"gemini-5h":{"remaining_fraction":0.4,"reset_time":"2026-12-27T18:00:00Z"}},"plan_tier":"ultra","email":"private@example.com"}"#
        let result = runBinary(["statusline", "agy"], stdin: statusLine)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.output, "")
        XCTAssertFalse(queueText.contains("private@example.com"))
        send(#"{"hookEventName":"SessionStart","conversationId":"g1","workspacePaths":["/work/agy-app"]}"#, agent: "agy")
        tick()
        expect("agy-app: starting")
        send(#"{"hookEventName":"PreInvocation","conversationId":"g1","workspacePaths":["/work/agy-app"],"prompt":"Add a test"}"#, agent: "agy")
        tick()
        expect("agy-app: working")
        send(#"{"hookEventName":"PreToolUse","conversationId":"g1","workspacePaths":["/work/agy-app"],"tool_name":"run_command","tool_input":{"CommandLine":"swift test"}}"#, agent: "agy")
        send(#"{"hookEventName":"PostInvocation","conversationId":"g1","workspacePaths":["/work/agy-app"]}"#, agent: "agy")
        tick()
        expect("agy-app: working", because: "only one model call of the turn is over")
        send(#"{"hookEventName":"Stop","conversationId":"g1","workspacePaths":["/work/agy-app"]}"#, agent: "agy")
        tick()
        expect("agy-app: finished")
        XCTAssertNotNil(store.data.accounts.first { $0.agent == .agy }?.plan)
    }

    // Story: the Claude status line records its own account's limits; an empty window is skipped; the account is the CLAUDE_CONFIG_DIR one.
    func test_claudeStatusLineRecordsItsOwnAccountAndSkipsEmptyWindows() {
        let claudeHome = Paths.home + "/claude-work"
        let input = #"{"session_id":"s1","rate_limits":{"five_hour":{"used_percentage":42,"resets_at":1798400000},"seven_day":null}}"#
        let result = runBinary(["statusline"], stdin: input, environment: withEnv(["CLAUDE_CONFIG_DIR": claudeHome]))
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.output, "")
        tick()
        let account = store.data.accounts.first { $0.agent == .claude && $0.configDir == claudeHome }
        XCTAssertEqual(account?.usage.map(\.name), ["5-hour"])
        XCTAssertEqual(account?.usage.first?.usedPercent, 42)
    }

    // Story: the user's own status line command gets the same JSON and its output is printed, as Claude Code expects.
    func test_statusLineRunsYourOwnCommandWithTheSameInputAndPrintsItsOutput() {
        TestEnv.write("cat", to: Paths.statuslinePassthrough.path)
        let input = #"{"session_id":"s9","model":{"name":"x"},"rate_limits":{"five_hour":{"used_percentage":5}}}"#
        let result = runBinary(["statusline"], stdin: input)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.output, input)
        tick()
        XCTAssertEqual(store.data.accounts.first { $0.agent == .claude }?.usage.first?.usedPercent, 5)
    }

    // Story: two Claude config folders at once. Their sessions and limits stay on their own accounts.
    func test_twoClaudeConfigFoldersKeepTheirSessionsApart() {
        let a = Paths.home + "/claude-a", b = Paths.home + "/claude-b"
        send(#"{"hook_event_name":"SessionStart","session_id":"a1","cwd":"/work/a","source":"startup"}"#, env: withEnv(["CLAUDE_CONFIG_DIR": a]))
        send(#"{"hook_event_name":"SessionStart","session_id":"b1","cwd":"/work/b","source":"startup"}"#, env: withEnv(["CLAUDE_CONFIG_DIR": b]))
        send(#"{"hook_event_name":"PermissionRequest","session_id":"b1","cwd":"/work/b","tool_name":"Bash","tool_input":{"command":"ls"}}"#, env: withEnv(["CLAUDE_CONFIG_DIR": b]))
        tick()
        expect("a: starting", "b: needsYou (Allow Bash: ls?)")
        XCTAssertNotEqual(card("a1")?.accountID, card("b1")?.accountID)
    }

    // Story: events written while the app is closed are read at launch. A repeated event makes no second card.
    func test_eventsWrittenWhileTheAppIsClosedAreReadAtLaunch() {
        send(#"{"hook_event_name":"SessionStart","session_id":"s10","cwd":"/work/app","source":"startup"}"#)
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s10","cwd":"/work/app","prompt":"Clean"}"#)
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s10","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"rm x"}}"#)
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s10","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"rm x"}}"#)
        restart()
        expect("app: needsYou (Allow Bash: rm x?)")
        send(#"{"hook_event_name":"Stop","session_id":"s10","cwd":"/work/app"}"#)
        restart()
        expect("app: finished")
    }

    // Story: an event this app does not know, sent twice, and an unknown field change nothing about the status.
    func test_unknownEventsAndRepeatsKeepOneCardWithItsStatus() {
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s11","cwd":"/work/app","prompt":"Go"}"#)
        tick()
        send(#"{"hook_event_name":"SomethingNew","session_id":"s11","cwd":"/work/app","data":{"x":1.5,"y":"2"}}"#)
        send(#"{"hook_event_name":"SomethingNew","session_id":"s11","cwd":"/work/app","data":{"x":1.5,"y":"2"}}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Stop","session_id":"s11","cwd":"/work/app"}"#)
        send(#"{"hook_event_name":"Stop","session_id":"s11","cwd":"/work/app"}"#)
        tick()
        expect("app: finished")
    }

    // Story: you approve a command in the terminal within a second. Claude's permission notice arrives a few
    // seconds after the request, so it comes after the approval. The card must not show needs-you again.
    func test_permissionNoticeThatArrivesAfterYouAnsweredDoesNotBringBackNeedsYou() {
        XCTExpectFailure("Known issue 31: An allowed command still says Needs you until it ends")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s20","cwd":"/work/app","prompt":"Run tests"}"#)
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s20","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"npm test"}}"#)
        tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        send(#"{"hook_event_name":"PostToolUse","session_id":"s20","cwd":"/work/app","tool_name":"Bash","tool_response":"ok"}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Notification","session_id":"s20","cwd":"/work/app","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}"#)
        tick()
        expect("app: working")
    }

    // Story: a Bash command that writes a 200 KB file with a heredoc asks for permission. The card keeps a short line.
    func test_longCommandAwaitingPermissionKeepsAShortLine() {
        XCTExpectFailure("Known issue 58: Very long commands and error messages are kept whole")
        let command = "cat > notes.txt <<'EOF' " + String(repeating: "note ", count: 40_000) + " EOF"
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s21","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#)
        tick()
        XCTAssertEqual(card("s21")?.status, .needsYou)
        XCTAssertLessThan(card("s21")?.waitingFor?.count ?? 0, 1_000)
    }

    // Story: a turn fails and its last message is 1 MB. The card keeps a short note of it, not the whole answer.
    func test_failedTurnKeepsAShortNoteNotTheWholeAnswer() {
        XCTExpectFailure("Known issue 58: Very long commands and error messages are kept whole")
        let answer = "ANSWER-TEXT " + String(repeating: "word ", count: 200_000)
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s22","cwd":"/work/app","prompt":"Explain"}"#)
        send(#"{"hook_event_name":"StopFailure","session_id":"s22","cwd":"/work/app","last_assistant_message":"\#(answer)"}"#)
        tick()
        XCTAssertEqual(card("s22")?.status, .needsYou)
        XCTAssertLessThan(card("s22")?.waitingFor?.count ?? 0, 1_000)
    }

    // Story: you end a session, then resume it later. The same card comes back and works again.
    func test_resumedSessionComesBackAfterItEnded() {
        send(#"{"hook_event_name":"SessionStart","session_id":"s23","cwd":"/work/app","source":"startup"}"#)
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s23","cwd":"/work/app","prompt":"Start"}"#)
        send(#"{"hook_event_name":"Stop","session_id":"s23","cwd":"/work/app"}"#)
        send(#"{"hook_event_name":"SessionEnd","session_id":"s23","cwd":"/work/app"}"#)
        tick()
        expect("app: stopped")
        send(#"{"hook_event_name":"SessionStart","session_id":"s23","cwd":"/work/app","source":"resume"}"#)
        tick()
        expect("app: starting")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s23","cwd":"/work/app","prompt":"Continue"}"#)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Stop","session_id":"s23","cwd":"/work/app"}"#)
        tick()
        expect("app: finished")
        XCTAssertEqual(store.sessions.count, 1)
    }

    // Story: you approve a command, then its output ends in half an emoji (a JSON escape of a lone surrogate).
    // The approval's end must still clear needs-you.
    func test_halfEmojiInToolOutputAfterAnApprovalDoesNotLeaveNeedsYou() {
        XCTExpectFailure("Known issue 57: Half an emoji or a broken character drops the whole event")
        send(#"{"hook_event_name":"UserPromptSubmit","session_id":"s24","cwd":"/work/app","prompt":"List"}"#)
        send(#"{"hook_event_name":"PermissionRequest","session_id":"s24","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        tick()
        expect("app: needsYou (Allow Bash: ls?)")
        send(#"{"hook_event_name":"PostToolUse","session_id":"s24","cwd":"/work/app","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"file 😀 partial \ud83d"}}"#)
        tick()
        expect("app: working")
    }

    // Story: you press Esc in Codex while it works. Codex sends Interrupt; the card says finished, then the session ends.
    func test_codexInterruptFinishesTheCard() {
        let codex = withEnv(["CODEX_HOME": Paths.home + "/codex-none"])
        send(#"{"hook_event_name":"SessionStart","session_id":"cx2","cwd":"/work/app","source":"startup"}"#, agent: "codex", env: codex)
        send(#"{"hook_event_name":"PreToolUse","session_id":"cx2","cwd":"/work/app","tool_name":"Bash"}"#, agent: "codex", env: codex)
        tick()
        expect("app: working")
        send(#"{"hook_event_name":"Interrupt","session_id":"cx2","cwd":"/work/app"}"#, agent: "codex", env: codex)
        tick()
        expect("app: finished")
        send(#"{"hook_event_name":"SessionEnd","session_id":"cx2","cwd":"/work/app"}"#, agent: "codex", env: codex)
        tick()
        expect("app: stopped")
    }
}
