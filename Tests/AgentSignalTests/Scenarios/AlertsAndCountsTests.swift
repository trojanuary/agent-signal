import Observation
import XCTest
@testable import AgentSignal

/// What asks for your attention, followed over time: the menu bar number, blue dots, snoozing,
/// the two-day reminder and the Attention alerts.
@MainActor
final class AlertsAndCountsTests: ReplayTestCase {

    private let day = 24.0 * 60   // in minutes

    // Another run's list of connected agents would add "isn't connected" alerts to the counts here.
    override func setUp() {
        super.setUp()
        ["connectedAgents", "codexApprovals"].forEach(UserDefaults.standard.removeObject)
    }

    private func openPopover() { store.unread = [] }   // what PopoverView does when it appears
    private func alerts(_ prefix: String) -> Int { store.attention.filter { $0.id.hasPrefix(prefix) }.count }
    private func limit(_ used: Double, resets: Date) {
        if store.data.accounts.isEmpty { store.data.accounts = [Account(agent: .claude, configDir: Paths.home + "/.claude")] }
        store.data.accounts[0].usage = [UsageWindow(name: "Weekly", usedPercent: used, resetsAt: resets)]
    }
    /// A session that was used and ended this many minutes ago.
    private func ended(_ id: String, minutesAgo: Double) {
        claude("UserPromptSubmit", id, folder: "/work/" + id, ask: "Fix " + id, minutesAgo: minutesAgo + 5)
        claude("SessionEnd", id, folder: "/work/" + id, minutesAgo: minutesAgo)
    }

    // You deny a command in the terminal, Claude answers without it and ends the turn: you're told.
    func test_turnThatEndsAfterADeniedPermissionSaysItFinished() {
        XCTExpectFailure("Known issue 5: No Finished alert when a turn ends right after a permission request")
        claude("UserPromptSubmit", ask: "Clean the build"); tick()
        claude("PreToolUse", tool: "Bash", input: "rm -rf build"); tick()
        claude("PermissionRequest", tool: "Bash", input: "rm -rf build"); tick()
        expect("app: needsYou (Allow Bash: rm -rf build?)")
        openPopover()   // you look, then deny it in the terminal and walk away
        tick(); tick()
        claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"], "finished while you were away")
    }

    // You allow a command, it fails (no PostToolUse for a failed tool), Claude sums up and ends: you're told.
    func test_turnThatEndsAfterAnAllowedCommandFailedSaysItFinished() {
        XCTExpectFailure("Known issue 5: No Finished alert when a turn ends right after a permission request")
        claude("UserPromptSubmit", ask: "Run the tests"); tick()
        claude("PreToolUse", tool: "Bash", input: "npm test"); tick()
        claude("PermissionRequest", tool: "Bash", input: "npm test"); tick()
        openPopover()
        tick(); tick()   // allowed in the terminal; npm test fails
        claude("Stop"); tick()
        expect("app: finished")
        XCTAssertEqual(store.unread, ["s1"])
    }

    // Hide "login expired", log in again, weeks later it expires again: the alert is back.
    func test_hiddenLoginAlertComesBackWhenItExpiresAgain() {
        XCTExpectFailure("Known issue 21: Sign-in, login, hook approval and stopped-session alerts never return once hidden")
        let home = Paths.home + "/.codex"
        store.signInNeeded = [home]
        XCTAssertEqual(alerts("login "), 1)
        store.hideAttention(store.attention.first { $0.id.hasPrefix("login ") }!)
        restart()
        store.signInNeeded = [home]; tick()
        XCTAssertEqual(alerts("login "), 0, "still the same expiry")
        store.signInNeeded = []; tick()   // codex login
        XCTAssertEqual(alerts("login "), 0)
        letTimePass(hours: 30 * 24)
        store.signInNeeded = [home]; tick()
        XCTAssertEqual(alerts("login "), 1, "it expired again")
        XCTAssertEqual(store.menuBarCount(), 1)
    }

    // Hide "Claude Code's sign-in has expired", sign in, it expires again: the alert is back.
    func test_hiddenClaudeSignInAlertComesBackTheNextTime() {
        XCTExpectFailure("Known issue 21: Sign-in, login, hook approval and stopped-session alerts never return once hidden")
        store.claudeSignInExpired = true
        store.hideAttention(store.attention.first { $0.id == "claude sign-in" }!)
        XCTAssertEqual(store.menuBarCount(), 0)
        store.claudeSignInExpired = false; tick()   // you ran claude, usage updates again
        restart(); letTimePass(hours: 14 * 24)
        store.claudeSignInExpired = true; tick()
        XCTAssertEqual(alerts("claude sign-in"), 1)
    }

    // Hide "Codex hooks aren't approved", approve them, the app moves so they need approval again: you're told.
    func test_hiddenCodexApprovalAlertComesBackWhenHooksChange() throws {
        XCTExpectFailure("Known issue 21: Sign-in, login, hook approval and stopped-session alerts never return once hidden")
        let home = Paths.home + "/.codex", running = HookInstaller.runningExecutable
        ["codexApprovals", "connectedAgents"].forEach(UserDefaults.standard.removeObject)
        defer {
            HookInstaller.runningExecutable = running
            ["codexApprovals", "connectedAgents"].forEach(UserDefaults.standard.removeObject)
        }
        func approve(_ hash: String) {
            let entries = ["pre_tool_use", "stop"].map { "[hooks.state.\"\(home)/hooks.json:\($0):0:0\"]\ntrusted_hash = \"sha256:\(hash)-\($0)\"\n" }
            TestEnv.write(entries.joined(separator: "\n"), to: home + "/config.toml")
        }
        TestEnv.write("{}", to: home + "/auth.json")
        HookInstaller.runningExecutable = "/Old/AgentSignal.app/Contents/MacOS/AgentSignal"
        try HookInstaller.install(.codex)
        XCTAssertEqual(alerts("approve "), 1)
        store.hideAttention(store.attention.first { $0.id.hasPrefix("approve ") }!)   // "later"
        approve("old"); tick()
        XCTAssertEqual(alerts("approve "), 0)
        restart()
        try HookInstaller.uninstall(.codex)
        HookInstaller.runningExecutable = "/New/AgentSignal.app/Contents/MacOS/AgentSignal"
        try HookInstaller.install(.codex); tick()
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [home])
        XCTAssertEqual(alerts("approve "), 1, "Codex won't run the new hooks: no statuses until you approve")
    }

    // Snooze a limit alert; the next reading puts the reset a few seconds later, past the hour: still snoozed.
    func test_snoozedLimitAlertStaysSnoozedWhenTheResetTimeWobbles() {
        XCTExpectFailure("Known issue 33: The same limit alerts again, or loses its snooze, when its reset time moves a little")
        let hour = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 86400)
        limit(91, resets: hour - 0.5); tick()
        XCTAssertEqual(store.menuBarCount(), 1)
        store.snooze(Store.snoozeKey(store.attention[0]), until: Date() + 4 * 3600)
        XCTAssertEqual(store.menuBarCount(), 0)
        restart()
        XCTAssertEqual(store.menuBarCount(), 0)
        limit(92, resets: hour); tick()   // the same window, read from another source
        XCTAssertEqual(store.menuBarCount(), 0, "you snoozed this for 4 hours")
    }

    // The same limit window read three minutes apart from two sources pops up once.
    func test_limitPopupIsSentOnceWhenTwoSourcesDisagreeByMinutes() {
        XCTExpectFailure("Known issue 33: The same limit alerts again, or loses its snooze, when its reset time moves a little")
        UserDefaults.standard.removeObject(forKey: "limitAlertsSent")
        let reset = Date() + 2 * 86400
        limit(88, resets: reset); tick()
        limit(89, resets: reset + 180); tick()
        limit(90, resets: reset); tick()
        limit(91, resets: reset + 180); tick()
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "limitAlertsSent")?.count, 1)
    }

    // Hide the stopped line, resume that session, it stops again and lies 2 days: the line is back.
    func test_stoppedLineComesBackWhenAHiddenSessionStopsAgain() {
        XCTExpectFailure("Known issue 21: Sign-in, login, hook approval and stopped-session alerts never return once hidden")
        ended("api", minutesAgo: 6 * day); tick()
        XCTAssertEqual(alerts("stopped"), 1)
        store.hideAttention(store.attention[0]); tick()
        XCTAssertEqual(alerts("stopped"), 0)
        claude("UserPromptSubmit", "api", folder: "/work/api", ask: "One more thing", minutesAgo: 4 * day); tick()
        expect("api: working")
        claude("SessionEnd", "api", folder: "/work/api", minutesAgo: 3 * day); tick()
        expect("api: stopped")
        XCTAssertEqual(alerts("stopped"), 1, "it stopped again, 3 days ago")
    }

    // Two sessions passed two days, one pop-up. Hiding the newer card doesn't pop up again for the older one.
    func test_hidingAStoppedCardDoesNotRepeatTheReminder() {
        XCTExpectFailure("Known issue 35: The stopped-sessions reminder repeats or loses its snooze when one card goes")
        ended("api", minutesAgo: 5 * day); ended("web", minutesAgo: 3 * day); tick()
        store.remindAboutStopped()
        let sent = UserDefaults.standard.integer(forKey: "stoppedReminder")
        restart(); store.remindAboutStopped()
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "stoppedReminder"), sent, "not again after a restart")
        store.setHidden(card("web")!, true); tick()
        store.remindAboutStopped()   // the next hour
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "stoppedReminder"), sent, "a new stamp is a new pop-up")
    }

    // Snooze the stopped line until tomorrow, then clear one of those cards: it stays snoozed.
    func test_snoozedStoppedLineStaysSnoozedWhenOneCardIsHidden() {
        XCTExpectFailure("Known issue 35: The stopped-sessions reminder repeats or loses its snooze when one card goes")
        ended("api", minutesAgo: 5 * day); ended("web", minutesAgo: 3 * day); tick()
        store.snooze(Store.snoozeKey(store.attention[0]), until: Date() + 20 * 3600)
        XCTAssertEqual(store.menuBarCount(), 0)
        restart()
        store.setHidden(card("web")!, true); tick()
        XCTAssertEqual(alerts("stopped"), 1)
        XCTAssertEqual(store.menuBarCount(), 0, "nothing new to tell you")
    }

    // A session reaches two days while the app sits idle: the menu bar is told to redraw its number.
    func test_menuBarRedrawsWhenAStoppedSessionReachesTwoDays() {
        XCTExpectFailure("Known issue 72: The menu bar number is late when a session reaches two days")
        ended("api", minutesAgo: 2 * day - 2.0 / 60); tick()
        XCTAssertEqual(store.menuBarCount(), 0)
        final class Flag: @unchecked Sendable { var set = false }
        let redraw = Flag()
        withObservationTracking { _ = store.menuBarCount() } onChange: { redraw.set = true }
        Thread.sleep(forTimeInterval: 3); tick(); tick()
        XCTAssertEqual(store.menuBarCount(), 1)
        XCTAssertTrue(redraw.set, "without a change the menu bar keeps showing no number")
    }

    // A card finishes, you hide it from the main window before opening the popover: no blue dot for nothing.
    func test_hiddenCardLeavesNoBlueDot() {
        XCTExpectFailure("Known issue 68: Hidden and removed cards leave a blue dot")
        claude("UserPromptSubmit", ask: "Add a test"); tick()
        claude("Stop"); tick()
        XCTAssertEqual(store.unread, ["s1"])
        store.setHidden(store.sessions[0], true); tick()
        expect()
        XCTAssertTrue(store.unread.isEmpty, "there is no card to look at")
    }

    // The same for a removed card and a hidden project.
    func test_removedCardAndHiddenProjectLeaveNoBlueDot() {
        XCTExpectFailure("Known issue 68: Hidden and removed cards leave a blue dot")
        claude("UserPromptSubmit", "a", folder: "/work/api", ask: "A"); claude("UserPromptSubmit", "b", folder: "/work/web", ask: "B"); tick()
        claude("Stop", "a", folder: "/work/api"); claude("PermissionRequest", "b", folder: "/work/web", tool: "Bash", input: "ls"); tick()
        XCTAssertEqual(store.unread, ["a", "b"])
        store.remove(card("a")!)
        store.setHidden(store.data.projects.first { $0.name == "web" }!, true); tick()
        expect()
        XCTAssertTrue(store.unread.isEmpty)
    }

    // Opening a finished session again and quitting without asking anything isn't "Stopped" news.
    func test_resumingAndQuittingWithoutAskingIsNotNews() {
        XCTExpectFailure("Known issue 69: Reopening a session and quitting it sends a Stopped alert")
        claude("UserPromptSubmit", ask: "Add a test"); tick()
        claude("Stop"); tick()
        claude("SessionEnd"); tick()
        openPopover(); letTimePass(hours: 20)
        claude("SessionStart", more: ["source": "resume"]); tick()
        claude("SessionEnd"); tick()
        expect("app: stopped")
        XCTAssertTrue(store.unread.isEmpty, "you opened and closed it yourself")
    }

    // Claude Code's sign-in ran out: one alert, not "has ended" and "has expired" both.
    func test_anEndedClaudeSignInIsOneAlert() {
        XCTExpectFailure("Known issue 70: One ended sign-in gives two alerts")
        store.claudeSignInEnds = Date() + 3600; tick()
        XCTAssertEqual(alerts("claude sign-in"), 1)
        store.claudeSignInEnds = Date() - 3600; tick()
        store.claudeSignInExpired = true; tick()   // the next live check is refused
        XCTAssertEqual(alerts("claude sign-in"), 1)
        XCTAssertEqual(store.menuBarCount(), 1)
    }

    // Snoozing late at night "until tomorrow morning" means the morning after you sleep.
    func test_snoozeTakenAfterMidnightEndsThisMorning() {
        XCTExpectFailure("Known issue 71: \"Until tomorrow morning\" after midnight lasts 32 hours")
        let calendar = Calendar.current
        let night = calendar.date(bySettingHour: 0, minute: 30, second: 0, of: Date())!
        let until = SnoozeButton.tomorrowMorning(now: night)
        XCTAssertLessThan(until.timeIntervalSince(night), 12 * 3600, "not 9 AM a day and a half later")
    }

    // Snooze a question, restart, hide the card, show it, night passes: snoozed until it runs out, then counted.
    func test_snoozedCardKeepsItsSnoozeThroughRestartHideAndShow() {
        claude("UserPromptSubmit", ask: "Deploy"); tick()
        claude("PermissionRequest", tool: "Bash", input: "deploy"); tick()
        store.snooze(Store.snoozeKey(store.sessions[0]), until: Date() + 10 * 3600)
        XCTAssertEqual(store.menuBarCount(), 0)
        restart(); tick()
        XCTAssertEqual(store.menuBarCount(), 0, "after a restart")
        store.setHidden(store.sessions[0], true); restart()
        XCTAssertEqual(store.menuBarCount(), 0)
        store.setHidden(store.hiddenSessions[0], false); tick()
        XCTAssertEqual(store.menuBarCount(), 0)
        letTimePass(hours: 11); tick()
        XCTAssertEqual(store.menuBarCount(), 1, "the snooze ran out overnight")
        XCTAssertTrue(store.snoozes.isEmpty)
    }

    // A snoozed card that goes on and then asks something else counts again at once.
    func test_snoozedCardThatAsksSomethingElseIsCountedAgain() {
        claude("UserPromptSubmit", ask: "Deploy", minutesAgo: 30); claude("PermissionRequest", tool: "Bash", input: "build", minutesAgo: 29); tick()
        store.snooze(Store.snoozeKey(store.sessions[0]), until: Date() + 3600)
        openPopover()
        claude("PostToolUse", tool: "Bash", input: "build"); tick()
        XCTAssertEqual(store.menuBarCount(), 0)
        claude("PreToolUse", tool: "Bash", input: "deploy"); claude("PermissionRequest", tool: "Bash", input: "deploy"); tick()
        XCTAssertEqual(store.menuBarCount(), 1)
        XCTAssertEqual(store.unread, ["s1"])
    }

    // A hidden project comes back for a question, and the number follows each step.
    func test_questionInAHiddenProjectIsCountedUntilAnswered() {
        codex("UserPromptSubmit", ask: "Migrate"); tick()
        store.setHidden(store.data.projects[0], true); tick()
        expect()
        codex("Stop"); tick()
        XCTAssertTrue(store.unread.isEmpty, "finishing in a hidden project stays quiet")
        codex("UserPromptSubmit", ask: "Again"); tick()
        store.setHidden(store.data.projects[0], true)
        codex("PermissionRequest", tool: "shell", input: "rm x"); tick()
        expect("app: needsYou (Allow shell: rm x?)")
        XCTAssertEqual(store.menuBarCount(), 1)
        codex("Interrupt"); tick()
        XCTAssertEqual(store.menuBarCount(), 0)
    }

    // A rate limit ends the turn, Claude resumes by itself and finishes: needs you, then a blue dot.
    func test_errorThenAutoResumeThenFinishIsCountedAndTold() {
        claude("UserPromptSubmit", ask: "Long job"); tick()
        claude("StopFailure", more: ["last_assistant_message": "Rate limit reached"]); tick()
        expect("app: needsYou (Rate limit reached)")
        XCTAssertEqual(store.menuBarCount(), 1)
        openPopover()
        claude("Notification", more: ["notification_type": "quota_auto_resume_fired"]); tick()
        XCTAssertEqual(store.menuBarCount(), 0)
        claude("Stop"); tick()
        XCTAssertEqual(store.unread, ["s1"])
    }

    // Several things at once: the number follows each one as it is snoozed, hidden, answered or reset.
    func test_menuBarNumberFollowsSeveralAlertsAtOnce() {
        claude("UserPromptSubmit", "a", folder: "/work/api", ask: "A"); claude("PermissionRequest", "a", folder: "/work/api", tool: "Bash", input: "ls"); tick()
        codex("UserPromptSubmit", ask: "B"); codex("PermissionRequest", tool: "shell", input: "make"); tick()
        limit(95, resets: Date() + 3600); ended("old", minutesAgo: 3 * day); tick()
        XCTAssertEqual(store.menuBarCount(), 4)
        store.snooze(Store.snoozeKey(card("a")!), until: Date() + 1800)
        store.hideAttention(store.attention.first { $0.id.hasPrefix("usage") }!)
        XCTAssertEqual(store.menuBarCount(), 2)
        store.showLongStopped()
        XCTAssertEqual(store.markedStopped, ["old"])
        store.hideLongStopped(); tick()
        XCTAssertEqual(store.menuBarCount(), 1)
        codex("PostToolUse", tool: "shell", input: "make"); tick()
        XCTAssertEqual(store.menuBarCount(), 0)
        restart(); letTimePass(hours: 1); tick()
        XCTAssertEqual(store.menuBarCount(), 1, "only the snoozed card is back")
    }

    // Two sessions reach two days one after the other: one line, and a fresh pop-up for the second.
    func test_secondSessionReachingTwoDaysUpdatesTheLineAndPopsUpAgain() {
        ended("api", minutesAgo: 3 * day); ended("web", minutesAgo: 1 * day); tick()
        store.remindAboutStopped()
        let first = UserDefaults.standard.integer(forKey: "stoppedReminder")
        store.hideAttention(store.attention[0]); restart(); tick()
        XCTAssertEqual(alerts("stopped"), 0)
        letTimePass(hours: 25); tick()
        XCTAssertEqual(store.attention.first?.text, "2 sessions stopped for 2+ days")
        store.remindAboutStopped()
        XCTAssertNotEqual(UserDefaults.standard.integer(forKey: "stoppedReminder"), first)
        store.hideLongStopped(); tick()
        expect()
        XCTAssertEqual(store.menuBarCount(), 0)
    }
}
