import XCTest
@testable import AgentSignal

/// Claude's limits through a week: the status line of open terminals (each may be old), Claude Code's
/// saved copy in ~/.claude.json and the live answer (from a fake server) all feed the same bars.
@MainActor
final class ClaudeUsageTests: ReplayTestCase {
    private let hour = 3600.0, day = 86400.0

    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            UserDefaults.standard.set(true, forKey: "setupDone")
            UserDefaults.standard.removeObject(forKey: "liveClaudeUsageOptIn")
            Online.offline = false
            Online.lastRequest = [:]
            Online.backoffUntil = [:]
            FakeServer.reset()
            Online.session = Online.makeSession(protocols: [FakeServer.self])
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            Online.session.invalidateAndCancel()
            Online.session = Online.makeSession()
            ["setupDone", "liveClaudeUsageOptIn"].forEach(UserDefaults.standard.removeObject)
        }
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        super.tearDown()
    }

    // MARK: The three sources

    /// A reset time this many hours from now, on a whole second.
    private func inHours(_ h: Double) -> Int { Int(Date().timeIntervalSince1970 + h * hour) }

    /// One status line render of a terminal. `five` and `week` are (percent, reset time).
    private func statusLine(five: (Double, Int)? = nil, week: (Double, Int)? = nil, folder: String = ".claude", minutesAgo: Double = 0) {
        var limits: [String: JSONValue] = [:]
        for (key, w) in [("five_hour", five), ("seven_day", week)] {
            if let w { limits[key] = .object(["used_percentage": .number(w.0), "resets_at": .number(Double(w.1))]) }
        }
        let event = HookEvent(agent: .claude, event: "StatusLine", time: Date() - minutesAgo * 60,
                              payload: ["rate_limits": .object(limits)], configDir: Paths.home + "/" + folder)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        appendRaw(try! encoder.encode(event))
    }

    private func iso(_ time: Double) -> String { ISO8601DateFormatter.withFractions.string(from: Date(timeIntervalSince1970: time)) }

    private func json(_ percent: Double, _ resets: Int?, offset: Double = 0) -> String {
        #"{"utilization":\#(percent),"resets_at":\#(resets.map { "\"\(iso(Double($0) + offset))\"" } ?? "null")}"#
    }

    /// Claude Code's saved copy of the limits, fetched this long ago.
    private func savedCopy(_ utilization: String, minutesAgo: Double) {
        let ms = (Date().timeIntervalSince1970 - minutesAgo * 60) * 1000
        TestEnv.write(#"{"cachedUsageUtilization":{"fetchedAtMs":\#(ms),"utilization":{\#(utilization)}}}"#, to: Paths.home + "/.claude.json")
    }

    private func login(expiresIn seconds: Double = 3600) {
        let expires = Int((Date().timeIntervalSince1970 + seconds) * 1000)
        TestEnv.write(#"{"claudeAiOauth":{"accessToken":"fake","expiresAt":\#(expires)}}"#, to: Paths.home + "/.claude/.credentials.json")
    }

    /// The ↻ button (or the 10-minute check), answered by the fake server. Waits for the answer.
    private func live(_ utilization: String, status: Int = 200) {
        FakeServer.routes["/api/oauth/usage"] = (status, "{\(utilization)}")
        Online.lastRequest = [:]
        let before = claudeAccount?.usageUpdated, asked = FakeServer.requests.count
        store.fetchLiveClaudeUsage(now: true)
        let end = Date().addingTimeInterval(5)
        while Date() < end, FakeServer.requests.count == asked || (status == 200 && claudeAccount?.usageUpdated == before) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    // MARK: What you see

    private var claudeAccount: Account? { store.data.accounts.first { $0.agent == .claude && $0.configDir == Paths.home + "/.claude" } }

    /// The bars on the default folder's card, in the order drawn.
    private var bars: [String] { (claudeAccount?.currentUsage ?? []).map { "\($0.name) \(Int($0.usedPercent.rounded()))%" } }

    private func bar(_ name: String) -> UsageWindow? { claudeAccount?.currentUsage.first { $0.name == name } }

    /// The pop-ups sent so far, as "full Weekly" (85%) or "pace 5-hour" (going fast).
    private var popups: [String] {
        (UserDefaults.standard.stringArray(forKey: "limitAlertsSent") ?? []).map { key in
            let parts = key.split(separator: " ")
            return "\(parts[0]) " + parts.dropFirst(2).dropLast().joined(separator: " ")
        }
    }

    private var limitLines: [String] { store.attention.filter { $0.id.hasPrefix("usage ") }.map { $0.text.replacingOccurrences(of: "Claude · Personal: ", with: "") } }

    private var minutesOld: Double { -(claudeAccount?.usageAsOf?.timeIntervalSinceNow ?? -999_999) / 60 }

    // MARK: Stories

    // A 5-hour window: quiet start, going fast, 85%, restarts, reset, next window. Pace, "out in" and one pop-up each per window.
    func test_aFiveHourWindowFromStartToNextWindow() {
        let first = inHours(4.75)
        statusLine(five: (20, first)); tick()
        XCTAssertEqual(popups, [], "a quarter hour in: too early to say")
        XCTAssertNil(bar("5-hour")?.runsOut())
        letTimePass(hours: 1.75)   // 2 hours in, 3 left
        statusLine(five: (60, first - Int(1.75 * hour))); tick()
        XCTAssertEqual(popups, ["pace 5-hour"])
        XCTAssertEqual(bar("5-hour")?.evenPace() ?? 0, 0.4, accuracy: 0.01)
        XCTAssertEqual(bar("5-hour")?.runsOut()?.timeIntervalSinceNow ?? 0, 80 * 60, accuracy: 15, "out in 1h 20m")
        restart(); tick()
        XCTAssertEqual(popups, ["pace 5-hour"], "once per window")
        statusLine(five: (88, first - Int(1.75 * hour))); tick(); tick()
        XCTAssertEqual(popups, ["pace 5-hour", "full 5-hour"])
        XCTAssertEqual(limitLines, ["5-hour 88% used"])
        restart(); tick()
        XCTAssertEqual(popups, ["pace 5-hour", "full 5-hour"])
        letTimePass(hours: 3.5)
        tick()
        XCTAssertEqual(bars, [])
        XCTAssertEqual(limitLines, [])
        statusLine(five: (90, inHours(4))); tick()
        XCTAssertEqual(popups, ["pace 5-hour", "full 5-hour", "full 5-hour"])
        XCTAssertEqual(limitLines, ["5-hour 90% used"])
    }

    // Hide the 85% line, more readings and a restart, then the next week's window asks again.
    func test_aHiddenLimitStaysHiddenUntilTheNextWindow() {
        let reset = inHours(30)
        statusLine(week: (86, reset)); tick()
        store.hideAttention(store.attention.first { $0.id.hasPrefix("usage ") }!)
        statusLine(week: (93, reset)); tick()
        XCTAssertEqual(limitLines, [])
        login()
        live(#""seven_day":\#(json(97, reset, offset: -0.3))"#); tick()
        restart(); tick()
        XCTAssertEqual(limitLines, [])
        XCTAssertEqual(popups, ["full Weekly"])
        letTimePass(hours: 31)
        statusLine(week: (87, inHours(160))); tick()
        XCTAssertEqual(limitLines, ["Weekly 87% used"])
        XCTAssertEqual(popups, ["full Weekly", "full Weekly"])
    }

    // Two terminals take turns: the idle one repeats lower numbers, then an earlier window.
    func test_anIdleTerminalNeverLowersTheBars() {
        let five = inHours(2), week = inHours(90)
        statusLine(five: (30, five), week: (40, week)); tick()
        statusLine(five: (55, five), week: (44, week)); tick()
        statusLine(five: (30, five), week: (40, week)); tick()
        XCTAssertEqual(bars, ["5-hour 55%", "Weekly 44%"])
        statusLine(five: (99, inHours(-3)), week: (40, week)); tick()
        XCTAssertEqual(bars, ["5-hour 55%", "Weekly 44%"])
        restart(); tick()
        XCTAssertEqual(bars, ["5-hour 55%", "Weekly 44%"])
        XCTAssertEqual(popups, [])
    }

    // The 5-hour window ends while the weekly one goes on; a new 5-hour window starts from the status line.
    func test_fiveHourGoneButWeeklyStaysThenANewFiveHourStarts() {
        login()
        let week = inHours(100)
        statusLine(five: (70, inHours(1)), week: (20, week)); tick()
        letTimePass(hours: 2)
        tick()
        XCTAssertEqual(bars, ["Weekly 20%"])
        live(#""five_hour":null,"seven_day":\#(json(21, week - Int(2 * hour)))"#); tick()
        XCTAssertEqual(bars, ["Weekly 21%"])
        restart(); tick()
        statusLine(five: (3, inHours(5)), week: (22, week - Int(2 * hour))); tick()
        XCTAssertEqual(Set(bars), ["5-hour 3%", "Weekly 22%"])
    }

    // After the 5-hour line went away and came back, it is still drawn first.
    func test_fiveHourComesBackAboveWeekly() {
        XCTExpectFailure("Known issue 65: The 5-hour bar moves below Weekly after it was away")
        login()
        let week = inHours(100)
        live(#""five_hour":null,"seven_day":\#(json(21, week)),"seven_day_opus":\#(json(5, week))"#)
        if claudeAccount == nil { store.discoverAccounts(); live(#""five_hour":null,"seven_day":\#(json(21, week)),"seven_day_opus":\#(json(5, week))"#) }
        statusLine(five: (3, inHours(5)), week: (22, week)); tick()
        XCTAssertEqual(bars, ["5-hour 3%", "Weekly 22%", "Weekly Opus 5%"])
    }

    // Model weeklies come with the live answer, survive status lines and restarts, and go when the answer drops them.
    func test_modelWeekliesComeAndGo() {
        login(); store.discoverAccounts()
        let five = inHours(3), week = inHours(60)
        live(#""five_hour":\#(json(10, five)),"seven_day":\#(json(50, week)),"seven_day_opus":\#(json(90, week)),"limits":[{"kind":"weekly_scoped","percent":30,"resets_at":"\#(iso(Double(week)))","scope":{"model":{"display_name":"Fable"}}}]"#); tick()
        XCTAssertEqual(bars, ["5-hour 10%", "Weekly 50%", "Weekly Opus 90%", "Weekly Fable 30%"])
        XCTAssertEqual(popups, ["full Weekly Opus"])
        statusLine(five: (12, five), week: (51, week)); tick()
        restart(); tick()
        XCTAssertEqual(bars, ["5-hour 12%", "Weekly 51%", "Weekly Opus 90%", "Weekly Fable 30%"])
        live(#""five_hour":\#(json(14, five)),"seven_day":\#(json(52, week))"#); tick()
        XCTAssertEqual(bars, ["5-hour 14%", "Weekly 52%"])
        XCTAssertEqual(limitLines, [])
        live(#""five_hour":\#(json(15, five)),"seven_day":\#(json(53, week)),"seven_day_opus":\#(json(91, week))"#); tick()
        XCTAssertEqual(popups, ["full Weekly Opus"], "same window: no second pop-up")
    }

    // The saved copy only wins when it is newer than what the card shows, also after a restart.
    func test_anOlderSavedCopyNeverReplacesNewerNumbers() {
        let week = inHours(50)
        statusLine(week: (60, week)); tick()
        savedCopy(#""seven_day":\#(json(30, week))"#, minutesAgo: 120); tick()
        XCTAssertEqual(bars, ["Weekly 60%"])
        restart(); tick()
        XCTAssertEqual(bars, ["Weekly 60%"])
        letTimePass(hours: 3)
        savedCopy(#""five_hour":\#(json(8, inHours(4))),"seven_day":\#(json(66, week - Int(3 * hour)))"#, minutesAgo: 10); tick()
        XCTAssertEqual(bars, ["5-hour 8%", "Weekly 66%"])
        XCTAssertEqual(minutesOld, 10, accuracy: 1)
    }

    // AgentSignal was closed: a status line from 5 hours ago waits in the queue, the saved copy is 1 hour old.
    func test_aStatusLineQueuedWhileClosedIsNotTreatedAsNew() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        let week = inHours(50)
        statusLine(week: (20, week)); tick()
        letTimePass(hours: 6)
        store.save()
        statusLine(week: (35, week - Int(6 * hour)), minutesAgo: 300)
        savedCopy(#""seven_day":\#(json(80, week - Int(6 * hour)))"#, minutesAgo: 60)
        restart(); tick()
        XCTAssertEqual(bars, ["Weekly 80%"], "the newest reading wins")
        XCTAssertGreaterThan(minutesOld, 55, "and it says how old it is")
    }

    // A terminal repeats what the card already shows; the newer, higher saved copy must still be read.
    func test_aRepeatedStatusLineDoesNotHideANewerSavedCopy() {
        XCTExpectFailure("Known issue 30: A terminal that repeats old numbers hides newer ones, so an 85% alert is missed")
        let week = inHours(50)
        statusLine(week: (50, week)); tick()
        letTimePass(hours: 3)
        savedCopy(#""seven_day":\#(json(88, week - Int(3 * hour)))"#, minutesAgo: 2)   // the Claude app used a lot
        statusLine(week: (50, week - Int(3 * hour)))                                    // an idle terminal redraws
        tick(); tick()
        XCTAssertEqual(bars, ["Weekly 88%"])
        XCTAssertEqual(popups, ["full Weekly"])
    }

    // You upgrade your plan: the live answer drops to 30%, then a terminal that sat idle redraws its old 91%.
    func test_anIdleTerminalDoesNotUndoALowerLiveAnswer() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        login()
        let week = inHours(50)
        statusLine(week: (91, week)); tick()
        live(#""seven_day":\#(json(30, week))"#); tick()
        XCTAssertEqual(bars, ["Weekly 30%"])
        XCTAssertEqual(limitLines, [])
        statusLine(week: (91, week)); tick()
        XCTAssertEqual(bars, ["Weekly 30%"])
        XCTAssertEqual(limitLines, [])
    }

    // Limits are reset early: live says 5-hour is unused. An idle terminal still holds 95% of the old window.
    func test_anEarlyResetIsNotUndoneByAnIdleTerminal() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        login()
        let five = inHours(3), week = inHours(50)
        statusLine(five: (95, five), week: (40, week)); tick()
        live(#""five_hour":\#(json(0, nil)),"seven_day":\#(json(0, week))"#); tick()
        XCTAssertEqual(bars, ["5-hour 0%", "Weekly 0%"])
        statusLine(five: (95, five), week: (40, week)); tick()
        XCTAssertEqual(bars, ["5-hour 0%", "Weekly 0%"])
    }

    // Live shows an unused 5-hour line (0%, no reset). A terminal idle since yesterday redraws its ended window.
    func test_anEndedWindowFromAnIdleTerminalDoesNotRemoveTheFiveHourLine() {
        XCTExpectFailure("Known issue 34: Old limits from an idle terminal or a closed app replace newer ones")
        login()
        let week = inHours(50)
        statusLine(week: (40, week)); tick()
        live(#""five_hour":\#(json(0, nil)),"seven_day":\#(json(41, week))"#); tick()
        XCTAssertEqual(bars, ["5-hour 0%", "Weekly 41%"])
        statusLine(five: (77, inHours(-20)), week: (30, week)); tick()
        XCTAssertEqual(bars, ["5-hour 0%", "Weekly 41%"])
    }

    // Sign-in expires, is renewed, is refused by Anthropic, renewed again: the card says so only while true.
    func test_signInExpiredAndRenewed() {
        store.discoverAccounts()
        if claudeAccount == nil { statusLine(week: (10, inHours(50))); tick() }
        login(expiresIn: -60)
        store.fetchLiveClaudeUsage(now: true)
        XCTAssertTrue(store.claudeSignInExpired)
        XCTAssertTrue(FakeServer.requests.isEmpty)
        login()
        live(#""seven_day":\#(json(12, inHours(50)))"#)
        XCTAssertFalse(store.claudeSignInExpired)
        live("", status: 401)
        XCTAssertTrue(store.claudeSignInExpired)
        XCTAssertEqual(bars, ["Weekly 12%"], "the last numbers stay")
        live(#""seven_day":\#(json(13, inHours(50)))"#)
        XCTAssertFalse(store.claudeSignInExpired)
        XCTAssertFalse(store.attention.contains { $0.id == "claude sign-in" })
    }

    // Sign-in expired, then you turn Live Claude usage off: the warning about it can't stay forever.
    func test_turningLiveUsageOffClearsTheExpiredWarning() {
        XCTExpectFailure("Known issue 67: The sign-in warning stays after live usage is turned off")
        statusLine(week: (10, inHours(50))); tick()
        login(expiresIn: -60)
        store.fetchLiveClaudeUsage(now: true)
        UserDefaults.standard.set(false, forKey: "liveClaudeUsageOptIn")
        login()
        store.refreshUsageNow(.claude); tick()
        XCTAssertFalse(store.claudeSignInExpired)
    }

    // A second config folder has its own card, bars and pop-ups; removing it keeps it away.
    func test_aSecondConfigFolderStaysSeparate() {
        let week = inHours(50)
        statusLine(week: (20, week)); statusLine(week: (90, week), folder: ".claude-work"); tick()
        XCTAssertEqual(bars, ["Weekly 20%"])
        XCTAssertEqual(store.usageAccounts.count, 2)
        XCTAssertEqual(popups, ["full Weekly"])
        savedCopy(#""seven_day":\#(json(33, week))"#, minutesAgo: -1); tick()
        let work = store.data.accounts.first { $0.configDir.hasSuffix("work") }!
        XCTAssertEqual(work.usage.map(\.usedPercent), [90], "the saved copy is the default folder's")
        store.remove(work)
        statusLine(week: (92, week), folder: ".claude-work"); tick()
        restart(); tick()
        XCTAssertEqual(store.usageAccounts.map(\.configDir), [Paths.home + "/.claude"])
        XCTAssertEqual(bars, ["Weekly 33%"])
        XCTAssertEqual(popups, ["full Weekly"])
    }

    // CLAUDE_CONFIG_DIR written with a trailing slash is still the same folder, so one card.
    func test_aConfigFolderWithATrailingSlashIsNotASecondCard() {
        XCTExpectFailure("Known issue 66: A config folder written with a slash at the end becomes a second account")
        let week = inHours(50)
        statusLine(week: (20, week)); tick()
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = Paths.home + "/.claude/"
        runBinary(["statusline"], stdin: #"{"session_id":"s","rate_limits":{"seven_day":{"used_percentage":21,"resets_at":\#(week)}}}"#,
                  environment: environment)
        tick()
        XCTAssertEqual(store.usageAccounts.count, 1)
    }

    // 85% pop-ups off while the limit fills, then on again: one pop-up for the window, none for the next if off.
    func test_turningLimitPopUpsOffAndOn() {
        let week = inHours(50)
        UserDefaults.standard.set(false, forKey: "limitAlerts")
        statusLine(week: (90, week)); tick()
        XCTAssertEqual(popups, [])
        XCTAssertEqual(limitLines, ["Weekly 90% used"])
        UserDefaults.standard.set(true, forKey: "limitAlerts")
        restart(); tick(); tick()
        XCTAssertEqual(popups, ["full Weekly"])
    }

    // The status line reports fractions; the card and the alert line should show the same number.
    func test_theAlertShowsTheSamePercentAsTheBar() {
        XCTExpectFailure("Known issue 64: An alert and its bar can differ by 1%")
        statusLine(week: (90.7, inHours(50))); tick()
        XCTAssertEqual(bars, ["Weekly 91%"])
        XCTAssertEqual(limitLines, ["Weekly 91% used"])
    }

    // With live usage off, after an extra-usage grant the terminal you use reports less, and the bar follows it.
    func test_withOnlyTheStatusLineAGrantLowersTheBar() {
        XCTExpectFailure("Known issue 80: With live usage off, a lower number from the terminal you use doesn't lower the bar")
        UserDefaults.standard.set(false, forKey: "liveClaudeUsageOptIn")
        let five = inHours(3)
        statusLine(five: (96, five)); tick()
        letTimePass(hours: 0.5)
        statusLine(five: (40, five - 1800)); tick()
        statusLine(five: (42, five - 1800)); tick()
        XCTAssertEqual(bars, ["5-hour 42%"])
    }
}
