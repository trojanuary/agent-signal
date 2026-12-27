import JavaScriptCore
import SQLite3
import XCTest
@testable import AgentSignal

/// A day with opencode, seen both through its database and through the plugin's events.
@MainActor final class OpenCodeDayTests: ReplayTestCase {

    /// One row of opencode's database, written or rewritten. Times are minutes ago; idle nil = never went idle.
    private func row(_ id: String, updated: Double = 0, idle: Double? = nil, title: String = "app", folder: String = "/work/app",
                     parent: String? = nil, archived: Bool = false) {
        try? FileManager.default.createDirectory(atPath: OpenCode.configDir, withIntermediateDirectories: true)
        sql(OpenCode.database, "CREATE TABLE IF NOT EXISTS session_v2 (id TEXT PRIMARY KEY, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER, time_idle INTEGER, time_archived INTEGER)")
        let now = Date().timeIntervalSince1970
        func ms(_ minutes: Double) -> Int64 { Int64((now - minutes * 60) * 1000) }
        sql(OpenCode.database, "INSERT OR REPLACE INTO session_v2 VALUES ('\(id)', \(parent.map { "'\($0)'" } ?? "NULL"), '\(folder)', '\(title)', \(ms(updated + 1)), \(ms(updated)), \(idle.map { String(ms($0)) } ?? "NULL"), \(archived ? String(ms(updated)) : "NULL"))")
    }

    /// One event from the opencode plugin. It has no request text, and every step of a turn says "busy" (UserPromptSubmit).
    private func oc(_ name: String, _ id: String = "o1", tool: String? = nil, pid: Int32? = getpid(), minutesAgo: Double = 0) {
        hook(.opencode, name, id, folder: "/work/app", tool: tool, minutesAgo: minutesAgo, pid: pid, terminal: "Apple_Terminal",
             configDir: OpenCode.configDir)
    }

    /// The app running for a while: how many times did it alert?
    private func alerts(over ticks: Int) -> Int {
        var count = 0
        for _ in 0..<ticks { store.unread = []; tick(); count += store.unread.count }
        return count
    }

    // MARK: Ordinary days

    // Two turns with an allowed permission, a long lunch, then used again: one card, true status, one alert per turn.
    func test_aDayOfTurnsKeepsOneCardWithTrueStatus() {
        row("o1"); oc("SessionStart"); oc("UserPromptSubmit"); tick(); expect("app: working")
        oc("PermissionRequest", tool: "bash"); tick(); expect("app: needsYou (Allow bash?)")
        XCTAssertTrue(store.unread.contains("o1"))
        XCTAssertEqual(alerts(over: 3), 0); expect("app: needsYou (Allow bash?)")
        oc("PostToolUse"); tick(); expect("app: working")
        store.unread = []; row("o1", idle: 0); oc("Stop"); oc("Stop"); tick(); expect("app: finished")
        XCTAssertTrue(store.unread.contains("o1"))
        XCTAssertEqual(alerts(over: 3), 0)
        row("o1", updated: 180, idle: 180); tick(); expect("app: stopped")
        XCTAssertEqual(alerts(over: 2), 0)
        restart(); tick(); expect("app: stopped")
        row("o1"); oc("UserPromptSubmit"); tick(); expect("app: working")
        row("o1", idle: 0); oc("Stop"); tick(); expect("app: finished")
    }

    // You reject a command and the agent wraps up: no "Needs you" is left behind.
    func test_rejectedPermissionDoesNotLeaveNeedsYou() {
        row("o1"); oc("UserPromptSubmit"); tick()
        oc("PermissionRequest", tool: "bash"); tick(); expect("app: needsYou (Allow bash?)")
        oc("PostToolUse"); tick(); expect("app: working")
        row("o1", idle: 0); oc("Stop"); tick(); expect("app: finished")
        restart(); tick(); expect("app: finished")
    }

    // AgentSignal was closed while opencode asked: on reopening the card waits for you, and stays so.
    func test_permissionAskedWhileAgentSignalWasClosedIsShown() {
        row("o1"); oc("UserPromptSubmit", minutesAgo: 30); tick(); expect("app: working")
        store.save()
        oc("PermissionRequest", tool: "edit", minutesAgo: 20)
        restart(); expect("app: needsYou (Allow edit?)")
        tick(); tick(); expect("app: needsYou (Allow edit?)")
        restart(); tick(); expect("app: needsYou (Allow edit?)")
    }

    // The plugin is installed halfway through a turn: the database's card carries on, no second card.
    func test_pluginInstalledHalfwayKeepsOneCard() {
        row("o1", title: "Fix login"); tick(); expect("Fix login: working")
        oc("PermissionRequest", tool: "bash"); tick(); expect("Fix login: needsYou (Allow bash?)")
        oc("PostToolUse"); tick(); expect("Fix login: working")
        row("o1", idle: 0, title: "Fix login"); oc("Stop"); tick(); expect("Fix login: finished")
    }

    // Archived, brought back, then deleted: stopped, working again, stopped, one card throughout.
    func test_archivedUnarchivedThenDeletedStaysOneCard() {
        row("o1"); tick(); expect("app: working")
        row("o1", archived: true); tick(); expect("app: stopped")
        restart(); tick(); expect("app: stopped")
        row("o1"); tick(); expect("app: working")
        sql(OpenCode.database, "DELETE FROM session_v2"); oc("SessionEnd"); tick(); expect("app: stopped")
        restart(); tick(); expect("app: stopped")
    }

    // The database vanishes for a moment (an update swapping files): nothing changes and nothing alerts.
    func test_databaseGoneForAMomentChangesNothing() throws {
        row("o1"); oc("PermissionRequest", tool: "bash"); tick(); expect("app: needsYou (Allow bash?)")
        let aside = OpenCode.database + ".aside"
        try FileManager.default.moveItem(atPath: OpenCode.database, toPath: aside)
        XCTAssertEqual(alerts(over: 2), 0); expect("app: needsYou (Allow bash?)")
        try FileManager.default.moveItem(atPath: aside, toPath: OpenCode.database)
        XCTAssertEqual(alerts(over: 2), 0); expect("app: needsYou (Allow bash?)")
    }

    // Your own name for a card survives opencode renaming the session, a new turn and a restart.
    func test_yourOwnNameStaysThroughRenamesAndRestarts() throws {
        row("o1", title: "New session"); tick()
        var mine = try XCTUnwrap(card("o1")); mine.title = "Payments"; store.update(mine)
        row("o1", idle: 0, title: "Refactor payments"); tick(); expect("Payments: finished")
        restart(); tick(); expect("Payments: finished")
        row("o1", title: "Another name"); oc("UserPromptSubmit"); tick(); expect("Payments: working")
    }

    // A finished card you hid stays hidden as it goes idle for hours and the app restarts; a new request brings it back.
    func test_hiddenFinishedCardStaysHiddenUntilANewRequest() throws {
        row("o1"); oc("UserPromptSubmit"); tick()
        row("o1", idle: 0); oc("Stop"); tick(); expect("app: finished")
        store.setHidden(try XCTUnwrap(card("o1")), true); tick(); expect()
        restart(); tick(); expect()
        row("o1", updated: 180, idle: 180); tick(); expect()
        row("o1"); oc("UserPromptSubmit"); tick(); expect("app: working")
    }

    // Desktop app and terminal both closed mid-turn, then reopened and the turn finishes.
    func test_closingEveryOpencodeStopsTheCardAndReopeningResumesIt() {
        row("o1", title: "Deploy"); tick(); expect("Deploy: working")
        OpenCode.isRunning = { false }; tick(); expect("Deploy: stopped")
        restart(); tick(); expect("Deploy: stopped")
        OpenCode.isRunning = { true }; row("o1", title: "Deploy"); tick(); expect("Deploy: working")
        row("o1", idle: 0, title: "Deploy"); tick(); expect("Deploy: finished")
    }

    // Yesterday's finished and archived sessions are not brought in; using one of them again adds it once.
    func test_yesterdaysSessionsStayAwayUntilUsed() {
        row("old", updated: 20 * 60, idle: 20 * 60, title: "Old"); row("older", updated: 30 * 60, title: "Older")
        row("arch", title: "Arch", archived: true); tick(); expect()
        restart(); tick(); expect()
        row("old", title: "Old"); tick(); tick(); expect("Old: working")
    }

    // MARK: Permissions

    // Two commands ask at once; you allow the first. The second is still waiting for you.
    func test_secondPermissionStillPendingKeepsNeedsYou() {
        XCTExpectFailure("Known issue 2: When two requests wait, answering one hides the other")
        row("o1"); oc("UserPromptSubmit"); tick()
        oc("PermissionRequest", tool: "bash"); tick()
        oc("PermissionRequest", tool: "edit"); tick(); expect("app: needsYou (Allow edit?)")
        oc("PostToolUse"); tick()   // the answer to the first one
        XCTAssertEqual(card("o1")?.status, .needsYou, "one question is still open")
    }

    // You hide a waiting card, then answer in opencode: it stays hidden while the same turn goes on.
    func test_hiddenWaitingCardStaysHiddenAfterYouAnswer() throws {
        XCTExpectFailure("Known issue 47: A waiting card you hid returns as soon as you answer it")
        row("o1"); oc("UserPromptSubmit"); tick()
        oc("PermissionRequest", tool: "bash"); tick()
        store.setHidden(try XCTUnwrap(card("o1")), true); tick(); expect()
        oc("PostToolUse"); tick(); expect()
    }

    // MARK: Sub-sessions

    // A sub-agent asks for permission: something must say "Needs you" until you answer.
    func test_subagentPermissionKeepsNeedsYou() {
        XCTExpectFailure("Known issue 11: An opencode sub-agent gets its own card and alert, and its question is lost")
        row("o1", title: "app"); oc("UserPromptSubmit"); tick()
        row("kid", title: "Explore", parent: "o1"); oc("SessionStart", "kid"); oc("UserPromptSubmit", "kid")
        oc("PermissionRequest", "kid", tool: "bash"); store.processEvents()
        XCTAssertFalse(store.sessions.filter { $0.status == .needsYou }.isEmpty, "asked")
        tick()
        XCTAssertFalse(store.sessions.filter { $0.status == .needsYou }.isEmpty, "still waiting three seconds later")
    }

    // A sub-agent runs and finishes inside your turn: still one card, and no alert while the turn goes on.
    func test_finishedSubagentMakesNoCardOfItsOwn() {
        XCTExpectFailure("Known issue 11: An opencode sub-agent gets its own card and alert, and its question is lost")
        row("o1", title: "app"); oc("UserPromptSubmit"); tick(); expect("app: working")
        store.unread = []
        row("kid", title: "Explore", parent: "o1"); oc("SessionStart", "kid"); oc("UserPromptSubmit", "kid"); store.processEvents()
        row("kid", idle: 0, title: "Explore", parent: "o1"); oc("Stop", "kid"); tick()
        XCTAssertEqual(store.unread, [], "nothing of yours finished")
        expect("app: working")
    }

    // MARK: Two sources

    // One terminal is closed mid-turn while another opencode stays open: its card stops once and stays stopped.
    func test_closedTerminalMidTurnDoesNotFlicker() {
        XCTExpectFailure("Known issue 12: An opencode turn that was cut off flickers between Stopped and Working, with repeated alerts")
        let terminal = process()
        row("o1", title: "app"); oc("UserPromptSubmit", pid: terminal.processIdentifier); tick(); expect("app: working")
        terminal.terminate(); terminal.waitUntilExit()
        tick(); expect("app: stopped")
        XCTAssertEqual(alerts(over: 5), 0, "no more alerts")
        expect("app: stopped")
    }

    // No plugin: yesterday's turn was cut off by closing the terminal. Opening opencode today doesn't make it Working again.
    func test_cutOffTurnIsNotWorkingWhenYouReopenOpencode() {
        XCTExpectFailure("Known issue 12: An opencode turn that was cut off flickers between Stopped and Working, with repeated alerts")
        row("o1"); tick(); expect("app: working")
        OpenCode.isRunning = { false }; tick(); expect("app: stopped")
        letTimePass(hours: 16); row("o1", updated: 16 * 60); restart()
        OpenCode.isRunning = { true }; tick()   // you opened opencode for something else
        expect("app: stopped")
    }

    // Another program holds the database for a moment: a working card doesn't become Stopped, and nothing alerts.
    func test_lockedDatabaseDoesNotStopWorkingCards() {
        XCTExpectFailure("Known issue 46: A locked, rebuilt or slightly late opencode database stops working cards")
        row("o1", title: "app"); tick(); expect("app: working")
        var db: OpaquePointer?
        sqlite3_open(OpenCode.database, &db); defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
        store.unread = []; tick()
        expect("app: working")
        XCTAssertEqual(store.unread, [])
    }

    // The database is rebuilt (empty file, then the table comes back): a waiting card keeps waiting.
    func test_waitingCardSurvivesTheDatabaseBeingRewritten() throws {
        XCTExpectFailure("Known issue 46: A locked, rebuilt or slightly late opencode database stops working cards")
        row("o1", title: "app"); oc("PermissionRequest", tool: "bash"); tick()
        try FileManager.default.removeItem(atPath: OpenCode.database)
        FileManager.default.createFile(atPath: OpenCode.database, contents: nil)
        tick()
        row("o1", title: "app"); tick()
        expect("app: needsYou (Allow bash?)")
    }

    // MARK: Names, removing, errors, deleting

    // No plugin: opencode renames the session after your first message; the card takes the new name.
    func test_cardFollowsOpencodesLaterTitle() {
        XCTExpectFailure("Known issue 45: opencode's own session names don't reach the card")
        row("o1", title: "New session - 2026-12-27"); tick()
        row("o1", idle: 0, title: "Fix the login bug"); tick()
        expect("Fix the login bug: finished")
    }

    // With the plugin, the card is made by the event before the database is read: it still gets opencode's title.
    func test_pluginMadeCardStillGetsOpencodesTitle() {
        XCTExpectFailure("Known issue 45: opencode's own session names don't reach the card")
        row("o1", title: "Fix the login bug"); oc("SessionStart"); oc("UserPromptSubmit"); tick()
        expect("Fix the login bug: working")
    }

    // You remove a card mid-turn and restart AgentSignal: the same turn's next step doesn't bring it back.
    func test_removedMidTurnStaysRemovedAfterRestart() throws {
        XCTExpectFailure("Known issue 15: A card put away in the middle of a turn returns after AgentSignal restarts")
        row("o1"); oc("UserPromptSubmit"); tick()
        store.remove(try XCTUnwrap(card("o1"))); oc("UserPromptSubmit"); tick(); expect()
        restart(); tick(); expect()
        oc("UserPromptSubmit"); tick()   // the next step of that turn
        expect()
    }

    // Deleting a session AgentSignal never showed adds nothing, not even under Hidden.
    func test_deletingAnUnlistedSessionAddsNoCard() {
        XCTExpectFailure("Known issue 74: Deleting an opencode session AgentSignal never showed adds a hidden card")
        row("o1", title: "app"); tick()
        oc("SessionEnd", "ancient"); tick()
        expect("app: working")
        XCTAssertEqual(store.hiddenSessions.map(\.title), [])
    }

    // MARK: The plugin itself

    /// Runs the installed plugin's own JavaScript on these opencode events, then the real hook helper on what it sends.
    private func plugin(_ events: [String]) {
        let js = JSContext()!
        js.exceptionHandler = { _, error in XCTFail("\(error!)") }
        js.evaluateScript("var sent = []; var Blob = function(a) { this.text = a[0] }; var Bun = { spawn: (cmd, o) => sent.push(o.stdin.text) };")
        js.evaluateScript(HookInstaller.opencodePluginSource.replacingOccurrences(of: "export const", with: "var"))
        js.evaluateScript("var h; AgentSignal({directory: '/work/app'}).then(x => h = x);")
        for e in events { js.evaluateScript("h.event({event: \(e)});") }
        for payload in js.objectForKeyedSubscript("sent").toArray() as! [String] { _ = runBinary(["hook", "opencode"], stdin: payload) }
    }

    // The plugin's events carry a turn from start to permission to the end.
    func test_pluginEventsCarryATurn() {
        plugin([#"{type:'session.status', properties:{sessionID:'o1', status:{type:'busy'}}}"#]); tick(); expect("app: working")
        plugin([#"{type:'permission.asked', properties:{sessionID:'o1', permission:'bash', patterns:['rm -rf build']}}"#]); tick()
        expect("app: needsYou (Allow bash?)")
        plugin([#"{type:'permission.replied', properties:{sessionID:'o1', reply:'once'}}"#]); tick(); expect("app: working")
        plugin([#"{type:'session.status', properties:{sessionID:'o1', status:{type:'idle'}}}"#, #"{type:'session.idle', properties:{sessionID:'o1'}}"#])
        tick(); expect("app: finished")
    }

    // The agent asks you a multiple-choice question (opencode's question tool): the card says it needs you.
    func test_questionFromTheAgentShowsNeedsYou() {
        XCTExpectFailure("Known issue 13: opencode's questions and errors don't show as Needs you")
        plugin([#"{type:'session.status', properties:{sessionID:'o1', status:{type:'busy'}}}"#]); tick()
        plugin([#"{type:'question.asked', properties:{id:'q1', sessionID:'o1', questions:[{question:'Which database?'}]}}"#]); tick()
        XCTAssertEqual(card("o1")?.status, .needsYou)
    }

    // The turn dies on a provider error: the card says it needs you, not "finished, ready for review".
    func test_erroredTurnIsNotShownAsFinished() {
        XCTExpectFailure("Known issue 13: opencode's questions and errors don't show as Needs you")
        plugin([#"{type:'session.status', properties:{sessionID:'o1', status:{type:'busy'}}}"#]); tick()
        plugin([#"{type:'session.error', properties:{sessionID:'o1', error:{name:'ProviderAuthError', data:{message:'Invalid API key'}}}}"#,
                #"{type:'session.idle', properties:{sessionID:'o1'}}"#]); tick()
        XCTAssertEqual(card("o1")?.status, .needsYou)
    }
}
