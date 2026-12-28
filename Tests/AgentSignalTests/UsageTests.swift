import XCTest
@testable import AgentSignal

/// Codex limits from rollout logs, and which login (email, plan) an account is.
@MainActor
final class UsageTests: AgentSignalTestCase {
    let now = Date()

    private func rolloutLine(primary: String?, secondary: String?, plan: String = "pro", daysAgo: Double = 0) -> String {
        """
        {"timestamp":"\(isoTime(in: -daysAgo * 86400))","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":\(primary ?? "null"),"secondary":\(secondary ?? "null"),"plan_type":"\(plan)"}}}
        """
    }

    private func window(_ used: Double, minutes: Int, resetsIn: TimeInterval) -> String {
        #"{"used_percent":\#(used),"window_minutes":\#(minutes),"resets_at":\#(Int(now.timeIntervalSince1970 + resetsIn))}"#
    }

    func test_U01_weeklyOnlyPlanAsCodexWritesItToday() throws {
        let text = rolloutLine(primary: window(40, minutes: 10080, resetsIn: 5 * 86400), secondary: nil, plan: "self_serve_business_prolite")
        let parsed = try XCTUnwrap(Store.parseCodexLimits(text, now: now))
        XCTAssertEqual(parsed.windows.map(\.name), ["Weekly"])
        XCTAssertEqual(parsed.windows.first?.usedPercent, 40)
        XCTAssertEqual(parsed.plan, "Business Prolite")
        XCTAssertNotNil(parsed.asOf)
    }

    func test_U02_fiveHourAndWeeklyShowFiveHourFirst() throws {
        let text = rolloutLine(primary: window(12, minutes: 300, resetsIn: 3600), secondary: window(55, minutes: 10080, resetsIn: 86400))
        let parsed = try XCTUnwrap(Store.parseCodexLimits(text, now: now))
        XCTAssertEqual(parsed.windows.map(\.name), ["5-hour", "Weekly"])
        XCTAssertEqual(parsed.windows.map(\.usedPercent), [12, 55])
    }

    func test_U03_windowsThatAlreadyResetAreNotShownAsZero() throws {
        let text = rolloutLine(primary: window(1, minutes: 300, resetsIn: -86400), secondary: window(10, minutes: 10080, resetsIn: -3600))
        let parsed = try XCTUnwrap(Store.parseCodexLimits(text, now: now))
        XCTAssertTrue(parsed.windows.isEmpty, "old numbers must show as 'no recent use', not 0%")
    }

    func test_U04_olderFormatWithResetsInSeconds() throws {
        let text = rolloutLine(primary: #"{"used_percent":7,"window_minutes":300,"resets_in_seconds":600}"#, secondary: nil)
        let parsed = try XCTUnwrap(Store.parseCodexLimits(text, now: now))
        XCTAssertEqual(parsed.windows.first?.name, "5-hour")
        XCTAssertEqual(parsed.windows.first?.resetsAt?.timeIntervalSince(now) ?? 0, 600, accuracy: 1)
    }

    func test_U05_lastEntryWinsAndJunkIsIgnored() throws {
        let text = [
            "{partial line from the middle of the fi",
            rolloutLine(primary: window(10, minutes: 10080, resetsIn: 86400), secondary: nil),
            #"{"type":"response_item","payload":{"text":"hello"}}"#,
            rolloutLine(primary: window(20, minutes: 10080, resetsIn: 86400), secondary: nil),
            #"{"type":"event_msg","payload":{"type":"agent_message"}}"#,
        ].joined(separator: "\n")
        XCTAssertEqual(try XCTUnwrap(Store.parseCodexLimits(text, now: now)).windows.first?.usedPercent, 20)
        XCTAssertNil(Store.parseCodexLimits(#"{"type":"session_meta"}"#, now: now))
    }

    /// The first line of a rollout: which workspace it ran in.
    private func meta(_ workspace: String) -> String {
        #"{"type":"session_meta","payload":{"id":"x","creator_account_id":"\#(workspace)","base_instructions":{"text":"long"}}}"# + "\n"
    }

    func test_U06_oneCodexLoginWithTwoWorkspacesGivesTwoAccounts() throws {
        // Like your Mac: one ~/.codex login, switched between Business and Personal in the Codex app,
        // plus an old ~/.codex-work copy that hasn't been used recently.
        let home = TestEnv.home + "/.codex"
        TestEnv.write(#"{"tokens":{"id_token":"\#(fakeJWT(email: "me@example.com", plan: "pro"))"}}"#, to: home + "/auth.json")
        TestEnv.write(#"{"tokens":{}}"#, to: TestEnv.home + "/.codex-work/auth.json")
        TestEnv.write(meta("biz123") + rolloutLine(primary: window(40, minutes: 10080, resetsIn: 86400), secondary: nil,
                                                   plan: "self_serve_business_prolite", daysAgo: 1),
                      to: home + "/sessions/2026/12/05/rollout-biz.jsonl")
        TestEnv.write(meta("me456") + rolloutLine(primary: window(12, minutes: 10080, resetsIn: 86400), secondary: nil,
                                                  plan: "pro", daysAgo: 2),
                      to: home + "/sessions/2026/12/04/rollout-me.jsonl")

        let store = Store(live: false)
        store.discoverAccounts()

        let codex = store.data.accounts.filter { $0.agent == .codex }
        XCTAssertEqual(codex.count, 2, "one card per workspace; the unused ~/.codex-work gets none")
        let business = try XCTUnwrap(codex.first { $0.workspace == "plan:self_serve_business_prolite" })
        let personal = try XCTUnwrap(codex.first { $0.workspace == "plan:pro" })
        XCTAssertEqual(business.label, "Business")
        XCTAssertEqual(business.plan, "Business Prolite")
        XCTAssertEqual(business.usage.first?.usedPercent, 40)
        XCTAssertEqual(personal.label, "Personal")
        XCTAssertEqual(personal.usage.first?.usedPercent, 12)
        XCTAssertEqual(personal.plan, "Pro")
        XCTAssertEqual(business.email, "me@example.com")
    }

    func test_U22_changingPlansKeepsOneCodexAccount() throws {
        let home = TestEnv.home + "/.codex"
        TestEnv.write(#"{"tokens":{"id_token":"\#(fakeJWT(email: "me@example.com", plan: "prolite"))"}}"#, to: home + "/auth.json")
        TestEnv.write(rolloutLine(primary: window(95, minutes: 10080, resetsIn: 86400), secondary: nil, plan: "pro", daysAgo: 4),
                      to: home + "/sessions/2026/12/18/rollout-pro.jsonl")
        TestEnv.write(rolloutLine(primary: window(93, minutes: 10080, resetsIn: 86400), secondary: nil, plan: "prolite", daysAgo: 0),
                      to: home + "/sessions/2026/12/22/rollout-prolite.jsonl")

        let store = Store(live: false)
        store.discoverAccounts()
        let codex = store.data.accounts.filter { $0.agent == .codex }
        XCTAssertEqual(codex.map(\.plan), ["Prolite"])
        XCTAssertEqual(codex.first?.usage.first?.usedPercent, 93)
    }

    func test_U23_rowsLeftByEarlierPlansAreMergedAtLaunch() throws {
        func row(_ plan: String, label: String = "Personal", email: String = "me@example.com", daysAgo: Double) -> Account {
            var a = Account(agent: .codex, label: label, email: email, configDir: TestEnv.home + "/.codex")
            a.workspace = "plan:" + plan
            a.usageAsOf = now.addingTimeInterval(-daysAgo * 86400)
            return a
        }
        let business = row("self_serve_business_prolite", label: "Business", daysAgo: 6)
        let pro = row("pro", label: "Side projects", daysAgo: 4), free = row("free", daysAgo: 3), prolite = row("prolite", daysAgo: 0)
        let someoneElse = row("pro", email: "other@example.com", daysAgo: 5)
        let before = Store(live: false)
        before.data.accounts = [business, pro, free, prolite, someoneElse]
        before.data.sessions = [Session(id: "old", agent: .codex, accountID: pro.id, machine: "m", folder: "/w", title: "t")]
        before.save()

        let store = Store(live: false)
        XCTAssertEqual(store.data.accounts.map(\.id), [business.id, prolite.id, someoneElse.id], "one per login and workspace, with the newest numbers")
        XCTAssertEqual(store.data.sessions.first?.accountID, prolite.id, "its sessions move to the row that stays")
        XCTAssertEqual(store.account(prolite.id)?.label, "Side projects", "a label you typed is kept")
    }

    func test_U24_codexCloudTasksGoToTheWorkspaceSignedInToNow() {
        let home = TestEnv.home + "/.codex"
        TestEnv.write(#"{"tokens":{"id_token":"\#(fakeJWT(email: "me@example.com", plan: "pro"))"}}"#, to: home + "/auth.json")
        var business = Account(agent: .codex, label: "Business", email: "me@example.com", configDir: home)
        business.workspace = "plan:business"
        var personal = Account(agent: .codex, email: "me@example.com", configDir: home)
        personal.workspace = "plan:pro"
        let store = Store(live: false)
        store.data.accounts = [business, personal]
        store.syncCloud([Online.CloudSession(id: "task", title: "Fix it", repo: "me/app", status: .working, created: now, lastActivity: now)],
                        agent: .codex, home: home)
        XCTAssertEqual(store.data.sessions.first?.accountID, personal.id, "not just the first account of that folder")
    }

    func test_U25_the30DayLimitIsCalledMonthlyInLogsAndLive() {
        let log = rolloutLine(primary: window(5, minutes: 43200, resetsIn: 15 * 86400), secondary: nil, plan: "free")
        XCTAssertEqual(Store.parseCodexLimits(log, now: now)?.windows.map(\.name), ["Monthly"])
        let live: [String: Any] = ["rateLimits": ["primary": ["usedPercent": 5, "windowDurationMins": 43200], "planType": "free"]]
        XCTAssertEqual(Online.parseCodexLimits(live)?.windows.map(\.name), ["Monthly"])
        XCTAssertEqual(UsageWindow(name: "Monthly", usedPercent: 5, resetsAt: now.addingTimeInterval(15 * 86400)).evenPace(now: now) ?? 0, 0.5, accuracy: 0.001)
    }

    func test_U07_newestRolloutWithLimitsIsUsedEvenIfOlderFolder() throws {
        let home = TestEnv.home + "/.codex"
        TestEnv.write(#"{"tokens":{"id_token":"\#(fakeJWT(email: "me@example.com", plan: "pro"))"}}"#, to: home + "/auth.json")
        // A long session that started Dec 1 and is still being written, and a newer short one without limits.
        TestEnv.write(meta("w") + rolloutLine(primary: window(33, minutes: 10080, resetsIn: 86400), secondary: nil), to: home + "/sessions/2026/12/01/rollout-long.jsonl")
        Thread.sleep(forTimeInterval: 0.05)
        TestEnv.write(meta("w") + #"{"type":"turn_context"}"#, to: home + "/sessions/2026/12/05/rollout-short.jsonl")
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: home + "/sessions/2026/12/01/rollout-long.jsonl")

        let store = Store(live: false)
        store.discoverAccounts()
        XCTAssertEqual(store.data.accounts.first { $0.agent == .codex }?.usage.first?.usedPercent, 33)
    }

    func test_U08_claudeLoginIsReadFromItsLocalFile() {
        TestEnv.write(#"{"oauthAccount":{"emailAddress":"me@example.com","organizationType":"claude_max"}}"#, to: TestEnv.home + "/.claude.json")
        let login = LocalLogin.read(agent: .claude, configDir: TestEnv.home + "/.claude")
        XCTAssertEqual(login.email, "me@example.com")
        XCTAssertFalse(login.isBusiness)
    }

    func test_U09_antigravityLoginIsNeverRead() {
        // Even if a credentials file exists, AgentSignal must not open it.
        TestEnv.write(#"{"email":"secret@example.com"}"#, to: TestEnv.home + "/.gemini/oauth_creds.json")
        let login = LocalLogin.read(agent: .agy, configDir: TestEnv.home + "/.gemini")
        XCTAssertNil(login.email)
    }

    func test_U10_planNamesAreReadable() {
        XCTAssertEqual(Store.prettyPlan("self_serve_business_prolite"), "Business Prolite")
        XCTAssertEqual(Store.prettyPlan("pro"), "Pro")
    }

    /// A JWT whose middle part holds the email and plan, like Codex's id_token. Not signed.
    private func fakeJWT(email: String, plan: String) -> String {
        let claims = #"{"email":"\#(email)","https://api.openai.com/auth":{"chatgpt_plan_type":"\#(plan)"}}"#
        let body = Data(claims.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "eyJhbGciOiJub25lIn0.\(body).sig"
    }

    func test_U11_codexPlanDecidesBusinessOrPersonal() {
        XCTAssertTrue(Store.isBusinessPlan("Business Prolite"))
        XCTAssertTrue(Store.isBusinessPlan("Team"))
        XCTAssertFalse(Store.isBusinessPlan("Plus"))
        XCTAssertFalse(Store.isBusinessPlan("Pro"))
    }

    func test_U12_openingAnOldThreadDoesNotBringBackOldNumbers() throws {
        let home = TestEnv.home + "/.codex"
        TestEnv.write(#"{"tokens":{"id_token":"\#(fakeJWT(email: "me@example.com", plan: "pro"))"}}"#, to: home + "/auth.json")
        // Today's chat has the real numbers...
        TestEnv.write(meta("w") + rolloutLine(primary: window(40, minutes: 10080, resetsIn: 86400), secondary: nil),
                      to: home + "/sessions/2026/12/05/rollout-today.jsonl")
        // ...then you open a thread from November; Codex touches its file, which holds old limits.
        Thread.sleep(forTimeInterval: 0.05)
        TestEnv.write(meta("w") + rolloutLine(primary: window(12, minutes: 10080, resetsIn: 86400), secondary: nil, daysAgo: 14),
                      to: home + "/sessions/2026/11/22/rollout-old.jsonl")

        let store = Store(live: false)
        store.discoverAccounts()
        XCTAssertEqual(store.data.accounts.first { $0.agent == .codex }?.usage.first?.usedPercent, 40)
    }

    func test_U13_claudeLimitsFromClaudeCodesOwnCopy() throws {
        // ~/.claude.json keeps the last limits Claude Code fetched; fetchedAtMs says how old they are.
        let resets = Int(now.timeIntervalSince1970) + 3600
        let fetched = Int(now.timeIntervalSince1970) - 600
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":\#(fetched * 1000),"utilization":{"five_hour":null,"seven_day":{"utilization":51,"resets_at":\#(resets)}}}}"#
        let parsed = try XCTUnwrap(Store.parseClaudeCachedUsage(Data(json.utf8), now: now))
        XCTAssertEqual(parsed.windows.map(\.name), ["Weekly"])
        XCTAssertEqual(parsed.windows.first?.usedPercent, 51)
        XCTAssertEqual(parsed.asOf, Date(timeIntervalSince1970: Double(fetched)))
    }

    func test_U14_codexChatCountsForTheWorkspaceItsLatestLimitsWereFor() throws {
        // A chat's log says which workspace's limits applied (plan_type); that decides its account.
        let rollout = TestEnv.home + "/.codex/sessions/2026/12/04/rollout-chat.jsonl"
        TestEnv.write(rolloutLine(primary: window(12, minutes: 10080, resetsIn: 86400), secondary: nil, plan: "pro"), to: rollout)
        let store = Store(live: false)
        sendEvent(.codex, "Stop", session: "chat", payload: ["transcript_path": .string(rollout)], configDir: TestEnv.home + "/.codex")
        store.processEvents()
        let account = try XCTUnwrap(store.account(store.data.sessions.first?.accountID))
        XCTAssertEqual(account.workspace, "plan:pro")
    }

    func test_U15_modelOnlyWeeklyLimitsGetTheirOwnLine() {
        let resets = ISO8601DateFormatter().string(from: now.addingTimeInterval(86400))
        let utilization: [String: Any] = [
            "five_hour": ["utilization": 20.0, "resets_at": resets],
            "seven_day": ["utilization": 51.0, "resets_at": resets],
            "seven_day_opus": ["utilization": 30.0, "resets_at": resets],
            "limits": [["kind": "weekly_scoped", "percent": 73.0, "resets_at": resets,
                        "scope": ["model": ["id": NSNull(), "display_name": "Fable"], "surface": NSNull()]]],
        ]
        let windows = Store.parseClaudeWindows(utilization, now: now)
        XCTAssertEqual(windows.map(\.name), ["5-hour", "Weekly", "Weekly Opus", "Weekly Fable"])
        XCTAssertEqual(windows.last?.usedPercent, 73)
    }

    func test_U16_codexAppServerLimitsAreRead() {
        let resets = Int(now.timeIntervalSince1970) + 86400
        let result: [String: Any] = [
            "rateLimits": ["limitId": "codex", "planType": "self_serve_business_prolite",
                           "primary": ["usedPercent": 40, "windowDurationMins": 10080, "resetsAt": resets],
                           "secondary": NSNull()],
            "rateLimitsByLimitId": ["codex": ["limitId": "codex", "primary": ["usedPercent": 40, "windowDurationMins": 10080]]],
        ]
        let parsed = Online.parseCodexLimits(result)
        XCTAssertEqual(parsed?.plan, "self_serve_business_prolite")
        XCTAssertEqual(parsed?.windows.map(\.name), ["Weekly"], "only the windows it has, and the same limit isn't listed twice")
        XCTAssertEqual(parsed?.windows.first?.usedPercent, 40)
        XCTAssertEqual(parsed?.windows.first?.resetsAt, Date(timeIntervalSince1970: Double(resets)))

        let two: [String: Any] = ["rateLimits": ["primary": ["usedPercent": 12, "windowDurationMins": 300],
                                                 "secondary": ["usedPercent": 55, "windowDurationMins": 10080], "planType": "pro"]]
        XCTAssertEqual(Online.parseCodexLimits(two)?.windows.map(\.name), ["5-hour", "Weekly"])
    }

    func test_U17_antigravityQuotaFromItsOwnStatusLine() {
        // What agy hands its status line command (see antigravity.google/docs/cli/statusline).
        let payload = #"""
            {"session_id":"a1","email":"secret@example.com","plan_tier":"google_ai_pro","cwd":"/work/app",
             "quota":{"gemini-weekly":{"remaining_fraction":0.9378,"reset_time":"\#(isoTime(in: 560_580))","reset_in_seconds":560580},
                      "gemini-5h":{"remaining_fraction":0.25,"reset_time":"1970-01-01T00:00:00Z"},
                      "claude-gpt-weekly":{"remaining_fraction":0.5,"reset_time":"\#(isoTime(in: 86400))"}}}
            """#
        let result = runBinary(["statusline", "agy"], stdin: payload)
        XCTAssertEqual(result.code, 0)
        let event = pendingEvents().first
        XCTAssertEqual(event?.event, "StatusLine")
        XCTAssertNil(event?.payload["email"], "only the quota and plan are kept")
        XCTAssertNil(event?.payload["cwd"])

        let store = Store(live: false)
        store.processEvents()
        let agy = store.data.accounts.first { $0.agent == .agy }
        XCTAssertEqual(agy?.plan, "Google Ai Pro")
        XCTAssertEqual(agy?.usage.map(\.name), ["5-hour", "Weekly"], "only the Gemini models; Claude and GPT are left out")
        XCTAssertEqual(agy?.usage.first { $0.name == "Weekly" }?.usedPercent, 6)
        XCTAssertEqual(agy?.usage.first { $0.name == "5-hour" }?.usedPercent, 75)
        XCTAssertNotNil(agy?.usage.first { $0.name == "Weekly" }?.resetsAt)
        XCTAssertNil(agy?.usage.first { $0.name == "5-hour" }?.resetsAt, "agy's 1970 placeholder means no reset time")
        let unused = Store.agyWindows(.object(["gemini-weekly": .object(["remaining_fraction": .number(1), "reset_time": .string(isoTime(in: 7 * 86400))])]))
        XCTAssertNil(unused.first?.resetsAt, "an unused window's reset time just moves with the clock, so none is shown")
        XCTAssertFalse((try? String(contentsOf: Paths.data))?.contains("secret@example.com") ?? true, "the email is never saved")
    }

    // MARK: Pace and the fullest limit

    func test_U18_paceMarkIsHowFarThroughTheWindowWeAre() throws {
        let fiveHour = UsageWindow(name: "5-hour", usedPercent: 30, resetsAt: now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(try XCTUnwrap(fiveHour.evenPace(now: now)), 0.2, accuracy: 0.001, "1 hour into 5")
        let weeklyFable = UsageWindow(name: "Weekly Fable", usedPercent: 30, resetsAt: now.addingTimeInterval(3.5 * 86400))
        XCTAssertEqual(try XCTUnwrap(weeklyFable.evenPace(now: now)), 0.5, accuracy: 0.001, "model limits are weekly too")
        XCTAssertNil(UsageWindow(name: "Limit", usedPercent: 30, resetsAt: now.addingTimeInterval(3600)).evenPace(now: now),
                     "a window of unknown length gets no mark")
        XCTAssertNil(UsageWindow(name: "Weekly", usedPercent: 30, resetsAt: nil).evenPace(now: now))
        XCTAssertNil(UsageWindow(name: "5-hour", usedPercent: 30, resetsAt: now.addingTimeInterval(-60)).evenPace(now: now),
                     "a window that already reset has no pace")
    }

    func test_U19_runsOutOnlyWhenThePaceBeatsTheReset() throws {
        // 2 hours into 5 with 60% used: 30% an hour, so the last 40% goes in 1h 20m, before the reset in 3h.
        let fast = UsageWindow(name: "5-hour", usedPercent: 60, resetsAt: now.addingTimeInterval(3 * 3600))
        let out = try XCTUnwrap(fast.runsOut(now: now))
        XCTAssertEqual(out.timeIntervalSince(now), 80 * 60, accuracy: 1)
        XCTAssertEqual(timeLeft(until: out, now: now), "1h 20m")
        // Same time, 30% used: 15% an hour lasts past the reset.
        XCTAssertNil(UsageWindow(name: "5-hour", usedPercent: 30, resetsAt: now.addingTimeInterval(3 * 3600)).runsOut(now: now))
        // Ten minutes in, one big prompt shouldn't cry wolf.
        XCTAssertNil(UsageWindow(name: "5-hour", usedPercent: 20, resetsAt: now.addingTimeInterval(4 * 3600 + 50 * 60)).runsOut(now: now))
        XCTAssertNil(UsageWindow(name: "Weekly", usedPercent: 100, resetsAt: now.addingTimeInterval(86400)).runsOut(now: now),
                     "already used up: nothing left to run out")
    }

    func test_U21_eachLimitAlertFiresOncePerWindow() {
        let store = Store(live: false)
        UserDefaults.standard.removeObject(forKey: "limitAlertsSent")
        defer { UserDefaults.standard.removeObject(forKey: "limitAlertsSent") }
        let resets = now.addingTimeInterval(3 * 3600)
        store.data.accounts = [Account(agent: .claude, configDir: "/c", usage: [UsageWindow(name: "5-hour", usedPercent: 60, resetsAt: resets)])]
        store.checkLimitAlerts(now: now)
        store.checkLimitAlerts(now: now)
        var sent = UserDefaults.standard.stringArray(forKey: "limitAlertsSent") ?? []
        XCTAssertEqual(sent.filter { $0.hasPrefix("pace ") }.count, 1, "going fast: once")
        store.data.accounts[0].usage[0].usedPercent = 90
        store.checkLimitAlerts(now: now)
        store.checkLimitAlerts(now: now)
        sent = UserDefaults.standard.stringArray(forKey: "limitAlertsSent") ?? []
        XCTAssertEqual(sent.filter { $0.hasPrefix("full ") }.count, 1, "85% or more: once")
        store.data.accounts[0].usage[0].resetsAt = resets.addingTimeInterval(5 * 3600)
        store.checkLimitAlerts(now: now)
        sent = UserDefaults.standard.stringArray(forKey: "limitAlertsSent") ?? []
        XCTAssertEqual(sent.filter { $0.hasPrefix("full ") }.count, 2, "a new window can alert again")
    }

    func test_U26_usageCardsKeepTheOrderYouDragThemInto() {
        let store = Store(live: false)
        let made = ["A", "B", "C"].map { Account(agent: .codex, label: $0, email: "\($0)@example.com", configDir: "/\($0)", workspace: "plan:pro") }
        store.data.accounts = made
        func labels() -> [String] { store.usageAccounts.map(\.label) }
        XCTAssertEqual(labels(), ["A", "B", "C"], "as found until you drag one")

        store.moveAccount(made[0].id, to: made[1].id)   // down by one
        XCTAssertEqual(labels(), ["B", "A", "C"])
        store.moveAccount(made[2].id, to: made[1].id)   // up to the top
        XCTAssertEqual(labels(), ["C", "B", "A"])

        // An account found later goes at the end, and the order is saved.
        store.update(Account(agent: .codex, label: "D", email: "D@example.com", configDir: "/D", workspace: "plan:pro"))
        XCTAssertEqual(labels(), ["C", "B", "A", "D"])
        XCTAssertEqual(Store(live: false).usageAccounts.filter { $0.agent == .codex }.map(\.label), labels())
    }
}
