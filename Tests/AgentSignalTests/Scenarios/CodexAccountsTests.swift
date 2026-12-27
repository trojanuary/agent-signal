import XCTest
@testable import AgentSignal

/// Codex accounts over weeks: workspaces, plans, logins and login folders that change, with restarts in between.
@MainActor
final class CodexAccountsTests: ReplayTestCase {
    let me = "me@example.com", other = "other@example.com"

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated { Online.offline = false; Online.lastRequest = [:]; Online.backoffUntil = [:] }
    }

    override func tearDown() {
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        UserDefaults.standard.removeObject(forKey: "setupDone")
        super.tearDown()
    }

    /// The Codex usage cards from top to bottom: "label, email, plan, used%".
    private var rows: [String] {
        store.usageAccounts.filter { $0.agent == .codex }.map { a in
            ([a.label, a.email, a.plan ?? "no plan"] + a.currentUsage.map { "\($0.name) \(Int($0.usedPercent))%" }).joined(separator: ", ")
        }
    }
    /// The account a card is counted under: "label, email".
    private func account(of id: String) -> String? { store.account(card(id)?.accountID).map { "\($0.label), \($0.email)" } }
    private func row(_ label: String) -> Account { store.data.accounts.first { $0.agent == .codex && $0.label == label }! }
    private func limitAlerts() -> [String] { store.attention.map(\.text).filter { $0.contains("% used") } }

    /// Codex itself answers what its limits are now (a fake `codex` program in the fake home).
    private func live(plan: String, used: Int, minutes: Int = 10080, resetsInHours: Double = 48, home: String = ".codex") {
        let program = Paths.home + "/.local/bin/codex", answer = Paths.home + "/\(home)/fake-limits.json"
        TestEnv.write(#"""
            #!/bin/bash
            while read -r line; do case "$line" in *'"id":1'*) cat "$CODEX_HOME/fake-limits.json"; echo; exit 0 ;; esac; done
            """#, to: program)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program)
        let resets = Int(Date().timeIntervalSince1970 + resetsInHours * 3600)
        TestEnv.write(#"{"id":1,"result":{"rateLimits":{"planType":"\#(plan)","primary":{"usedPercent":\#(used),"windowDurationMins":\#(minutes),"resetsAt":\#(resets)}}}}"#, to: answer)
        UserDefaults.standard.set(true, forKey: "setupDone")
        Online.lastRequest = [:]
        store.fetchLiveCodexUsage(now: true)
        UserDefaults.standard.removeObject(forKey: "setupDone")
        let end = Date().addingTimeInterval(3)
        while !store.data.accounts.contains(where: { $0.usage.first?.usedPercent == Double(used) }), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        try? FileManager.default.removeItem(atPath: answer)
    }

    // MARK: Workspaces and plans

    /// You switch between Personal and Business in the Codex app for weeks, name one, drag one up, restart now and then.
    func test_switchingWorkspacesForWeeksKeepsTwoRowsAsYouLeftThem() {
        codexLogin(me, plan: "pro")
        codexLog("a", plan: "pro", used: 10, readMinutesAgo: 20 * 1440, day: "2026/12/01"); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 10%"])
        codexLogin(me, plan: "business")
        codexLog("b", plan: "business", used: 20, readMinutesAgo: 15 * 1440, day: "2026/12/06"); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 10%", "Business, \(me), Business, Weekly 20%"])
        var mine = row("Personal"); mine.label = "Side projects"; store.update(mine)
        store.moveAccount(row("Business").id, to: mine.id)
        restart(); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 20%", "Side projects, \(me), Pro, Weekly 10%"])
        codexLogin(me, plan: "pro")
        codexLog("c", plan: "pro", used: 30, readMinutesAgo: 5 * 1440, day: "2026/12/16"); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 20%", "Side projects, \(me), Pro, Weekly 30%"])
        restart()
        codexLogin(me, plan: "business")
        live(plan: "business", used: 55); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 55%", "Side projects, \(me), Pro, Weekly 30%"])
        XCTAssertEqual(row("Side projects").id, mine.id)
    }

    /// One chat starts in Personal, then you switch to Business and go on in the same chat, then back.
    func test_aChatFollowsTheWorkspaceItRunsIn() {
        codexLogin(me, plan: "pro"); codexChat("x1", title: "Fix login", source: "cli")
        codex("SessionStart"); tick()
        codex("UserPromptSubmit", ask: "Fix it"); tick()
        var log = codexLog("x1", plan: "pro", used: 10, readMinutesAgo: 30)
        codex("Stop", more: ["transcript_path": log]); tick()
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
        codexLogin(me, plan: "team")
        codex("UserPromptSubmit", ask: "Go on", more: ["transcript_path": log]); tick()
        log = codexLog("x1", plan: "team", used: 40, readMinutesAgo: 20)
        codex("Stop", more: ["transcript_path": log]); tick()
        XCTAssertEqual(account(of: "x1"), "Business, \(me)")
        restart(); tick()
        XCTAssertEqual(account(of: "x1"), "Business, \(me)")
        codexLogin(me, plan: "pro")
        log = codexLog("x1", plan: "pro", used: 12, readMinutesAgo: 10)
        codex("Stop", more: ["transcript_path": log]); tick()
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 12%", "Business, \(me), Team, Weekly 40%"])
    }

    /// Free, then Plus, then Pro, then back to Free: one row, always with the newest plan and only its limits.
    func test_upgradesAndDowngradesKeepOneRowWithTheNewestPlan() {
        codexLogin(me, plan: "free")
        codexLog("a", plan: "free", used: 90, minutes: 43200, resetsInHours: 300, readMinutesAgo: 9000, day: "2026/12/02"); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Free, Monthly 90%"])
        XCTAssertEqual(limitAlerts(), ["Codex · Personal: Monthly 90% used"])
        let id = row("Personal").id
        codexLogin(me, plan: "plus"); live(plan: "plus", used: 1); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Plus, Weekly 1%"])
        XCTAssertEqual(limitAlerts(), [], "the Free limit no longer counts")
        restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Plus, Weekly 1%"], "the old Free log doesn't come back")
        codexLogin(me, plan: "pro")
        letTimePass(hours: 1)
        codexLog("b", plan: "pro", used: 5, readMinutesAgo: 30, day: "2026/12/12"); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 5%"])
        codexLogin(me, plan: "free"); live(plan: "free", used: 91, minutes: 43200, resetsInHours: 300); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Free, Monthly 91%"])
        XCTAssertEqual(row("Personal").id, id)
    }

    /// A Team trial ends and the login is Free again. New chats are Personal; the Business row keeps its chats, without old numbers.
    func test_aTeamTrialThatEndsLeavesNewChatsPersonal() {
        codexLogin(me, plan: "team"); codexChat("x1", title: "Trial work", source: "cli"); codexChat("x2", title: "After", source: "cli")
        let trial = codexLog("x1", plan: "team", used: 88, resetsInHours: 24)
        codex("UserPromptSubmit", ask: "Try it", more: ["transcript_path": trial]); codex("Stop", more: ["transcript_path": trial]); tick()
        XCTAssertEqual(rows, ["Business, \(me), Team, Weekly 88%"])
        letTimePass(hours: 48)
        codexLog("x1", plan: "team", used: 88, resetsInHours: -24, readMinutesAgo: 2880)
        codexLogin(me, plan: "free"); restart(); tick()
        XCTAssertEqual(rows, ["Business, \(me), Team"], "its limit has reset, so there's no current number")
        XCTAssertEqual(limitAlerts(), [])
        codex("SessionStart", "x2"); tick()
        let log = codexLog("x2", plan: "free", used: 3, minutes: 43200, resetsInHours: 300)
        codex("Stop", "x2", more: ["transcript_path": log]); tick()
        XCTAssertEqual(account(of: "x2"), "Personal, \(me)")
        XCTAssertEqual(account(of: "x1"), "Business, \(me)")
        XCTAssertEqual(rows, ["Business, \(me), Team", "Personal, \(me), Free, Monthly 3%"])
    }

    /// Your login is Personal now. You reopen a Business chat from weeks ago: that's a Business row, not a second Personal one.
    func test_reopeningAnOldBusinessChatAddsNoSecondPersonalRow() {
        XCTExpectFailure("Known issue 38: Removing, adding back or naming Codex rows mixes up Personal and Business")
        codexLogin(me, plan: "pro")
        for day in 11...18 { codexLog("d\(day)", plan: "pro", used: Double(day), readMinutesAgo: Double(20 - day) * 1440, day: "2026/12/\(day)") }
        tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 18%"])
        let old = codexLog("old", plan: "business", used: 40, resetsInHours: -400, readMinutesAgo: 30 * 1440, day: "2026/11/20")
        codex("SessionStart", "old", more: ["source": "resume", "transcript_path": old]); tick()
        XCTAssertEqual(account(of: "old"), "Business, \(me)")
        restart(); tick()
        XCTAssertEqual(store.usageAccounts.map(\.label), ["Personal", "Business"])
    }

    // MARK: Another login

    /// You sign out and in with another email. The first login's nearly used up limit isn't the new one's.
    func test_signingInWithAnotherEmailDoesNotCopyTheOldNumbers() {
        XCTExpectFailure("Known issue 10: A new Codex email gets the old email's limits, rows and chats")
        codexLogin(me, plan: "pro")
        codexLog("a", plan: "pro", used: 95, readMinutesAgo: 60); tick()
        XCTAssertEqual(limitAlerts(), ["Codex · Personal: Weekly 95% used"])
        store.hideAttention(store.attention.first { $0.text.contains("95%") }!)
        codexLogin(other, plan: "plus"); tick()
        XCTAssertFalse(rows.contains { $0.contains(other) && $0.contains("95%") }, "\(rows)")
        XCTAssertEqual(limitAlerts(), [], "the alert you hid is back under the other login")
        restart(); tick()
        live(plan: "plus", used: 2); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 95%", "Personal, \(other), Plus, Weekly 2%"])
    }

    /// Your first email has Personal and Business. The second has only Personal, so it gets no Business row.
    func test_anotherEmailGetsNoBusinessRowFromTheFirstOnesLogs() {
        XCTExpectFailure("Known issue 10: A new Codex email gets the old email's limits, rows and chats")
        codexLogin(me, plan: "business")
        codexLog("a", plan: "business", used: 40, readMinutesAgo: 300); tick()
        codexLogin(me, plan: "pro")
        codexLog("b", plan: "pro", used: 10, readMinutesAgo: 200); tick()
        XCTAssertEqual(rows.count, 2)
        codexLogin(other, plan: "plus")
        codexLog("c", plan: "plus", used: 1, readMinutesAgo: 5); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 40%", "Personal, \(me), Pro, Weekly 10%", "Personal, \(other), Plus, Weekly 1%"])
    }

    /// You go to another email for a day and come back. The first one shows its own last numbers.
    func test_goingBackToTheFirstEmailShowsItsOwnNumbers() {
        XCTExpectFailure("Known issue 10: A new Codex email gets the old email's limits, rows and chats")
        codexLogin(me, plan: "pro")
        codexLog("a", plan: "pro", used: 20, readMinutesAgo: 1440); tick()
        codexLogin(other, plan: "plus")
        codexLog("b", plan: "plus", used: 70, readMinutesAgo: 60); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 20%", "Personal, \(other), Plus, Weekly 70%"])
        codexLogin(me, plan: "pro"); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 20%", "Personal, \(other), Plus, Weekly 70%"])
        live(plan: "pro", used: 21); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 21%", "Personal, \(other), Plus, Weekly 70%"])
    }

    /// `codex login` with another email and right away a new chat. Its log has no limits yet. It's the new login's chat.
    func test_theFirstChatAfterSigningInWithAnotherEmailIsTheNewLogins() {
        XCTExpectFailure("Known issue 10: A new Codex email gets the old email's limits, rows and chats")
        codexLogin(me, plan: "pro"); codexChat("x1", title: "Old", source: "cli"); codexChat("x2", title: "New", source: "cli")
        codex("UserPromptSubmit", ask: "One", more: ["transcript_path": codexLog("x1", plan: "pro", used: 20, readMinutesAgo: 60)]); tick()
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
        codexLogin(other, plan: "plus")
        codex("SessionStart", "x2"); codex("UserPromptSubmit", "x2", ask: "Two"); tick()
        let log = codexLog("x2", plan: "plus", used: 1)
        codex("Stop", "x2", more: ["transcript_path": log]); tick(); restart(); tick()
        XCTAssertEqual(account(of: "x2"), "Personal, \(other)")
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
    }

    /// Signed out for a while (no auth.json), then in again with the same email: the same single row, with its name.
    func test_signingOutAndInAgainKeepsTheRow() {
        codexLogin(me, plan: "pro"); codexChat("x1", title: "Work", source: "cli")
        let log = codexLog("x1", plan: "pro", used: 30, readMinutesAgo: 90)
        codex("UserPromptSubmit", ask: "Go", more: ["transcript_path": log]); tick()
        var mine = row("Personal"); mine.label = "Mine"; store.update(mine)
        try! FileManager.default.removeItem(atPath: Paths.home + "/.codex/auth.json"); tick()
        codex("SessionEnd", more: ["transcript_path": log]); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Mine, \(me), Pro, Weekly 30%"])
        expect("Work: stopped")
        codexLogin("Me@example.com", plan: "plus"); live(plan: "plus", used: 31); tick(); restart()
        XCTAssertEqual(rows, ["Mine, \(me), Plus, Weekly 31%"])
        XCTAssertEqual(account(of: "x1"), "Mine, \(me)")
    }

    /// auth.json isn't there yet, then has no email, then has one. You named the row in between.
    func test_anEmailThatComesLaterAddsNoSecondRow() {
        let log = codexLog("x1", plan: "pro", used: 10, readMinutesAgo: 50)
        codexChat("x1", title: "First", source: "cli")
        codex("UserPromptSubmit", ask: "Hi", more: ["transcript_path": log]); tick()
        XCTAssertEqual(store.usageAccounts.count, 1)
        TestEnv.write(#"{"tokens":{}}"#, to: Paths.home + "/.codex/auth.json"); tick()
        XCTAssertEqual(rows, ["Personal, , Pro, Weekly 10%"])
        var mine = row("Personal"); mine.label = "Mine"; store.update(mine); restart(); tick()
        codexLogin(me, plan: "pro"); tick(); live(plan: "pro", used: 12); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Mine, \(me), Pro, Weekly 12%"])
        XCTAssertEqual(account(of: "x1"), "Mine, \(me)")
    }

    /// Codex signed in with an API key has no email, plan or limits. Its row keeps the name you gave it, and its chats.
    func test_anAPIKeyLoginKeepsItsNameAndChatsAfterARestart() {
        XCTExpectFailure("Known issue 37: Codex accounts without a plan, or added by hand, disappear at every restart")
        TestEnv.write(#"{"OPENAI_API_KEY":"fake","tokens":null}"#, to: Paths.home + "/.codex/auth.json")
        codex("SessionStart"); codex("UserPromptSubmit", ask: "Fix it"); tick()
        codex("Stop"); tick()
        XCTAssertEqual(rows, ["Personal, , no plan"])
        var key = row("Personal"); key.label = "API key"; store.update(key); tick()
        XCTAssertEqual(account(of: "x1"), "API key, ")
        restart(); tick()
        XCTAssertEqual(rows, ["API key, , no plan"])
        XCTAssertEqual(account(of: "x1"), "API key, ")
        codex("UserPromptSubmit", ask: "And this"); tick()
        XCTAssertEqual(rows, ["API key, , no plan"])
    }

    // MARK: A second login folder

    /// ~/.codex-work has the same email. One row, with whichever folder's numbers are newest, also after restarts.
    func test_aSecondFolderWithTheSameEmailSharesTheRow() {
        codexLogin(me, plan: "pro"); codexLog("a", plan: "pro", used: 10, readMinutesAgo: 100); tick()
        codexLogin(me, plan: "pro", home: ".codex-work"); codexLog("b", plan: "pro", used: 15, readMinutesAgo: 50, home: ".codex-work"); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 15%"])
        restart(); codexLog("a", plan: "pro", used: 18, readMinutesAgo: 20); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 18%"])
        live(plan: "pro", used: 19, home: ".codex-work"); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 19%"])
        store.remove(row("Personal")); tick(); restart(); tick()
        XCTAssertEqual(rows, [], "removed is removed for both folders")
    }

    /// A chat from ~/.codex-work, same email as ~/.codex. Resume must use its own folder: `codex resume` can't find it in the other.
    func test_aChatFromASecondFolderWithTheSameEmailResumesThere() {
        XCTExpectFailure("Known issue 40: Chats from a second Codex folder lose their title, their card or Resume")
        codexLogin(me, plan: "pro"); codexLogin(me, plan: "pro", home: ".codex-work")
        codexLog("a", plan: "pro", used: 10, readMinutesAgo: 100); tick()
        codexChat("x9", title: "Work chat", source: "cli", home: ".codex-work")
        let log = codexLog("x9", plan: "pro", used: 11, home: ".codex-work")
        codex("UserPromptSubmit", "x9", ask: "Go", home: ".codex-work", more: ["transcript_path": log]); tick()
        codex("SessionEnd", "x9", home: ".codex-work", more: ["transcript_path": log]); tick(); restart(); tick()
        expect("Work chat: stopped")
        XCTAssertEqual(store.account(card("x9")?.accountID)?.configDir, Paths.home + "/.codex-work", "Actions.resume takes CODEX_HOME from the account")
    }

    /// The same two folders. A background `codex exec` (no terminal) in ~/.codex-work ends: its card stays in the list.
    func test_aChatFromASecondFolderIsNotHiddenWhenItEnds() {
        XCTExpectFailure("Known issue 40: Chats from a second Codex folder lose their title, their card or Resume")
        codexLogin(me, plan: "pro"); codexLogin(me, plan: "pro", home: ".codex-work"); codexChat("a", title: "Other")
        codexLog("a", plan: "pro", used: 10, readMinutesAgo: 100); tick()
        codexChat("x9", title: "Nightly check", source: "exec", home: ".codex-work")
        let home = Paths.home + "/.codex-work", log = ["transcript_path": codexLog("x9", plan: "pro", used: 11, home: ".codex-work")]
        hook(.codex, "UserPromptSubmit", "x9", folder: "/work/app", ask: "Check", configDir: home, more: log); tick()
        expect("Nightly check: working")
        hook(.codex, "Stop", "x9", folder: "/work/app", configDir: home, more: log); tick()
        expect("Nightly check: finished")
        hook(.codex, "SessionEnd", "x9", folder: "/work/app", configDir: home, more: log); tick()
        expect("Nightly check: stopped")
    }

    /// ~/.codex-work has another email: two rows, each with its own numbers and chats, in the order you drag them into.
    func test_aSecondFolderWithAnotherEmailKeepsItsOwnRowAndChats() {
        codexLogin(me, plan: "pro"); codexLogin(other, plan: "pro", home: ".codex-work")
        codexChat("x1", title: "Mine", source: "cli"); codexChat("x2", title: "Theirs", source: "cli", home: ".codex-work")
        codex("UserPromptSubmit", "x1", ask: "A", more: ["transcript_path": codexLog("x1", plan: "pro", used: 10, readMinutesAgo: 30)]); tick()
        codex("SessionStart", "x2", home: ".codex-work"); tick()
        let theirs = codexLog("x2", plan: "pro", used: 60, readMinutesAgo: 20, home: ".codex-work")
        codex("Stop", "x2", home: ".codex-work", more: ["transcript_path": theirs]); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 10%", "Personal, \(other), Pro, Weekly 60%"])
        store.moveAccount(store.usageAccounts[1].id, to: store.usageAccounts[0].id)
        restart(); live(plan: "pro", used: 12); tick()
        XCTAssertEqual(rows, ["Personal, \(other), Pro, Weekly 60%", "Personal, \(me), Pro, Weekly 12%"])
        codexLogin(other, plan: "business", home: ".codex-work")
        live(plan: "business", used: 5, home: ".codex-work"); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(other), Pro, Weekly 60%", "Personal, \(me), Pro, Weekly 12%", "Business, \(other), Business, Weekly 5%"])
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
        XCTAssertEqual(account(of: "x2"), "Personal, \(other)")
    }

    // MARK: Removed rows

    /// You remove the Personal row. Its logs are still there, live numbers still come, the plan changes: it stays away.
    func test_aRemovedRowStaysAwayWhateverStillReports() {
        codexLogin(me, plan: "business"); codexLog("b", plan: "business", used: 40, readMinutesAgo: 300)
        tick(); codexLogin(me, plan: "pro"); codexLog("a", plan: "pro", used: 95, readMinutesAgo: 200); tick()
        store.remove(row("Personal")); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 40%"])
        XCTAssertEqual(limitAlerts(), [])
        restart(); codexLog("c", plan: "pro", used: 96); tick()
        live(plan: "plus", used: 97); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 40%"])
        XCTAssertEqual(limitAlerts(), [])
        codexLogin(me, plan: "business"); live(plan: "business", used: 41); tick()
        XCTAssertEqual(rows, ["Business, \(me), Business, Weekly 41%"])
    }

    /// You removed the Personal row but still chat with that workspace. Those chats aren't Business ones.
    func test_aChatOfARemovedRowIsNotCountedAsBusiness() {
        XCTExpectFailure("Known issue 38: Removing, adding back or naming Codex rows mixes up Personal and Business")
        codexLogin(me, plan: "business"); codexLog("b", plan: "business", used: 40, readMinutesAgo: 300); tick()
        codexLogin(me, plan: "pro"); codexLog("a", plan: "pro", used: 10, readMinutesAgo: 200); tick()
        store.remove(row("Personal")); tick(); restart()
        codexChat("x1", title: "Private", source: "cli")
        codex("SessionStart"); codex("UserPromptSubmit", ask: "Plan my trip"); tick()
        XCTAssertNil(account(of: "x1"))
        let log = codexLog("x1", plan: "pro", used: 11)
        codex("Stop", more: ["transcript_path": log]); tick(); restart(); tick()
        XCTAssertNil(account(of: "x1"))
        expect("Private: finished")
    }

    /// Two logins in two folders. You remove the first one's row: its chats don't become the other login's.
    func test_removingARowDoesNotGiveItsChatsToAnotherLogin() {
        XCTExpectFailure("Known issue 10: A new Codex email gets the old email's limits, rows and chats")
        codexLogin(me, plan: "pro"); codexLogin(other, plan: "pro", home: ".codex-work")
        codexChat("x1", title: "Mine", source: "cli")
        codexLog("b", plan: "pro", used: 60, readMinutesAgo: 20, home: ".codex-work")
        codex("UserPromptSubmit", ask: "A", more: ["transcript_path": codexLog("x1", plan: "pro", used: 10, readMinutesAgo: 30)]); tick()
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
        store.remove(store.data.accounts.first { $0.email == me }!)
        XCTAssertNil(account(of: "x1"))
        tick()
        XCTAssertNil(account(of: "x1"))
        restart(); tick()
        XCTAssertNil(account(of: "x1"))
    }

    /// You removed both rows, then add only Personal again by hand. Business stays removed.
    func test_addingPersonalBackLeavesBusinessRemoved() {
        XCTExpectFailure("Known issue 38: Removing, adding back or naming Codex rows mixes up Personal and Business")
        codexLogin(me, plan: "business"); codexLog("b", plan: "business", used: 40, readMinutesAgo: 300); tick()
        codexLogin(me, plan: "pro"); codexLog("a", plan: "pro", used: 10, readMinutesAgo: 200); tick()
        store.remove(row("Business")); store.remove(row("Personal")); restart(); tick()
        XCTAssertEqual(rows, [])
        store.update(Account(agent: .codex, label: "Personal", email: me, configDir: Paths.home + "/.codex")); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 10%"])
        restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 10%"])
    }

    /// You removed your Business row and add it again by hand, under your company's name. One row, with its numbers.
    func test_addingBusinessBackUnderItsOwnNameGivesOneRow() {
        XCTExpectFailure("Known issue 38: Removing, adding back or naming Codex rows mixes up Personal and Business")
        codexLogin(me, plan: "business"); codexLog("b", plan: "business", used: 40, readMinutesAgo: 300); tick()
        store.remove(row("Business")); tick(); restart()
        XCTAssertEqual(rows, [])
        store.update(Account(agent: .codex, label: "Acme", email: me, configDir: Paths.home + "/.codex")); tick()
        XCTAssertEqual(rows, ["Acme, \(me), Business, Weekly 40%"])
        restart(); tick()
        XCTAssertEqual(rows, ["Acme, \(me), Business, Weekly 40%"])
    }

    // MARK: Numbers

    /// Live and log numbers arrive out of order, and the week resets in between. The newest reading always shows.
    func test_theNewestReadingWinsAcrossAReset() {
        codexLogin(me, plan: "pro")
        codexLog("a", plan: "pro", used: 80, resetsInHours: 3, readMinutesAgo: 30); tick()
        live(plan: "pro", used: 86, resetsInHours: 3); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 86%"])
        codexLog("late", plan: "pro", used: 83, resetsInHours: 3, readMinutesAgo: 10); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 86%"], "a log read 10 minutes ago is older than the live answer")
        XCTAssertEqual(limitAlerts(), ["Codex · Personal: Weekly 86% used"])
        letTimePass(hours: 4)
        codexLog("a", plan: "pro", used: 80, resetsInHours: -1, readMinutesAgo: 270); codexLog("late", plan: "pro", used: 83, resetsInHours: -1, readMinutesAgo: 250)
        tick(); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro"], "it has reset: no number, and not 86%")
        XCTAssertEqual(limitAlerts(), [])
        codexLog("new", plan: "pro", used: 2, resetsInHours: 160); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 2%"])
        codexLog("late", plan: "pro", used: 83, resetsInHours: -1, readMinutesAgo: 250); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 2%"])
    }

    /// One chat runs for weeks; Codex keeps writing to the folder of the day it began. After 7 newer days it still counts.
    func test_aChatFromWeeksAgoStillUpdatesTheNumbers() {
        XCTExpectFailure("Known issue 41: A Codex chat that runs for weeks stops updating the limits")
        codexLogin(me, plan: "pro"); codexChat("long", title: "Long one", source: "cli")
        var log = codexLog("long", plan: "pro", used: 5, readMinutesAgo: 15 * 1440, day: "2026/12/01")
        codex("UserPromptSubmit", "long", ask: "Start", more: ["transcript_path": log]); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 5%"])
        for day in 5...12 { codexLog("d\(day)", plan: "pro", used: Double(day), readMinutesAgo: Double(14 - day) * 1440, day: String(format: "2026/12/%02d", day)) }
        tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 12%"])
        log = codexLog("long", plan: "pro", used: 60, day: "2026/12/01")
        codex("Stop", "long", more: ["transcript_path": log]); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 60%"])
        restart(); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Pro, Weekly 60%"])
    }

    // MARK: What you changed by hand

    /// In a card's details you pick the other account. It stays picked.
    func test_theAccountYouPickForAChatStays() {
        XCTExpectFailure("Known issue 39: The account you pick for a chat is changed back")
        codexLogin(me, plan: "business"); codexLog("b", plan: "business", used: 40, readMinutesAgo: 300); tick()
        codexLogin(me, plan: "pro"); codexChat("x1", title: "Chat", source: "cli")
        let log = codexLog("x1", plan: "pro", used: 10, readMinutesAgo: 60)
        codex("UserPromptSubmit", ask: "Go", more: ["transcript_path": log]); codex("Stop", more: ["transcript_path": log]); tick()
        XCTAssertEqual(account(of: "x1"), "Personal, \(me)")
        var chat = card("x1")!; chat.accountID = row("Business").id; store.update(chat)
        XCTAssertEqual(account(of: "x1"), "Business, \(me)")
        tick()
        XCTAssertEqual(account(of: "x1"), "Business, \(me)")
        restart(); tick()
        XCTAssertEqual(account(of: "x1"), "Business, \(me)")
    }

    /// New numbers arrive while the Edit window is open. Saving the new name doesn't bring the old numbers back.
    func test_savingANameKeepsNumbersThatCameInMeanwhile() {
        XCTExpectFailure("Known issue 6: Renaming a card or saving an account puts its old status and numbers back")
        codexLogin(me, plan: "plus"); live(plan: "plus", used: 40); tick()
        XCTAssertEqual(rows, ["Personal, \(me), Plus, Weekly 40%"])
        var edited = row("Personal")   // the Edit window opens with this copy
        codexLogin(me, plan: "pro"); live(plan: "pro", used: 88); tick()
        XCTAssertEqual(limitAlerts(), ["Codex · Personal: Weekly 88% used"])
        edited.label = "Mine"; store.update(edited); tick()
        XCTAssertEqual(rows, ["Mine, \(me), Pro, Weekly 88%"])
        restart(); tick()
        XCTAssertEqual(rows, ["Mine, \(me), Pro, Weekly 88%"])
    }

    /// You use a Pro login for your company and name its row "Business". The name stays.
    func test_namingAPersonalRowBusinessStays() {
        XCTExpectFailure("Known issue 38: Removing, adding back or naming Codex rows mixes up Personal and Business")
        codexLogin(me, plan: "pro"); codexLog("a", plan: "pro", used: 10, readMinutesAgo: 60); tick()
        var mine = row("Personal"); mine.label = "Business"; store.update(mine); tick(); restart(); tick()
        XCTAssertEqual(rows, ["Business, \(me), Pro, Weekly 10%"])
        codexLog("b", plan: "pro", used: 12); tick()
        XCTAssertEqual(rows, ["Business, \(me), Pro, Weekly 12%"])
    }
}
