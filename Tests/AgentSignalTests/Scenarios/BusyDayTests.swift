import XCTest
import SQLite3
@testable import AgentSignal

/// Long stories for a busy day: several agents at once, clicks in between, restarts and hours passing.
/// Each step checks the cards.
@MainActor
final class BusyDayTests: ReplayTestCase {

    // A whole day: four agents in five folders. Hide, answer, rename, reorder, remove, restart and hours in between.
    func test_BusyDay01_aBusyDayKeepsEveryCardRightAtEveryStep() {
        let allow = "6F1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"
        let ask = "7A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4E"
        claude("UserPromptSubmit", "s1", folder: "/work/app", ask: "Fix the login bug"); tick()
        expect("app: working")
        claude("UserPromptSubmit", "s3", folder: "/work/api", ask: "Add retries"); tick()
        expect("api: working", "app: working")
        codex("SessionStart", "x1", folder: "/work/web"); tick()
        expect("api: working", "app: working", "web: starting")
        codex("UserPromptSubmit", "x1", folder: "/work/web", ask: "Migrate the schema"); tick()
        expect("api: working", "app: working", "web: working")
        opencode([(id: "o1", folder: "/work/infra", busy: true, minutesAgo: 0)]); tick()
        expect("api: working", "app: working", "o1: working", "web: working")
        hook(.agy, "PreInvocation", "a1", folder: "/work/docs", ask: "Write the README", configDir: Paths.home + "/.agy"); tick()
        expect("api: working", "app: working", "docs: working", "o1: working", "web: working")
        claude("PreToolUse", "s1", folder: "/work/app", tool: "Bash", input: "ls"); tick()
        expect("api: working", "app: working", "docs: working", "o1: working", "web: working")
        claude("PermissionRequest", "s1", folder: "/work/app", tool: "Bash", input: "npm test", decision: allow); tick()
        expect("api: working", "app: needsYou (Allow Bash: npm test?)", "docs: working", "o1: working", "web: working")
        store.setHidden(card("s3")!, true); tick()
        expect("app: needsYou (Allow Bash: npm test?)", "docs: working", "o1: working", "web: working")
        restart()
        expect("app: needsYou (Allow Bash: npm test?)", "docs: working", "o1: working", "web: working")
        store.answer(card("s1")!, allow: true); tick()
        expect("app: working", "docs: working", "o1: working", "web: working")
        codex("PermissionRequest", "x1", folder: "/work/web", tool: "shell", input: "rm -rf build", decision: ask); tick()
        expect("app: working", "docs: working", "o1: working", "web: needsYou (Allow shell: rm -rf build?)")
        var renamed = card("x1")!
        renamed.title = "Schema"
        store.update(renamed); tick()
        expect("app: working", "docs: working", "o1: working", "Schema: needsYou (Allow shell: rm -rf build?)")
        letTimePass(hours: 2); tick()
        expect("app: working", "docs: working", "o1: working", "Schema: needsYou (Allow shell: rm -rf build?)")
        codex("Stop", "x1", folder: "/work/web"); tick()
        expect("app: working", "docs: working", "o1: working", "Schema: finished")
        claude("Stop", "s3", folder: "/work/api"); tick()
        restart()
        expect("app: working", "docs: working", "o1: working", "Schema: finished")
        claude("UserPromptSubmit", "s3", folder: "/work/api", ask: "Also add timeouts"); tick()
        expect("api: working", "app: working", "docs: working", "o1: working", "Schema: finished")
        let apiID = store.data.projects.first { $0.name == "api" }!.id
        let webID = store.data.projects.first { $0.name == "web" }!.id
        store.moveProject(webID, before: apiID)
        XCTAssertEqual(store.orderedProjects.map(\.name), ["web", "api", "app", "docs", "infra"])
        claude("SessionStart", "s9", folder: "/work/zeta"); tick()
        XCTAssertEqual(store.orderedProjects.map(\.name), ["web", "api", "app", "docs", "infra", "zeta"])
        restart()
        XCTAssertEqual(store.orderedProjects.map(\.name), ["web", "api", "app", "docs", "infra", "zeta"])
        letTimePass(hours: 2); restart(); tick()
        expect("api: working", "app: working", "docs: working", "o1: working", "Schema: finished", "zeta: starting")
        store.remove(card("a1")!); tick()
        expect("api: working", "app: working", "o1: working", "Schema: finished", "zeta: starting")
        hook(.agy, "PostInvocation", "a1", folder: "/work/docs", configDir: Paths.home + "/.agy"); tick()
        expect("api: working", "app: working", "o1: working", "Schema: finished", "zeta: starting")
        hook(.agy, "Stop", "a1", folder: "/work/docs", configDir: Paths.home + "/.agy"); tick()
        expect("api: working", "app: working", "o1: working", "Schema: finished", "zeta: starting")
        hook(.agy, "PreInvocation", "a1", folder: "/work/docs", ask: "Now the changelog", configDir: Paths.home + "/.agy"); tick()
        expect("api: working", "app: working", "docs: working", "o1: working", "Schema: finished", "zeta: starting")
        opencode([(id: "o1", folder: "/work/infra", busy: false, minutesAgo: 0)]); tick()
        expect("api: working", "app: working", "docs: working", "o1: finished", "Schema: finished", "zeta: starting")
        restart()
        expect("api: working", "app: working", "docs: working", "o1: finished", "Schema: finished", "zeta: starting")
        store.remove(store.data.projects.first { $0.name == "app" }!); tick()
        expect("api: working", "docs: working", "o1: finished", "Schema: finished", "zeta: starting")
        claude("Stop", "s1", folder: "/work/app"); tick()
        restart(); tick()
        expect("api: working", "docs: working", "o1: finished", "Schema: finished", "zeta: starting")
    }

    // Claude asks, you allow it in the terminal, and the tool then runs for ten minutes.
    func test_BusyDay02_allowedInTheTerminalAndStillRunningDoesNotStillNeedYou() {
        XCTExpectFailure("Known issue 31: An allowed command still says Needs you until it ends")
        let allow = "6F1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"
        claude("PreToolUse", "s1", folder: "/work/app", tool: "Bash", input: "npm run build", pid: getpid()); tick()
        expect("app: working")
        claude("PermissionRequest", "s1", folder: "/work/app", tool: "Bash", input: "npm run build", pid: getpid(), decision: allow); tick()
        expect("app: needsYou (Allow Bash: npm run build?)")
        // You press allow in the terminal. Claude Code sends no hook for that; its status file says busy again.
        claudeSays("busy", "s1", pid: getpid()); tick()
        expect("app: working")
        claude("PostToolUse", "s1", folder: "/work/app", tool: "Bash", input: "npm run build", pid: getpid()); tick()
        expect("app: working")
        claude("Stop", "s1", folder: "/work/app", pid: getpid()); tick()
        expect("app: finished")
    }

    // You rename a card from its menu, which was opened before the agent asked for permission.
    func test_BusyDay03_renameFromAnOpenMenuDoesNotRevertTheQuestion() {
        XCTExpectFailure("Known issue 6: Renaming a card or saving an account puts its old status and numbers back")
        let allow = "6F1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"
        claude("UserPromptSubmit", "s1", folder: "/work/app", ask: "Fix login"); tick()
        expect("app: working")
        let open = card("s1")!
        claude("PermissionRequest", "s1", folder: "/work/app", tool: "Bash", input: "npm test", decision: allow); tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        var renamed = open
        renamed.title = "Login fix"
        store.update(renamed); tick()
        expect("Login fix: needsYou (Allow Bash: npm test?)")
    }

    // Codex: its own reviewer answers some requests, you answer one in the app, you stop it with Esc, then close it.
    func test_BusyDay04_codexReviewerAnswersAndYourApprovalAndAnInterrupt() {
        let first = "6F1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"
        let second = "7A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4E"
        codex("SessionStart", "x1", folder: "/work/web"); tick()
        expect("web: starting")
        codex("UserPromptSubmit", "x1", folder: "/work/web", ask: "Run the tests"); tick()
        expect("web: working")
        codex("PermissionRequest", "x1", folder: "/work/web", tool: "shell", input: "ls", decision: first,
              more: ["approvals_reviewer": "auto_review"]); tick()
        expect("web: working")
        codex("PermissionRequest", "x1", folder: "/work/web", tool: "shell", input: "swift test", decision: second); tick()
        expect("web: needsYou (Allow shell: swift test?)")
        store.answer(card("x1")!, allow: true); tick()
        expect("web: working")
        codex("PostToolUse", "x1", folder: "/work/web", tool: "shell", input: "swift test"); tick()
        expect("web: working")
        codex("Interrupt", "x1", folder: "/work/web"); tick()
        expect("web: finished")
        codex("SessionEnd", "x1", folder: "/work/web"); tick()
        expect("web: stopped")
        restart()
        expect("web: stopped")
    }

    // A week of queued events (40 sessions, four events each) read in one go: one card per session, no duplicates.
    func test_BusyDay05_aWeekOfQueuedEventsEndsWithOneCardPerSession() {
        for i in 0..<40 {
            let folder = "/work/p\(i % 5)"
            claude("SessionStart", "q\(i)", folder: folder, minutesAgo: 10080)
            claude("UserPromptSubmit", "q\(i)", folder: folder, ask: "Task \(i)", minutesAgo: 10079)
            claude("PreToolUse", "q\(i)", folder: folder, tool: "Bash", input: "ls", minutesAgo: 10078)
            claude("Stop", "q\(i)", folder: folder, minutesAgo: 10077)
        }
        tick()
        XCTAssertEqual(store.data.sessions.count, 40)
        XCTAssertEqual(Set(store.data.sessions.map(\.id)).count, 40)
        XCTAssertEqual(cards, (0..<40).map { "p\($0 % 5): finished" }.sorted())
    }

    // A Claude app card you removed comes back neither after restarts and days nor when the app updates its record.
    func test_BusyDay06_aRemovedClaudeAppCardStaysGoneAfterRestartsAndDays() {
        claudeApp("c1", title: "Refactor auth", folder: "/work/app"); tick()
        XCTAssertEqual(store.sessions.count, 1)
        store.remove(store.data.sessions[0]); tick()
        XCTAssertEqual(store.sessions.count, 0)
        restart(); tick()
        letTimePass(hours: 30); restart(); tick()
        XCTAssertEqual(store.sessions.count, 0)
        claudeApp("c1", title: "Refactor auth", folder: "/work/app", minutesAgo: 1); tick()
        XCTAssertEqual(store.sessions.count, 0)
    }

    // A session opened and closed without asking anything goes to Hidden, and comes back when you show it.
    func test_BusyDay07_openedAndClosedWithoutAskingIsHiddenAndComesBackWhenShown() {
        claude("SessionStart", "q1", folder: "/work/tmp"); tick()
        claude("SessionEnd", "q1", folder: "/work/tmp"); tick()
        expect()
        store.setHidden(card("q1")!, false); tick()
        expect("tmp: stopped")
        restart()
        expect("tmp: stopped")
        claude("SessionStart", "q1", folder: "/work/tmp", more: ["source": "resume"]); tick()
        expect("tmp: starting")
    }

    // A snoozed question stays snoozed across restarts and hours; the card is still listed.
    func test_BusyDay08_snoozedQuestionStaysSnoozedAcrossRestartsAndHours() {
        let allow = "6F1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"
        claude("PermissionRequest", "s1", folder: "/work/app", tool: "Bash", input: "make", decision: allow); tick()
        expect("app: needsYou (Allow Bash: make?)")
        store.snooze(Store.snoozeKey(card("s1")!), until: Date() + 10 * 3600); tick()
        XCTAssertEqual(store.menuBarCount(), store.attention.count)
        restart()
        letTimePass(hours: 2)
        restart(); tick()
        XCTAssertEqual(store.menuBarCount(), store.attention.count)
        expect("app: needsYou (Allow Bash: make?)")
    }

    // A question that waits three days is still true: it still needs you and still counts in the menu bar.
    func test_BusyDay09_aQuestionThatWaitsThreeDaysStillNeedsYouAndCounts() {
        let allow = "6F1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"
        claude("PermissionRequest", "s1", folder: "/work/app", tool: "Bash", input: "make", decision: allow); tick()
        letTimePass(hours: 72)
        restart(); tick()
        expect("app: needsYou (Allow Bash: make?)")
        XCTAssertEqual(store.menuBarCount(), store.attention.count + 1)
    }

    // A card you renamed keeps its name when the Claude app later sends its own title for the same session.
    func test_BusyDay10_aRenamedClaudeAppCardKeepsItsNameWhenTheAppRenamesIt() {
        claudeApp("c1", title: "Auth fix", folder: "/work/app"); tick()
        var renamed = store.sessions[0]
        renamed.title = "My login"
        store.update(renamed); tick()
        claudeApp("c1", title: "Something else", folder: "/work/app", minutesAgo: 1); tick()
        restart(); tick()
        XCTAssertEqual(card("c1")?.title, "My login")
    }

    // Codex helper threads (sub-agents) get no card; the main chat keeps its title and the Codex app's project.
    func test_BusyDay11_codexHelperThreadsGetNoCardAndTheMainChatKeepsItsTitleAndProject() {
        codexChat("h1", title: "Check", source: "subagent")
        codexChat("m1", title: "Migrate the schema", project: "Shop")
        codex("UserPromptSubmit", "h1", folder: "/work/web", ask: "Check the file"); tick()
        expect()
        codex("UserPromptSubmit", "m1", folder: "/work/web", ask: "Migrate"); tick()
        expect("Migrate the schema: working")
        XCTAssertEqual(project(of: "m1"), "Shop")
        restart()
        expect("Migrate the schema: working")
        XCTAssertEqual(project(of: "m1"), "Shop")
    }
}
