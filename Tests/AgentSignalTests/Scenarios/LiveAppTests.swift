import XCTest
@testable import AgentSignal

/// Stories first seen by clicking around in the real app while fake agents worked.
/// Where a view holds a copy (a rename dialog, an account form), the test holds the same copy.
@MainActor
final class LiveAppTests: ReplayTestCase {
    // MARK: Dialogs and text fields while agents keep working

    // The Rename dialog is open, the turn ends behind it, then you press Rename.
    func test_renamingDoesNotBringBackTheOldStatus() {
        XCTExpectFailure("Known issue 6: Renaming a card or saving an account puts its old status and numbers back")
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); tick()
        var inDialog = card("s1")!                 // MainWindow keeps this copy while the dialog is open
        claude("Stop", pid: getpid()); tick()
        expect("app: finished")
        inDialog.title = "Login fix"
        store.update(inDialog)                     // Rename
        expect("Login fix: finished", because: "you only changed the name")
        tick()
        expect("Login fix: finished")
        restart()
        expect("Login fix: finished")
    }

    // In a card's details you clear the name to type a new one. The agent runs a tool, then you type on.
    func test_anEventDoesNotRefillANameYouAreTyping() {
        XCTExpectFailure("Known issue 62: A name you type is overwritten by the agent's next event")
        claude("UserPromptSubmit", ask: "Write the guide", pid: getpid()); tick()
        var typed = card("s1")!
        typed.title = ""                           // the details save every keystroke
        store.update(typed)
        claude("PostToolUse", pid: getpid()); tick()
        XCTAssertEqual(card("s1")?.title, "", "typing on would give \"appMy guide\"")
        typed = card("s1")!
        typed.title += "My guide"
        store.update(typed)
        claude("Stop", pid: getpid()); tick()
        expect("My guide: finished")
        restart()
        expect("My guide: finished")
    }

    // MARK: Cards that move under the pointer

    // You're about to click Allow on the top card when another session asks something too.
    func test_aNewPermissionDoesNotTakeThePlaceOfTheOneYouAreReading() {
        XCTExpectFailure("Known issue 3: New activity moves cards under the pointer, so Allow can approve the wrong request")
        claude("PermissionRequest", "mail", folder: "/work/mail", tool: "Bash", input: "ls docs", minutesAgo: 1, decision: UUID().uuidString); tick()
        XCTAssertEqual(store.sessions(status: .needsYou).map(\.id), ["mail"])
        claude("PermissionRequest", "shop", folder: "/work/shop", tool: "Bash", input: "rm -rf build", pid: getpid(), decision: UUID().uuidString); tick()
        XCTAssertEqual(store.sessions(status: .needsYou).map(\.id), ["mail", "shop"], "the new one goes below, or your click on Allow hits it")
    }

    // Two sessions ask at once. You allow one, the other's 30 seconds pass, the app restarts, you answer it in the terminal.
    func test_allowingOneSessionLeavesTheOtherWaiting() throws {
        let mail = UUID().uuidString, shop = UUID().uuidString, alerts = store.attention.count   // other tests may leave one
        claude("PermissionRequest", "mail", folder: "/work/mail", tool: "Bash", input: "ls", pid: getpid(), decision: mail)
        claude("PermissionRequest", "shop", folder: "/work/shop", tool: "Bash", input: "npm publish", pid: getpid(), decision: shop)
        tick()
        XCTAssertEqual(store.menuBarCount() - alerts, 2)
        store.answer(card("mail")!, allow: true)
        expect("mail: working", "shop: needsYou (Allow Bash: npm publish?)")
        XCTAssertEqual(try String(contentsOf: Paths.decisions.appendingPathComponent(mail)), "allow")
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.decisions.appendingPathComponent(shop).path))
        XCTAssertEqual(store.menuBarCount() - alerts, 1)
        claude("PermissionResolved", "shop", folder: "/work/shop", decision: shop); tick()
        expect("mail: working", "shop: needsYou (Allow Bash: npm publish?)")
        XCTAssertNil(card("shop")?.pendingDecisionID, "too late for the buttons, but it still waits")
        restart()
        expect("mail: working", "shop: needsYou (Allow Bash: npm publish?)")
        claude("PostToolUse", "shop", folder: "/work/shop", pid: getpid()); tick()
        expect("mail: working", "shop: working")
        XCTAssertEqual(store.menuBarCount() - alerts, 0)
    }

    // MARK: What you hide and bring back

    // A busy morning: the menu bar, the lists and the Hidden count have to agree after every step.
    func test_countsAgreeThroughABusyMorning() {
        let alerts = store.attention.count         // other tests may leave one
        func counts(_ menuBar: Int, needs: Int, hidden: Int, line: UInt = #line) {
            XCTAssertEqual([store.menuBarCount() - alerts, store.sessions(status: .needsYou).count, store.hiddenSessions.count], [menuBar, needs, hidden], line: line)
        }
        claude("UserPromptSubmit", ask: "Fix the login bug", pid: getpid()); tick()
        counts(0, needs: 0, hidden: 0)
        limits(91); tick()
        counts(1, needs: 0, hidden: 0)
        claudeApp("app1", title: "Review", folder: "/work/web", more: turnSummary("need_input", "Pick A or B")); tick()
        counts(2, needs: 1, hidden: 0)
        claude("PermissionRequest", tool: "Bash", input: "npm test", minutesAgo: 0.05, pid: getpid()); tick()
        counts(3, needs: 2, hidden: 0)
        store.snooze(Store.snoozeKey(card("s1")!), until: Date() + 3600)
        counts(2, needs: 2, hidden: 0)
        store.setHidden(card("app1")!, true); tick()
        counts(1, needs: 1, hidden: 1)
        restart()
        counts(1, needs: 1, hidden: 1)
        store.hideAttention(store.attention[0]); limits(92); tick()
        counts(0, needs: 1, hidden: 1)
        claude("PostToolUse", pid: getpid())
        claude("PermissionRequest", tool: "Bash", input: "npm publish", pid: getpid()); tick()
        counts(1, needs: 1, hidden: 1)             // a new question isn't snoozed
        store.setHidden(card("app1")!, false); tick()
        counts(2, needs: 2, hidden: 0)
    }

    // You select three rows and hide them. Only the one that needs you, and the one you ask again, come back.
    func test_hidingSeveralAtOnceBringsBackOnlyTheRightOnes() {
        for id in ["a", "b", "c"] { claude("UserPromptSubmit", id, folder: "/work/" + id, ask: "Task " + id, pid: getpid()) }
        tick()
        let picked = store.data.sessions           // the menu's copies
        claude("PostToolUse", "b", folder: "/work/b", pid: getpid()); tick()
        picked.forEach { store.setHidden($0, true) }
        expect()
        for id in ["a", "b", "c"] { claude("PostToolUse", id, folder: "/work/" + id, pid: getpid()) }
        tick()
        expect()
        restart()
        expect()
        claude("PermissionRequest", "b", folder: "/work/b", tool: "Bash", input: "ls", pid: getpid()); tick()
        expect("b: needsYou (Allow Bash: ls?)")
        claude("Stop", "c", folder: "/work/c", pid: getpid()); tick()
        expect("b: needsYou (Allow Bash: ls?)")
        claude("UserPromptSubmit", "a", folder: "/work/a", ask: "One more", pid: getpid()); tick()
        expect("a: working", "b: needsYou (Allow Bash: ls?)")
    }

    // MARK: Accounts

    // Codex reported a session but no limits yet. You quit AgentSignal and open it again.
    func test_aCodexAccountWithoutLimitsIsStillThereAfterARestart() {
        XCTExpectFailure("Known issue 37: Codex accounts without a plan, or added by hand, disappear at every restart")
        codexLogin("you@example.com", plan: "plus")
        codex("UserPromptSubmit", ask: "Add refunds", pid: getpid()); tick()
        XCTAssertEqual(store.usageAccounts.filter { $0.agent == .codex }.map(\.email), ["you@example.com"])
        restart()
        XCTAssertEqual(store.usageAccounts.filter { $0.agent == .codex }.map(\.email), ["you@example.com"])
        XCTAssertNotNil(store.account(card("x1")?.accountID), "the card's Account is empty")
    }

    // You add a second Codex login by hand and name it. It has to be there tomorrow.
    func test_aCodexAccountYouAddedIsStillThereAfterARestart() {
        XCTExpectFailure("Known issue 37: Codex accounts without a plan, or added by hand, disappear at every restart")
        store.update(Account(agent: .codex, label: "Client work", configDir: Paths.home + "/.codex-client"))
        tick()
        XCTAssertEqual(store.usageAccounts.map(\.label), ["Client work"])
        restart()
        XCTAssertEqual(store.usageAccounts.map(\.label), ["Client work"])
    }

    /// What Claude Code's status line hands over.
    private func limits(_ used: Int) {
        let at = Int(Date().timeIntervalSince1970)
        appendRaw(Data(#"{"agent":"claude","event":"StatusLine","time":\#(at),"configDir":"\#(Paths.home)/.claude","payload":{"rate_limits":{"five_hour":{"used_percentage":\#(used),"resets_at":\#(at + 7200)}}}}"#.utf8))
    }
}
