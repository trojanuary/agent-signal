import SwiftUI
import XCTest
@testable import AgentSignal

/// Runs the real AgentSignal binary the way an agent's hook does.
final class HookCLITests: AgentSignalTestCase {

    func test_C01_hookWritesOneEventAndExitsZero() {
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"Stop","session_id":"abc","cwd":"/work/app"}"#)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.output, "", "hooks must print nothing unless answering a permission")
        let events = pendingEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.agent, .claude)
        XCTAssertEqual(events.first?.event, "Stop")
        XCTAssertEqual(events.first?.payload["session_id"]?.string, "abc")
        XCTAssertEqual(events.first?.configDir, TestEnv.home + "/.claude")
    }

    func test_C02_codexHookKnowsWhichLogin() {
        runBinary(["hook", "codex", "--home", "/Users/x/.codex-work"], stdin: #"{"hook_event_name":"Stop","session_id":"c"}"#)
        XCTAssertEqual(pendingEvents().first?.configDir, "/Users/x/.codex-work")
    }

    func test_C03_antigravityHookUsesCamelCaseEventName() {
        runBinary(["hook", "agy"], stdin: #"{"hookEventName":"PostInvocation","conversationId":"g1"}"#)
        XCTAssertEqual(pendingEvents().first?.event, "PostInvocation")
        XCTAssertEqual(pendingEvents().first?.configDir, TestEnv.home + "/.gemini")
    }

    func test_C04_garbageInputNeverBreaksTheAgent() {
        XCTAssertEqual(runBinary(["hook", "claude"], stdin: "this is not json").code, 0)
        XCTAssertEqual(runBinary(["hook", "nonsense-agent"], stdin: "{}").code, 0)
        XCTAssertEqual(runBinary(["hook"], stdin: "").code, 0)
    }

    func test_C05_hookIsFast() {
        let start = Date()
        runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"PreToolUse","session_id":"f"}"#)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func test_C06_permissionHookDoesNotWaitWhenAnsweringIsOff() {
        let start = Date()
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"PermissionRequest","session_id":"p"}"#)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        XCTAssertEqual(result.output, "")
        XCTAssertNil(pendingEvents().first?.decisionID)
    }

    func test_C07_permissionHookReturnsYourAllowFromThePopover() {
        try! "10".write(to: Paths.answerPermissions, atomically: true, encoding: .utf8)
        let result = runBinary(["hook", "claude"], stdin: #"{"hook_event_name":"PermissionRequest","session_id":"p"}"#) {
            // Play the app: wait for the event, then answer Allow.
            var id: String?
            for _ in 0..<40 where id == nil {
                Thread.sleep(forTimeInterval: 0.1)
                id = self.pendingEvents().first?.decisionID
            }
            try? FileManager.default.createDirectory(at: Paths.decisions, withIntermediateDirectories: true)
            try? "allow".write(to: Paths.decisions.appendingPathComponent(id ?? "missing"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.contains(#""behavior":"allow""#), result.output)
        XCTAssertEqual(pendingEvents().last?.event, "PermissionResolved")
    }

    func test_C08_permissionHookGivesUpAfterTimeoutWithoutAnswer() {
        try! "1".write(to: Paths.answerPermissions, atomically: true, encoding: .utf8)
        let start = Date()
        let result = runBinary(["hook", "codex"], stdin: #"{"hook_event_name":"PermissionRequest","session_id":"p"}"#)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(result.output, "", "no answer means the agent shows its own prompt")
    }

    func test_C09_statusLineRecordsLimitsAndPrintsNothingByItself() {
        let input = #"{"session_id":"s","rate_limits":{"five_hour":{"used_percentage":5,"resets_at":\#(Int(Date().timeIntervalSince1970) + 3600)}}}"#
        let result = runBinary(["statusline"], stdin: input)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(pendingEvents().first?.event, "StatusLine")
    }

    func test_C10_statusLineRunsYourOwnStatusLine() {
        try! "echo my-status".write(to: Paths.statuslinePassthrough, atomically: true, encoding: .utf8)
        let result = runBinary(["statusline"], stdin: #"{"session_id":"s"}"#)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "my-status")
        XCTAssertTrue(pendingEvents().isEmpty, "no rate limits, nothing to record")
    }

    func test_C11_installCommandWorks() {
        TestEnv.write("{}", to: TestEnv.home + "/.claude/settings.json")
        let result = runBinary(["install", "claude"])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        runBinary(["uninstall", "claude"])
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
    }

    func test_C12_popoverAndMainWindowDrawWithoutCrashing() {
        for view in ["popover", "main"] {
            let png = TestEnv.root.appendingPathComponent("\(view).png")
            let result = runBinary(["snapshot", view, png.path])
            XCTAssertEqual(result.code, 0, view)
            let size = (try? FileManager.default.attributesOfItem(atPath: png.path)[.size] as? Int) ?? 0
            XCTAssertGreaterThan(size, 5_000, "\(view) snapshot looks empty")
        }
    }

    // The cards are in the popover by the time its window is up, or it shows blank first. They go when it closes.
    @MainActor func test_C14_popoverHasItsCardsAsSoonAsItOpens() {
        let host = NSHostingView(rootView: PopoverHost().environment(Store(live: false)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 680), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0   // invisible, so running the tests puts nothing on your screen
        window.ignoresMouseEvents = true   // your own clicks go to what's behind it
        window.contentView = host
        func hasCards(_ view: NSView) -> Bool { view is NSScrollView || view.subviews.contains(where: hasCards) }
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(hasCards(host), "nothing is drawn before it opens")
        for _ in 1...2 {
            window.orderFrontRegardless()
            XCTAssertTrue(hasCards(host), "blank when it opens")
            window.orderOut(nil)
            RunLoop.main.run(until: Date() + 0.2)
            XCTAssertFalse(hasCards(host), "still drawn after it closed")
        }
    }

    func test_queueDropsRawPromptsAndToolOutput() throws {
        let prompt = String(repeating: "a", count: 280)
        runBinary(["hook", "claude"], stdin: #"{"session_id":"s","hook_event_name":"UserPromptSubmit","prompt":"\#(prompt)"}"#)
        runBinary(["hook", "claude"], stdin: #"{"session_id":"s","hook_event_name":"PostToolUse","tool_response":"private output"}"#)
        let events = pendingEvents()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.first?.payload["askPreview"]?.string, String(prompt.prefix(200)) + "…")
        XCTAssertNil(events.first?.payload["prompt"])
        XCTAssertNil(events.last?.payload["tool_response"])
    }

    @MainActor func test_C13_codexRequestsItsOwnReviewerAnswersDontNeedYou() {
        let log = TestEnv.home + "/.codex/sessions/rollout.jsonl"
        func setReviewer(_ reviewer: String) {
            TestEnv.write("""
            {"type":"turn_context","payload":{"approval_policy":"on-request","approvals_reviewer":"user"}}
            \(String(repeating: #"{"type":"event_msg","payload":{"type":"token_count"}}"# + "\n", count: 5000))\
            {"type":"turn_context","payload":{"approval_policy":"on-request","approvals_reviewer":"\(reviewer)"}}
            {"type":"response_item","payload":{"type":"function_call","name":"exec_command"}}
            """, to: log)
        }
        func request(_ session: String) {
            runBinary(["hook", "codex"], stdin: #"{"hook_event_name":"PreToolUse","session_id":"\#(session)","cwd":"/w","transcript_path":"\#(log)"}"#)
            runBinary(["hook", "codex"], stdin: #"{"hook_event_name":"PermissionRequest","session_id":"\#(session)","cwd":"/w","transcript_path":"\#(log)","tool_name":"Bash","tool_input":{"command":"node build.js"}}"#)
        }
        setReviewer("auto_review")
        request("auto")
        XCTAssertEqual(pendingEvents().last?.payload["approvals_reviewer"]?.string, "auto_review", "the newest setting, from the end of a long log")
        setReviewer("user")
        request("asks")

        let store = Store(live: false)
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first { $0.id == "auto" }?.status, .working, "Codex's reviewer answers it")
        XCTAssertEqual(store.data.sessions.first { $0.id == "asks" }?.status, .needsYou, "you answer it")
    }
}
