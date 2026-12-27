import XCTest
@testable import AgentSignal

@MainActor
final class ScenarioTests: ReplayTestCase {
    func test_kit() {
        claude("UserPromptSubmit", ask: "Fix it"); tick(); expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "npm test"); tick(); expect("app: needsYou (Allow Bash: npm test?)")
        restart(); expect("app: needsYou (Allow Bash: npm test?)")
        claude("Stop"); tick(); expect("app: finished"); XCTAssertEqual(store.unread, ["s1"])
        letTimePass(hours: 50); claude("SessionEnd"); tick(); expect("app: stopped")
        opencode([("o1", "/work/oc", true, 1)]); claudeApp("c1", title: "Tidy", folder: "/work/t"); tick()
        expect("Tidy: working", "app: stopped", "o1: working")
        codexLogin("me@x.com", plan: "pro"); let log = codexLog("a", plan: "pro", used: 90)
        codexChat("x1", title: "Chat", project: "Site")
        codex("UserPromptSubmit", more: ["transcript_path": log]); tick()
        XCTAssertEqual(project(of: "x1"), "Site"); XCTAssertEqual(store.attention.count, 1)
        store.syncCloud([cloud("cse_1", .working)], agent: .claude, home: "/c"); XCTAssertNotNil(card("cse_1"))
        let p = process(); claude("UserPromptSubmit", "s9", pid: p.processIdentifier); tick(); XCTAssertEqual(card("s9")?.status, .working)
        p.terminate(); p.waitUntilExit(); tick(); XCTAssertEqual(card("s9")?.status, .stopped)
        claude("UserPromptSubmit", "s8", pid: getpid()); tick(); claudeSays("idle", "s8"); tick(); XCTAssertEqual(card("s8")?.status, .finished)
    }
}
