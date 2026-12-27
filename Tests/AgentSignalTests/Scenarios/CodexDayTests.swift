import XCTest
@testable import AgentSignal

/// Days with Codex, step by step: in the terminal, in its app and in the cloud.
@MainActor
final class CodexDayTests: ReplayTestCase {
    // Asked for each time: kept in a `let`, they would be your real folders, read before setUp makes the fake ones.
    var work: String { Paths.home + "/.codex" }
    var second: String { Paths.home + "/.codex-work" }

    /// An event from a chat in the Codex app.
    private func app(_ name: String, _ chat: String, folder: String = "/work/app", tool: String? = nil, input: String? = nil,
                     pid: Int32? = nil, home: String = ".codex") {
        hook(.codex, name, chat, folder: folder, tool: tool, input: input, pid: pid, app: "com.openai.codex", configDir: Paths.home + "/" + home)
    }

    /// The real hook helper, with Codex's session log saying who answers its requests.
    private func realHook(_ name: String, reviewer: String, command: String = "npm test") {
        let log = Paths.home + "/.codex/sessions/2026/12/20/rollout-x1.jsonl"
        let old = (try? String(contentsOfFile: log)) ?? ""
        TestEnv.write(old + #"{"type":"turn_context","payload":{"approval_policy":"on-request","approvals_reviewer":"\#(reviewer)"}}"# + "\n", to: log)
        runBinary(["hook", "codex"], stdin: #"{"hook_event_name":"\#(name)","session_id":"x1","cwd":"/work/app","transcript_path":"\#(log)","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#)
    }

    // MARK: Who answers a request

    // You answer the first request, turn on "Approve for me", then turn it off again, all in one session.
    func test_changingTheReviewerInTheMiddleOfASessionCountsAtOnce() {
        realHook("UserPromptSubmit", reviewer: "user"); tick()
        realHook("PermissionRequest", reviewer: "user", command: "npm install"); tick()
        expect("app: needsYou (Allow Bash: npm install?)")
        realHook("PostToolUse", reviewer: "user"); tick()
        expect("app: working")
        realHook("Stop", reviewer: "user"); tick()
        store.unread = []
        realHook("UserPromptSubmit", reviewer: "auto_review"); tick()
        realHook("PermissionRequest", reviewer: "auto_review", command: "npm run build"); tick()
        expect("app: working")
        XCTAssertEqual(store.unread, [])
        realHook("Stop", reviewer: "auto_review"); tick()
        restart()
        realHook("UserPromptSubmit", reviewer: "user"); tick()
        realHook("PermissionRequest", reviewer: "user", command: "git push"); tick()
        expect("app: needsYou (Allow Bash: git push?)")
    }

    // Codex's own reviewer says no. Codex tries another way, is refused again, gives up, and you hear only about the end.
    func test_aDenialByCodexsOwnReviewerNeverNeedsYou() {
        codex("UserPromptSubmit", ask: "Clean up the disk"); tick()
        codex("PreToolUse"); codex("PermissionRequest", tool: "Bash", input: "rm -rf /tmp/x", more: ["approvals_reviewer": "auto_review"]); tick()
        expect("app: working")
        codex("PreToolUse"); codex("PermissionRequest", tool: "Bash", input: "rm -r /tmp/x", more: ["approvals_reviewer": "auto_review"]); tick()
        expect("app: working")
        XCTAssertEqual(store.unread, [])
        letTimePass(hours: 1); tick()
        expect("app: working")
        codex("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["x1"])
    }

    // You hide a chat that Codex reviews by itself. Its requests don't bring it back, one you must answer does.
    func test_hiddenChatComesBackOnlyForARequestYouAnswer() {
        codex("UserPromptSubmit", ask: "Fix it"); tick()
        store.setHidden(card("x1")!, true)
        codex("PermissionRequest", tool: "Bash", input: "npm test", more: ["approvals_reviewer": "auto_review"]); tick()
        expect()
        codex("PostToolUse"); codex("Stop"); tick()
        expect()
        restart(); tick()
        expect()
        codex("SessionStart", more: ["source": "resume"]); tick()
        expect()
        codex("PermissionRequest", tool: "Bash", input: "git push"); tick()
        expect("app: needsYou (Allow Bash: git push?)")
    }

    // You click Deny on the card. Codex reads the "no" and keeps going with something else, then finishes.
    func test_cardStaysWorkingAfterYouDenyACommandUntilCodexStops() {
        XCTExpectFailure("Known issue 4: Deny shows Finished at once, though the agent goes on")
        codex("UserPromptSubmit", ask: "Deploy"); tick()
        let id = UUID().uuidString
        codex("PermissionRequest", tool: "Bash", input: "npm publish", decision: id); tick()
        expect("app: needsYou (Allow Bash: npm publish?)")
        store.unread = []
        store.answer(card("x1")!, allow: false)
        codex("PermissionResolved", decision: id); tick()
        expect("app: working", because: "Codex is told no and carries on; it isn't finished")
        codex("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["x1"], "you hear when it is really done")
    }

    // MARK: Helpers inside one session

    // One helper asks you something while another keeps running commands in the same session.
    func test_anotherHelpersCommandDoesNotAnswerTheQuestion() {
        XCTExpectFailure("Known issue 1: A helper agent's step clears another helper's waiting question")
        codex("UserPromptSubmit", ask: "Review everything"); tick()
        codex("PermissionRequest", tool: "Bash", input: "git push", more: ["agent_id": "helper-1"]); tick()
        expect("app: needsYou (Allow Bash: git push?)")
        codex("PreToolUse", more: ["agent_id": "helper-2"]); codex("PostToolUse", more: ["agent_id": "helper-2"]); tick()
        expect("app: needsYou (Allow Bash: git push?)", because: "nobody answered helper 1")
        codex("PostToolUse", more: ["agent_id": "helper-1"]); tick()
        expect("app: working")
        codex("Stop"); tick()
        expect("app: finished")
    }

    // Two helpers ask at the same time. You allow one on the card; the other one still waits.
    func test_allowingOneHelperStillShowsTheOtherOnesQuestion() {
        XCTExpectFailure("Known issue 2: When two requests wait, answering one hides the other")
        codex("UserPromptSubmit", ask: "Review everything"); tick()
        codex("PermissionRequest", tool: "Bash", input: "npm install", decision: UUID().uuidString, more: ["agent_id": "helper-1"]); tick()
        codex("PermissionRequest", tool: "Bash", input: "git push", decision: UUID().uuidString, more: ["agent_id": "helper-2"]); tick()
        expect("app: needsYou (Allow Bash: git push?)")
        store.answer(card("x1")!, allow: true); tick()
        expect("app: needsYou (Allow Bash: npm install?)", because: "helper 1 still waits for an answer")
    }

    // Codex answers you while a helper it started is still busy. The helper ends without a Stop of its own.
    func test_aHelpersLastCommandDoesNotLeaveAFinishedChatWorking() {
        XCTExpectFailure("Known issue 59: Events that arrive out of order leave a finished card Working")
        codex("UserPromptSubmit", ask: "Start a helper and tell me"); tick()
        codex("PreToolUse", more: ["agent_id": "helper-1"]); tick()
        codex("Stop"); tick()
        expect("app: finished")
        codex("PostToolUse", more: ["agent_id": "helper-1"]); tick()
        letTimePass(hours: 2); tick()
        expect("app: finished")
        restart(); tick()
        expect("app: finished")
    }

    // A helper with its own id gets a card before Codex's list says what it is. It goes, and stays gone.
    func test_aHelperRecognisedLaterDisappearsAndStaysAway() {
        app("UserPromptSubmit", "main"); app("PreToolUse", "helper"); tick()
        expect("app: working", "app: working")
        codexChat("main", title: "Fix the login"); codexChat("helper", title: "Look at the tests", source: #"{"subagent":"review"}"#); tick()
        expect("Fix the login: working")
        app("PermissionRequest", "helper", tool: "Bash", input: "ls"); tick()
        expect("Fix the login: working")
        restart(); tick()
        app("UserPromptSubmit", "helper"); app("Stop", "helper"); tick()
        expect("Fix the login: working")
        app("Stop", "main"); tick()
        expect("Fix the login: finished")
        XCTAssertFalse(store.unread.contains("helper"))
    }

    // MARK: Interrupt

    // You press Esc on a question, ask something else, press Esc again, then quit.
    func test_interruptClearsTheQuestionAndQuittingStopsTheCard() {
        let codexProcess = process()
        codex("UserPromptSubmit", ask: "Fix it", pid: codexProcess.processIdentifier); tick()
        codex("PermissionRequest", tool: "Bash", input: "npm test", pid: codexProcess.processIdentifier); tick()
        store.unread = []
        codex("Interrupt", pid: codexProcess.processIdentifier); tick()
        expect("app: finished")
        XCTAssertEqual(store.sessions(status: .needsYou).count, 0)
        XCTAssertEqual(store.unread, [], "you were there")
        codex("UserPromptSubmit", ask: "Try yarn", pid: codexProcess.processIdentifier); tick()
        expect("app: working")
        XCTAssertEqual(card("x1")?.lastAsk, "Try yarn")
        codex("Interrupt", pid: codexProcess.processIdentifier); tick()
        codexProcess.terminate(); codexProcess.waitUntilExit(); tick()
        expect("app: stopped")
        restart(); tick()
        expect("app: stopped")
    }

    // MARK: Titles and projects that come later

    // The chat starts as its folder. Codex names it and puts it in a project; you rename it; Codex must not undo that.
    func test_titleAndProjectComeLaterAndYourNameStays() {
        app("UserPromptSubmit", "c"); tick()
        expect("app: working"); XCTAssertEqual(project(of: "c"), "app")
        codexChat("c", title: "Fix the login", project: "Website"); tick()
        expect("Fix the login: working"); XCTAssertEqual(project(of: "c"), "Website")
        var mine = card("c")!; mine.title = "Login"; store.update(mine)
        codexChat("c", title: "Repair sign-in", project: "Website"); app("Stop", "c"); tick()
        expect("Login: finished")
        restart(); app("UserPromptSubmit", "c"); tick()
        expect("Login: working"); XCTAssertEqual(project(of: "c"), "Website")
    }

    // A chat you started in your home folder gets Codex's name for it, like any other chat.
    func test_chatInTheHomeFolderGetsItsTitle() {
        XCTExpectFailure("Known issue 43: Renaming or moving a chat in the Codex app doesn't reach its card")
        app("SessionStart", "c", folder: Paths.home); app("UserPromptSubmit", "c", folder: Paths.home); tick()
        expect("Home folder: working")
        codexChat("c", title: "Clean my downloads"); tick()
        expect("Clean my downloads: working")
        app("Stop", "c", folder: Paths.home); tick()
        restart(); tick()
        expect("Clean my downloads: finished")
    }

    // Codex first calls a chat by your request, then you give it a name in the Codex app.
    func test_renamingAChatInCodexRenamesItsCard() {
        XCTExpectFailure("Known issue 43: Renaming or moving a chat in the Codex app doesn't reach its card")
        app("UserPromptSubmit", "c"); codexChat("c", title: "can you look at the login thing"); tick()
        expect("can you look at the login thing: working")
        sql(work + "/state_5.sqlite", "UPDATE threads SET name = 'Login fix' WHERE id = 'c'"); tick()
        app("Stop", "c"); tick()
        expect("Login fix: finished")
        restart(); tick()
        expect("Login fix: finished")
    }

    // You name a card after its folder on purpose. The agent's next event must not put its own title back.
    func test_aCardYouNamedAfterItsFolderKeepsThatName() {
        XCTExpectFailure("Known issue 62: A name you type is overwritten by the agent's next event")
        app("UserPromptSubmit", "c"); codexChat("c", title: "Fix the login"); tick()
        expect("Fix the login: working")
        var mine = card("c")!; mine.title = "app"; store.update(mine); tick()
        expect("app: working")
        restart(); tick()
        expect("app: working")
        app("Stop", "c"); tick()
        expect("app: finished")
    }

    // A loose chat goes under "Codex chats". Later you give it a project in the Codex app.
    func test_looseChatFollowsWhenCodexPutsItInAProject() {
        XCTExpectFailure("Known issue 43: Renaming or moving a chat in the Codex app doesn't reach its card")
        let folder = Paths.home + "/Documents/Codex/2026-12-20/plan-the-trip"
        app("UserPromptSubmit", "c", folder: folder); codexChat("c", title: "Plan the trip"); tick()
        expect("Plan the trip: working"); XCTAssertEqual(project(of: "c"), "Codex chats")
        app("Stop", "c", folder: folder); tick()
        codexChat("c", title: "Plan the trip", project: "Holidays"); tick()
        XCTAssertEqual(project(of: "c"), "Holidays")
        restart(); tick()
        XCTAssertEqual(project(of: "c"), "Holidays")
    }

    // A chat moves from one Codex project to another in the Codex app. You never touched its card here.
    func test_chatMovedBetweenCodexProjectsMovesHereToo() {
        XCTExpectFailure("Known issue 43: Renaming or moving a chat in the Codex app doesn't reach its card")
        app("UserPromptSubmit", "c"); codexChat("c", title: "Fix the login", project: "Website"); tick()
        XCTAssertEqual(project(of: "c"), "Website")
        app("Stop", "c"); tick()
        codexChat("c", title: "Fix the login", project: "Mobile"); tick()
        XCTAssertEqual(project(of: "c"), "Mobile")
        app("UserPromptSubmit", "c"); tick()
        XCTAssertEqual(project(of: "c"), "Mobile")
    }

    // Claude and Codex work in one folder. You drag the Codex chat to the folder's own project.
    func test_aChatYouMovedToTheFoldersProjectStaysThere() {
        XCTExpectFailure("Known issue 42: A card you moved to another project jumps back")
        claude("UserPromptSubmit", ask: "Hi"); claude("Stop"); tick()
        XCTAssertEqual(project(of: "s1"), "app")
        codexChat("c", title: "Fix the login", project: "Website"); app("UserPromptSubmit", "c"); tick()
        XCTAssertEqual(project(of: "c"), "Website")
        var mine = card("c")!; mine.projectID = card("s1")!.projectID; store.update(mine)
        XCTAssertEqual(project(of: "c"), "app")
        tick()
        XCTAssertEqual(project(of: "c"), "app", "you put it there")
        restart(); tick()
        XCTAssertEqual(project(of: "c"), "app")
    }

    // Loose chats from different days share one project. You rename it, hide it, and start another loose chat.
    func test_looseChatsKeepSharingTheProjectYouRenamed() {
        let folder = Paths.home + "/Documents/Codex/2026-12-2"
        app("UserPromptSubmit", "a", folder: folder + "0/one"); app("Stop", "a", folder: folder + "0/one"); tick()
        var p = store.project(card("a")!.projectID)!; p.name = "Small talk"; store.update(p)
        restart()
        app("UserPromptSubmit", "b", folder: folder + "1/two"); tick()
        XCTAssertEqual(store.data.projects.map(\.name), ["Small talk"])
        store.setHidden(store.data.projects[0], true)
        app("Stop", "b", folder: folder + "1/two"); tick()
        expect()
        app("UserPromptSubmit", "c", folder: folder + "2/three"); tick()
        XCTAssertEqual(store.data.projects.map(\.name), ["Small talk"])
        expect("one: finished", "three: working", "two: finished")
    }

    // MARK: Deleted chats, and Codex's list changing

    // You delete a finished chat in the Codex app, then quit it. Later you look for the card and click Show again.
    func test_deletedChatGoesButACardYouBringBackStays() {
        XCTExpectFailure("Known issue 60: Codex chats disappear when Codex's list can't be read, or when you show a deleted one")
        let codexApp = process()
        app("UserPromptSubmit", "c", pid: codexApp.processIdentifier); codexChat("c", title: "Old idea"); codexChat("d", title: "Other"); tick()
        app("Stop", "c", pid: codexApp.processIdentifier); tick()
        expect("Old idea: finished")
        sql(work + "/state_5.sqlite", "DELETE FROM threads WHERE id = 'c'"); tick()
        codexApp.terminate(); codexApp.waitUntilExit(); tick()
        expect()
        restart(); tick()
        expect()
        store.setHidden(card("c")!, false)
        expect("Old idea: stopped")
        tick()
        expect("Old idea: stopped", because: "you brought it back")
    }

    // Codex updates itself and starts a new list of chats that this version can't read. Nothing was deleted.
    func test_anUnreadableCodexListDoesNotHideYourStoppedChats() {
        XCTExpectFailure("Known issue 60: Codex chats disappear when Codex's list can't be read, or when you show a deleted one")
        app("UserPromptSubmit", "c"); codexChat("c", title: "Fix the login"); tick()
        app("Stop", "c"); app("SessionEnd", "c"); tick()
        expect("Fix the login: stopped")
        sql(work + "/state_6.sqlite", "CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT)")
        sql(work + "/state_6.sqlite", "INSERT INTO threads VALUES ('c', 'Fix the login')"); tick()
        expect("Fix the login: stopped", because: "the chat still exists, only its list looks different")
        restart(); tick()
        expect("Fix the login: stopped")
    }

    // MARK: Yesterday's chat, and putting cards away

    // You finish at night and quit. In the morning you resume the chat in another terminal and carry on.
    func test_resumingYesterdaysChatUsesTheSameCard() {
        let evening = process()
        codex("SessionStart", pid: evening.processIdentifier, more: ["source": "startup"])
        codex("UserPromptSubmit", ask: "Part one", pid: evening.processIdentifier); tick()
        codex("Stop", pid: evening.processIdentifier); codexChat("x1", title: "Big refactor", source: "cli"); tick()
        evening.terminate(); evening.waitUntilExit(); tick()
        expect("Big refactor: stopped")
        letTimePass(hours: 14); restart()
        store.hideStopped()
        expect()
        let morning = process()
        codex("SessionStart", pid: morning.processIdentifier, more: ["source": "resume"]); tick()
        expect()
        codex("UserPromptSubmit", ask: "Part two", pid: morning.processIdentifier); tick()
        expect("Big refactor: working")
        XCTAssertEqual(card("x1")?.lastAsk, "Part two")
        codex("Stop", pid: morning.processIdentifier); tick()
        expect("Big refactor: finished")
        XCTAssertEqual(store.data.sessions.count, 1)
    }

    // You remove a chat in the middle of its turn. The rest of the turn doesn't bring it back; your next request does.
    func test_removedInTheMiddleOfATurnStaysAwayUntilYouAskAgain() {
        codexChat("x1", title: "Fix the login", project: "Website", source: "cli")
        codex("UserPromptSubmit", ask: "Fix it"); tick()
        store.remove(card("x1")!); tick()
        codex("PreToolUse"); codex("PermissionRequest", tool: "Bash", input: "ls", more: ["approvals_reviewer": "auto_review"]); codex("PostToolUse"); tick()
        expect()
        codex("Stop"); restart(); tick()
        expect()
        codex("SessionStart", more: ["source": "resume"]); tick()
        expect()
        codex("UserPromptSubmit", ask: "Now the tests"); tick()
        expect("Fix the login: working")
        XCTAssertEqual(project(of: "x1"), "Website")
        XCTAssertEqual(store.data.projects.filter { $0.name == "Website" }.count, 1)
    }

    // You remove the whole project while one of its chats works, then go on with only one of its two chats.
    func test_removedProjectComesBackWithOnlyTheChatYouUseAgain() {
        codexChat("a", title: "Login", project: "Website"); codexChat("b", title: "Search", project: "Website")
        app("UserPromptSubmit", "a"); app("UserPromptSubmit", "b"); app("Stop", "b"); tick()
        expect("Login: working", "Search: finished")
        store.remove(store.project(card("a")!.projectID)!)
        app("PostToolUse", "a"); app("Stop", "a"); tick()
        expect(); XCTAssertEqual(store.data.projects.count, 0)
        restart(); app("UserPromptSubmit", "b"); tick()
        expect("Search: working"); XCTAssertEqual(project(of: "b"), "Website")
        app("SessionEnd", "a"); tick()
        expect("Search: working")
    }

    // MARK: Two CODEX_HOME folders

    // The same login is used in ~/.codex and ~/.codex-work. A chat in the second one gets its title a bit later.
    func test_chatInASecondCodexFolderGetsItsTitleAndStaysOnTheList() {
        XCTExpectFailure("Known issue 40: Chats from a second Codex folder lose their title, their card or Resume")
        for home in [".codex", ".codex-work"] { codexLogin("me@example.com", plan: "pro", home: home) }
        codexChat("other", title: "Something else")
        codexLog("a", plan: "pro", used: 10); tick()
        app("UserPromptSubmit", "w", home: ".codex-work"); tick()
        expect("app: working")
        codexChat("w", title: "Work chat", project: "Acme", home: ".codex-work"); tick()
        expect("Work chat: working"); XCTAssertEqual(project(of: "w"), "Acme")
        app("Stop", "w", home: ".codex-work"); app("SessionEnd", "w", home: ".codex-work"); tick()
        expect("Work chat: stopped")
        restart(); tick()
        expect("Work chat: stopped")
    }

    // MARK: Cloud tasks

    // A cloud task ends, you mark it done here, open it later, then ask it for more on the web.
    func test_cloudTaskYouMarkedFinishedNeedsYouAgainAfterANewTurn() {
        func list(_ status: SessionStatus) { store.syncCloud([cloud("t", status, title: "Add dark mode")], agent: .codex, home: work); tick() }
        list(.working); list(.needsYou)
        expect("Add dark mode: needsYou")
        store.setStatus(card("t")!, .finished)
        list(.needsYou); restart(); list(.needsYou)
        expect("Add dark mode: finished")
        list(.finished)
        expect("Add dark mode: finished")
        list(.working)
        expect("Add dark mode: working")
        list(.needsYou)
        expect("Add dark mode: needsYou")
        store.syncCloud([], agent: .codex, home: work)
        expect("Add dark mode: stopped")
    }

    // A terminal session, an app chat and a cloud task in one repo: one project, three cards, each with its own status.
    func test_terminalAppAndCloudOfOneRepoDoNotMixUp() {
        codex("UserPromptSubmit", folder: "/work/web", ask: "Fix it", more: ["git_root": "/work/web", "git_repo": "acme/web"])
        app("UserPromptSubmit", "c", folder: "/work/web/docs"); codexChat("c", title: "Docs")
        store.syncCloud([cloud("t", .working, title: "Cloud job")], agent: .codex, home: work); tick()
        expect("web: working", "Docs: working", "Cloud job: working")
        XCTAssertEqual(store.data.projects.map(\.name), ["web"])
        codex("PermissionRequest", folder: "/work/web", tool: "Bash", input: "ls"); app("Stop", "c", folder: "/work/web/docs"); tick()
        expect("web: needsYou (Allow Bash: ls?)", "Docs: finished", "Cloud job: working")
        store.setHidden(card("t")!, true); restart()
        store.syncCloud([cloud("t", .finished, title: "Cloud job")], agent: .codex, home: work); tick()
        expect("web: needsYou (Allow Bash: ls?)", "Docs: finished")
        codex("Interrupt", folder: "/work/web"); app("SessionEnd", "c", folder: "/work/web/docs"); tick()
        expect("web: finished", "Docs: stopped")
    }

    // You press Esc in the middle of a turn. That is not news: you did it yourself.
    func test_interruptingATurnYourselfGivesNoFinishedAlert() {
        XCTExpectFailure("Known issue 79: Pressing Esc in Codex gives a Finished alert")
        codex("SessionStart", more: ["source": "startup"]); tick()
        codex("UserPromptSubmit", ask: "Rewrite the parser"); tick()
        codex("PreToolUse"); tick()
        codex("Interrupt"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, [], "no 'Finished, ready for review' for a turn you cut off")
    }
}
