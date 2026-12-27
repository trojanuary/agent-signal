import XCTest
@testable import AgentSignal

/// Sessions of the Claude desktop app (Code tab, SSH, Cowork, Remote Control, project threads) over their whole life.
@MainActor
final class ClaudeDesktopTests: ReplayTestCase {
    let ssh = #","sshConfig":{"name":"gpu-box","sshHost":"me@gpu","remoteCwd":"/home/me/train"}"#
    let waiting = #","interruptedAwaitingPerson":true"#
    let remote = #","remoteControlSpawn":{"ccrSessionId":"cse_1"}"#
    let thread = #","remoteControlSpawn":{"ccrSessionId":"cse_1","projectThreadChild":true}"#
    let desktop = "com.anthropic.claudefordesktop"

    /// A Cowork record and the end of its log.
    func cowork(_ id: String, cli: String?, title: String, folder: String = "/work/papers", minutesAgo: Double = 0, log: String = "") {
        let at = Date() - minutesAgo * 60, path = ClaudeApp.coworkFolder + "/a/o/local_\(id)"
        let cliField = cli.map { #","cliSessionId":"\#($0)""# } ?? ""
        TestEnv.write(#"{"sessionId":"local_\#(id)"\#(cliField),"title":"\#(title)","userSelectedFolders":["\#(folder)"],"lastActivityAt":\#(at.timeIntervalSince1970 * 1000)}"#,
                      to: path + ".json")
        try! FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: path + ".json")
        TestEnv.write(log, to: path + "/audit.jsonl")
    }

    // MARK: SSH

    /// An SSH session over a day: title comes later, it asks, you answer, it finishes, goes quiet, and you pick it up again.
    func test_sshSessionIsFollowedThroughAWholeDay() {
        claudeApp("c1", more: ssh); tick(); expect("train: working")
        XCTAssertEqual(card("c1")?.machine, "gpu-box")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        claudeApp("c1", title: "Train model", more: ssh + turnSummary("need_input", "Which GPU?")); tick(); expect("Train model: needsYou")
        XCTAssertEqual(store.unread, ["c1"])
        restart(); tick(); expect("Train model: needsYou")
        XCTAssertEqual(store.unread, [], "the same question is not news after a restart")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        claudeApp("c1", title: "Train model", more: ssh + turnSummary("completed", "Loss is 0.1")); tick(); expect("Train model: finished")
        XCTAssertEqual(card("c1")?.lastReport, "Loss is 0.1")
        letTimePass(hours: 3); claudeApp("c1", title: "Train model", minutesAgo: 180, more: ssh + turnSummary("completed", "Loss is 0.1"))
        store.unread = []; tick(); expect("Train model: stopped")
        XCTAssertEqual(store.unread, [], "going quiet is no alert")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        XCTAssertEqual(project(of: "c1"), "train")
    }

    /// An SSH session runs a 25-minute training step. The record says nothing meanwhile: no summary, no question.
    func test_sshSessionStaysWorkingDuringALongToolRun() {
        XCTExpectFailure("Known issue 23: A long quiet command in the Claude app counts as finished after 10 minutes")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        letTimePass(hours: 0.1); claudeApp("c1", title: "Train model", minutesAgo: 6, more: ssh); tick(); expect("Train model: working")
        letTimePass(hours: 0.1); claudeApp("c1", title: "Train model", minutesAgo: 12, more: ssh); tick()
        expect("Train model: working", because: "no turn summary has come, so the turn isn't over")
        XCTAssertEqual(store.unread, [], "no false 'Finished' pop-up")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        claudeApp("c1", title: "Train model", more: ssh + turnSummary("completed")); tick(); expect("Train model: finished")
    }

    /// You hide an SSH session while it works. It goes quiet in a long tool run, then carries on with the same turn.
    func test_hiddenSshSessionStaysHiddenThroughALongToolRun() {
        XCTExpectFailure("Known issue 23: A long quiet command in the Claude app counts as finished after 10 minutes")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        store.setHidden(card("c1")!, true); tick(); expect()
        letTimePass(hours: 0.2); claudeApp("c1", title: "Train model", minutesAgo: 12, more: ssh); tick(); expect()
        restart(); tick(); expect()
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect(because: "still the turn you hid it in")
        claudeApp("c1", title: "Train model", more: ssh + turnSummary("completed")); tick(); expect(because: "that turn's end is not news")
    }

    /// A session waits for you. You mark it finished, because you won't answer. The next day nothing has changed.
    func test_waitingSessionYouMarkedFinishedStaysThatWayTheNextDay() {
        XCTExpectFailure("Known issue 25: A waiting Claude app session you marked finished waits again the next day")
        claudeApp("c1", title: "Train model", more: ssh + waiting); tick(); expect("Train model: needsYou")
        store.setStatus(card("c1")!, .finished); tick(); expect("Train model: finished")
        letTimePass(hours: 12); claudeApp("c1", title: "Train model", minutesAgo: 720, more: ssh + waiting); tick(); expect("Train model: finished")
        restart(); tick(); expect("Train model: finished")
        letTimePass(hours: 13); claudeApp("c1", title: "Train model", minutesAgo: 1500, more: ssh + waiting); tick()
        XCTAssertNotEqual(card("c1")?.status, .needsYou, "you marked it finished and nothing new happened")
        XCTAssertEqual(store.menuBarCount(), 0)
    }

    /// The same, but you hide it: it stays away for days, and comes back when it works and asks again.
    func test_waitingSessionYouHidStaysHiddenForDays() {
        claudeApp("c1", title: "Train model", more: ssh + waiting); tick(); expect("Train model: needsYou")
        store.setHidden(card("c1")!, true); tick(); expect()
        letTimePass(hours: 30); claudeApp("c1", title: "Train model", minutesAgo: 1800, more: ssh + waiting); tick(); expect()
        restart(); tick(); expect()
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working")
        store.unread = []; claudeApp("c1", title: "Train model", more: ssh + waiting); tick(); expect("Train model: needsYou")
        XCTAssertEqual(store.unread, ["c1"])
    }

    /// A session waits overnight. You snooze it, restart, and answer the next evening.
    func test_sessionWaitingOvernightStillNeedsYou() {
        let asks = ssh + turnSummary("need_input", "Which GPU?")
        claudeApp("c1", title: "Train model", more: asks); tick()
        store.snooze(Store.snoozeKey(card("c1")!), until: Date() + 8 * 3600); XCTAssertEqual(store.menuBarCount(), 0)
        letTimePass(hours: 7); claudeApp("c1", title: "Train model", minutesAgo: 420, more: asks); restart(); tick()
        XCTAssertEqual(store.menuBarCount(), 0, "still snoozed")
        letTimePass(hours: 2); claudeApp("c1", title: "Train model", minutesAgo: 540, more: asks); tick()
        expect("Train model: needsYou"); XCTAssertEqual(store.menuBarCount(), 1)
        letTimePass(hours: 20); claudeApp("c1", title: "Train model", minutesAgo: 1740, more: asks); tick()
        expect("Train model: needsYou", because: "after more than a day it still waits")
        claudeApp("c1", title: "Train model", more: ssh); tick(); expect("Train model: working"); XCTAssertEqual(store.menuBarCount(), 0)
    }

    /// You snooze a question and close the lid. From your phone you answer it, and the session asks something else.
    func test_newQuestionWhileTheMacSleptWakesASnoozedSession() {
        XCTExpectFailure("Known issue 51: A snoozed card stays asleep when a different question comes")
        claudeApp("c1", title: "Train model", minutesAgo: 5, more: ssh + turnSummary("need_input", "Which GPU?")); tick()
        store.unread = []; store.snooze(Store.snoozeKey(card("c1")!), until: Date() + 8 * 3600)
        tick(); XCTAssertEqual(store.menuBarCount(), 0)
        claudeApp("c1", title: "Train model", more: ssh + turnSummary("need_input", "Delete the old checkpoints?")); tick()
        expect("Train model: needsYou")
        XCTAssertEqual(card("c1")?.lastReport, "Delete the old checkpoints?")
        XCTAssertEqual(store.unread, ["c1"], "a different question is news")
        XCTAssertEqual(store.menuBarCount(), 1)
    }

    /// The app is rewriting the record just as AgentSignal reads it: half a file, then a whole one.
    func test_halfWrittenRecordChangesNothing() {
        XCTExpectFailure("Known issue 52: The Claude app's notes are shown late, or not used")
        let path = ClaudeApp.codeFolder + "/a/o/local_c1.json"
        claudeApp("c2", title: "Other", folder: "/work/other"); claudeApp("c1", title: "Train model", more: ssh); tick()
        expect("Other: working", "Train model: working")
        TestEnv.write(#"{"sessionId":"local_c1","cliSessionId":"c1","cwd":"/wo"#, to: path); tick()
        expect("Other: working", "Train model: working")
        claudeApp("c1", title: "Train model", more: ssh + waiting); tick(); expect("Other: working", "Train model: needsYou")
        store.setStatus(card("c1")!, .finished); store.unread = []
        TestEnv.write("", to: path); tick(); expect("Other: working", "Train model: finished")
        claudeApp("c1", title: "Train model", more: ssh + waiting); tick(); expect("Other: working", "Train model: finished")
        XCTAssertEqual(store.unread, [])
    }

    /// You delete one waiting session in the app and archive another; then you unarchive that one and go on.
    func test_archivedAndDeletedSessionsStopQuietlyAndUnarchivedOnesComeBack() {
        claudeApp("c1", title: "Train", more: ssh + waiting); claudeApp("c2", title: "Tidy", folder: "/work/tidy", more: turnSummary("completed")); tick()
        expect("Tidy: finished", "Train: needsYou"); store.unread = []
        claudeApp("c2", title: "Tidy", folder: "/work/tidy", more: turnSummary("completed") + #","isArchived":true"#)
        try? FileManager.default.removeItem(atPath: ClaudeApp.codeFolder + "/a/o/local_c1.json"); tick()
        expect("Tidy: stopped", "Train: stopped"); XCTAssertEqual(store.unread, [])
        store.hideStopped(); expect(); restart(); tick(); expect()
        claudeApp("c2", title: "Tidy", folder: "/work/tidy", more: turnSummary("completed")); tick(); XCTAssertEqual(store.unread, [])
        claudeApp("c2", title: "Tidy", folder: "/work/tidy"); tick(); expect("Tidy: working")
    }

    /// A session waits for you for three days. You look at it in the app and archive it.
    func test_sessionArchivedJustNowIsNotCalledStoppedForDays() {
        XCTExpectFailure("Known issue 35: The stopped-sessions reminder repeats or loses its snooze when one card goes")
        claudeApp("c1", title: "Train model", more: ssh + waiting); tick(); expect("Train model: needsYou")
        letTimePass(hours: 72); claudeApp("c1", title: "Train model", minutesAgo: 4320, more: ssh + waiting); tick(); expect("Train model: needsYou")
        restart(); tick(); expect("Train model: needsYou")
        claudeApp("c1", title: "Train model", minutesAgo: 4320, more: ssh + waiting + #","isArchived":true"#)
        try! FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: ClaudeApp.codeFolder + "/a/o/local_c1.json"); tick()
        expect("Train model: stopped")
        XCTAssertEqual(store.longStopped.count, 0, "it stopped just now")
    }

    // MARK: Names

    /// The app names a session. Later you give it a better name in the app. A name you give the card wins over both.
    func test_nameChangedInTheClaudeAppShowsOnTheCard() {
        XCTExpectFailure("Known issue 48: Names given in the Claude app don't reach the card")
        claudeApp("c1"); tick(); expect("app: working")
        claudeApp("c1", title: "Debug script issue"); tick(); expect("Debug script issue: working")
        restart(); tick(); expect("Debug script issue: working")
        claudeApp("c1", title: "Login crash on iPad"); tick(); expect("Login crash on iPad: working")
        var s = card("c1")!; s.title = "Mine"; store.update(s)
        claudeApp("c1", title: "Something else"); tick(); restart(); tick(); expect("Mine: working")
    }

    /// A session started in your home folder first shows as "Home folder". Then the app names it.
    func test_sessionInTheHomeFolderGetsTheAppsTitle() {
        XCTExpectFailure("Known issue 48: Names given in the Claude app don't reach the card")
        claude("SessionStart", folder: Paths.home, pid: getpid(), app: desktop, more: ["source": "startup"])
        claude("UserPromptSubmit", folder: Paths.home, ask: "Plan a trip", pid: getpid(), app: desktop); tick(); expect("Home folder: working")
        claudeApp("s1", title: "Trip to Oslo", folder: Paths.home); tick(); expect("Trip to Oslo: working")
        claude("Stop", folder: Paths.home, pid: getpid(), app: desktop); tick(); expect("Trip to Oslo: finished")
        restart(); tick(); expect("Trip to Oslo: finished")
    }

    /// A Cowork session has no title for its first seconds, then gets one.
    func test_coworkSessionGetsItsTitleWhenItComes() {
        XCTExpectFailure("Known issue 48: Names given in the Claude app don't reach the card")
        cowork("w1", cli: "w1", title: ""); tick(); expect("Cowork: working")
        cowork("w1", cli: "w1", title: "Literature review"); tick(); expect("Literature review: working")
        cowork("w1", cli: "w1", title: "Literature review", log: #"{"type":"result","subtype":"success"}"# + "\n"); tick(); expect("Literature review: finished")
        restart(); tick(); expect("Literature review: finished")
    }

    // MARK: Cowork

    /// A Cowork record first has no Claude Code id. You rename the card, then the id comes.
    func test_coworkSessionStaysOneCardWhenItsIdComesLater() {
        XCTExpectFailure("Known issue 26: A Claude app session becomes two cards, or returns, when its id comes late or changes")
        cowork("w1", cli: nil, title: "Review"); tick(); expect("Review: working")
        var s = card("local_w1")!; s.title = "My review"; store.update(s)
        cowork("w1", cli: "abc", title: "Review"); tick(); expect("My review: working")
        cowork("w1", cli: "abc", title: "Review", log: #"{"type":"result","subtype":"success"}"# + "\n"); tick(); expect("My review: finished")
        restart(); tick(); expect("My review: finished")
    }

    /// You remove a Cowork session before its Claude Code id is known. The id comes: it stays removed.
    func test_removedCoworkSessionStaysRemovedWhenItsIdComes() {
        XCTExpectFailure("Known issue 26: A Claude app session becomes two cards, or returns, when its id comes late or changes")
        cowork("w1", cli: nil, title: "Review"); tick(); expect("Review: working")
        store.remove(card("local_w1")!); tick(); expect()
        cowork("w1", cli: "abc", title: "Review"); tick(); expect(because: "you removed it")
        restart(); tick(); expect()
    }

    /// Cowork asks for permission overnight, you allow it, then one command takes 12 minutes.
    func test_coworkPermissionOvernightThenALongCommand() {
        XCTExpectFailure("Known issue 23: A long quiet command in the Claude app counts as finished after 10 minutes")
        let ask = #"{"type":"system","subtype":"permission_request","tool_name":"Bash"}"# + "\n", yes = #"{"type":"system","subtype":"permission_response"}"# + "\n"
        let command = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}]}}"# + "\n", result = #"{"type":"result","subtype":"success"}"# + "\n"
        cowork("w1", cli: "w1", title: "Review", log: command); tick(); expect("Review: working")
        cowork("w1", cli: "w1", title: "Review", log: command + ask); tick(); expect("Review: needsYou"); XCTAssertEqual(store.unread, ["w1"])
        letTimePass(hours: 9); cowork("w1", cli: "w1", title: "Review", minutesAgo: 540, log: command + ask); restart(); tick(); expect("Review: needsYou")
        cowork("w1", cli: "w1", title: "Review", log: command + ask + yes + command); tick(); expect("Review: working"); store.unread = []
        letTimePass(hours: 0.2); cowork("w1", cli: "w1", title: "Review", minutesAgo: 12, log: command + ask + yes + command); tick()
        expect("Review: working", because: "its log ends in a command, not in a result"); XCTAssertEqual(store.unread, [])
        cowork("w1", cli: "w1", title: "Review", log: command + ask + yes + command + result); tick(); expect("Review: finished")
    }

    // MARK: Code tab on this Mac

    /// Hooks aren't installed. You press Esc in the Code tab: Claude Code says idle, the app's record has no summary.
    func test_escInTheCodeTabWithoutHooksIsOneAlertAndStaysFinished() {
        XCTExpectFailure("Known issue 24: Esc in the Code tab without hooks repeats the Finished alert")
        claudeApp("s1", title: "Fix login", minutesAgo: 1); claudeSays("busy", secondsFromNow: -60); tick(); expect("Fix login: working")
        claudeSays("idle"); tick(); expect("Fix login: finished", because: "Claude Code itself says it is idle")
        store.unread = []; tick(); expect("Fix login: finished")
        XCTAssertEqual(store.unread, [], "no second pop-up for the same thing")
        restart(); tick(); expect("Fix login: finished")
        claudeApp("s1", title: "Fix login"); claudeSays("busy", secondsFromNow: 2); tick(); expect("Fix login: working")
    }

    /// Hooks aren't installed. A build takes 12 minutes; Claude Code itself says busy all along.
    func test_codeTabSessionStaysWorkingWhileClaudeCodeSaysBusy() {
        XCTExpectFailure("Known issue 23: A long quiet command in the Claude app counts as finished after 10 minutes")
        claudeApp("s1", title: "Fix login"); claudeSays("busy"); tick(); expect("Fix login: working")
        letTimePass(hours: 0.2); claudeApp("s1", title: "Fix login", minutesAgo: 12); claudeSays("busy", secondsFromNow: -720); tick()
        expect("Fix login: working"); XCTAssertEqual(store.unread, [])
        claudeApp("s1", title: "Fix login", more: turnSummary("completed", "Login works")); claudeSays("idle"); tick(); expect("Fix login: finished")
    }

    /// With hooks, a 40-minute tool run and a permission stay exact whatever the app's record says.
    func test_hooksStayExactWhileTheRecordIsRewritten() {
        claude("UserPromptSubmit", ask: "Fix login", minutesAgo: 0.02, pid: getpid(), app: desktop); claudeApp("s1"); tick(); expect("app: working")
        claude("PreToolUse", tool: "Bash", pid: getpid(), app: desktop); claudeApp("s1", title: "Fix login", minutesAgo: 40); tick(); expect("Fix login: working")
        claude("PermissionRequest", tool: "Bash", input: "npm test", pid: getpid(), app: desktop); claudeApp("s1", title: "Fix login", more: turnSummary("completed")); tick()
        expect("Fix login: needsYou (Allow Bash: npm test?)")
        claude("PostToolUse", pid: getpid(), app: desktop); tick(); expect("Fix login: working")
        store.setHidden(card("s1")!, true); claude("Stop", pid: getpid(), app: desktop); claudeApp("s1", title: "Fix login", more: turnSummary("completed", "Done")); tick(); expect()
        claude("UserPromptSubmit", ask: "Now the docs", pid: getpid(), app: desktop); tick(); expect("Fix login: working")
    }

    /// The card shows the app's note on the last turn. You ask something new; the record still has the old note.
    func test_oldNoteDoesNotReturnAfterANewRequest() {
        XCTExpectFailure("Known issue 52: The Claude app's notes are shown late, or not used")
        claude("UserPromptSubmit", ask: "Release it", pid: getpid(), app: desktop); claude("Stop", pid: getpid(), app: desktop)
        claudeApp("s1", title: "Release", more: turnSummary("completed", "Release is out")); tick(); expect("Release: finished")
        XCTAssertEqual(card("s1")?.lastReport, "Release is out")
        claude("UserPromptSubmit", ask: "Now fix the docs", pid: getpid(), app: desktop); tick(); expect("Release: working")
        XCTAssertEqual(card("s1")?.lastAsk, "Now fix the docs")
        XCTAssertNil(card("s1")?.lastReport, "the old note hides your new request")
        claudeApp("s1", title: "Release", more: turnSummary("completed", "Docs fixed")); claude("Stop", pid: getpid(), app: desktop); tick()
        XCTAssertEqual(card("s1")?.lastReport, "Docs fixed")
    }

    /// The same session goes on in Terminal (claude --resume). Open must go to Terminal, not to the Claude app.
    func test_codeTabSessionContinuedInTheTerminalOpensTheTerminal() {
        XCTExpectFailure("Known issue 50: Open goes to the Claude app for a session you continued in Terminal")
        let app = process()
        claude("UserPromptSubmit", ask: "Fix login", pid: app.processIdentifier, app: desktop); claudeApp("s1", title: "Fix login"); tick()
        XCTAssertEqual(card("s1")?.runsIn, .claudeApp)
        claude("Stop", pid: app.processIdentifier, app: desktop); tick(); app.terminate(); app.waitUntilExit(); tick(); expect("Fix login: stopped")
        claude("SessionStart", pid: getpid(), more: ["source": "resume"]); claude("UserPromptSubmit", ask: "Go on", pid: getpid()); tick()
        expect("Fix login: working"); XCTAssertEqual(card("s1")?.runsIn, .terminal)
        restart(); tick(); XCTAssertEqual(card("s1")?.runsIn, .terminal)
    }

    /// With hooks, you quit the Claude app in the middle of a turn. Its record says the session waits for you to go on.
    func test_sessionInterruptedByQuittingTheAppNeedsYou() {
        XCTExpectFailure("Known issue 52: The Claude app's notes are shown late, or not used")
        let p = process()
        claude("UserPromptSubmit", ask: "Fix login", pid: p.processIdentifier, app: desktop); claudeApp("s1", title: "Fix login"); tick(); expect("Fix login: working")
        p.terminate(); p.waitUntilExit(); tick(); expect("Fix login: stopped")
        claudeApp("s1", title: "Fix login", more: waiting); tick(); expect("Fix login: needsYou")
        restart(); tick(); expect("Fix login: needsYou")
        claude("UserPromptSubmit", ask: "Go on", pid: getpid(), app: desktop); claudeApp("s1", title: "Fix login"); tick(); expect("Fix login: working")
        claude("Stop", pid: getpid(), app: desktop); tick(); expect("Fix login: finished")
    }

    /// The turn ends with a question to you. Without hooks the card says Needs you; with hooks it must say so too.
    func test_turnEndingInAQuestionNeedsYouWithHooksToo() {
        XCTExpectFailure("Known issue 52: The Claude app's notes are shown late, or not used")
        claudeApp("c1", title: "No hooks", folder: "/work/a", more: turnSummary("need_input", "Which database?")); tick(); expect("No hooks: needsYou")
        claude("UserPromptSubmit", folder: "/work/b", ask: "Add storage", pid: getpid(), app: desktop); claudeApp("s1", title: "Hooks", folder: "/work/b"); tick()
        expect("Hooks: working", "No hooks: needsYou")
        claude("Stop", folder: "/work/b", pid: getpid(), app: desktop); claudeApp("s1", title: "Hooks", folder: "/work/b", more: turnSummary("need_input", "Which database?")); tick()
        expect("Hooks: needsYou", "No hooks: needsYou")
        claude("UserPromptSubmit", folder: "/work/b", ask: "Postgres", pid: getpid(), app: desktop); tick(); expect("Hooks: working", "No hooks: needsYou")
    }

    /// The record comes before the Claude Code id. You rename the card. Then the id and the first hook event come together.
    func test_renamedEarlyCardKeepsItsNameWhenHooksStart() {
        XCTExpectFailure("Known issue 26: A Claude app session becomes two cards, or returns, when its id comes late or changes")
        TestEnv.write(#"{"sessionId":"local_s1","cwd":"/work/app","title":"","lastActivityAt":\#(Date().timeIntervalSince1970 * 1000)}"#, to: ClaudeApp.codeFolder + "/a/o/local_s1.json")
        tick(); expect("app: working")
        var s = card("local_s1")!; s.title = "Mine"; s.note = "for Ana"; store.update(s); tick(); expect("Mine: working")
        claudeApp("s1", title: "Fix login"); claude("UserPromptSubmit", ask: "Fix login", pid: getpid(), app: desktop); tick()
        expect("Mine: working"); XCTAssertEqual(card("s1")?.note, "for Ana")
        restart(); tick(); expect("Mine: working")
    }

    /// /clear in an SSH session gives the same record a new Claude Code id. In the app it is still one session.
    func test_recordThatChangesItsClaudeCodeIdStaysOneCard() {
        XCTExpectFailure("Known issue 26: A Claude app session becomes two cards, or returns, when its id comes late or changes")
        func record(_ cli: String, _ more: String = "") {
            TestEnv.write(#"{"sessionId":"local_r","cliSessionId":"\#(cli)","title":"Train model","lastActivityAt":\#(Date().timeIntervalSince1970 * 1000)\#(ssh)\#(more)}"#, to: ClaudeApp.codeFolder + "/a/o/local_r.json")
        }
        record("one"); tick(); expect("Train model: working")
        var s = card("one")!; s.title = "Mine"; store.update(s)
        record("one", turnSummary("completed")); tick(); expect("Mine: finished")
        record("two"); tick(); expect("Mine: working")
        restart(); tick(); expect("Mine: working")
    }

    /// Four Code tab sessions in one folder: you remove one, hide one, mark one finished; a restart; only new work brings the hidden one back.
    func test_severalSessionsInOneFolderEachStayAsYouLeftThem() {
        for id in ["a", "b", "c", "d"] { claudeApp(id, title: id.uppercased()) }
        tick(); expect("A: working", "B: working", "C: working", "D: working")
        store.remove(card("a")!); store.setHidden(card("b")!, true); store.setStatus(card("c")!, .finished); tick(); expect("C: finished", "D: working")
        restart(); tick(); expect("C: finished", "D: working")
        claudeApp("a", title: "A", more: waiting); claudeApp("b", title: "B", more: turnSummary("completed")); tick(); expect("C: finished", "D: working")
        claudeApp("b", title: "B"); tick(); expect("B: working", "C: finished", "D: working")
        claudeApp("c", title: "C", more: turnSummary("need_input", "Which one?")); tick(); expect("B: working", "C: needsYou", "D: working")
        XCTAssertEqual(store.data.projects.map(\.name), ["app"])
    }

    /// You hide a project. A session in it finishes, then another asks you something: the project shows again.
    func test_hiddenProjectComesBackOnlyWhenASessionAsks() {
        claudeApp("c1", title: "One"); claudeApp("c2", title: "Two"); tick()
        store.setHidden(store.data.projects[0], true); expect()
        claudeApp("c1", title: "One", more: turnSummary("completed")); tick(); expect(); XCTAssertEqual(store.unread, [])
        restart(); tick(); expect()
        claudeApp("c2", title: "Two", more: waiting); tick(); expect("One: finished", "Two: needsYou"); XCTAssertEqual(store.unread, ["c2"])
    }

    // MARK: Remote Control and project threads

    /// Remote Control reconnects: the older card is tucked away. You bring it back with Show, and it stays.
    func test_olderRemoteControlCardYouBringBackStays() {
        XCTExpectFailure("Known issue 49: Remote Control's cleanup hides cards you brought back, and loses a name you gave")
        claudeApp("r1", title: "First", minutesAgo: 20, more: remote + turnSummary("completed")); tick(); expect("First: finished")
        claudeApp("r2", title: "Second", more: remote); tick(); expect("Second: working")
        store.setHidden(card("r1")!, false); expect("First: finished", "Second: working")
        tick(); expect("First: finished", "Second: working", because: "you brought it back")
        restart(); tick(); expect("First: finished", "Second: working")
    }

    /// Two Remote Control sessions work in one folder. You remove the newer one; the older one finishes.
    func test_remoteControlCardIsNotHiddenForOneYouRemoved() {
        XCTExpectFailure("Known issue 49: Remote Control's cleanup hides cards you brought back, and loses a name you gave")
        claudeApp("r1", title: "First", minutesAgo: 2, more: remote); claudeApp("r2", title: "Second", minutesAgo: 1, more: remote); tick()
        expect("First: working", "Second: working")
        store.remove(card("r2")!); tick(); expect("First: working")
        claudeApp("r1", title: "First", minutesAgo: 0.5, more: remote + turnSummary("completed")); claudeApp("r2", title: "Second", more: remote); tick()
        expect("First: finished", because: "no other card stands in for it")
        restart(); tick(); expect("First: finished")
    }

    /// Remote Control reconnects twice; an older session then gets a new turn and asks you something.
    func test_olderRemoteControlSessionComesBackWhenItAsks() {
        claudeApp("r1", title: "First", minutesAgo: 30, more: remote + turnSummary("completed")); tick()
        claudeApp("r2", title: "Second", minutesAgo: 15, more: remote + turnSummary("completed")); tick(); expect("Second: finished")
        claudeApp("r3", title: "Third", more: remote); tick(); expect("Third: working")
        restart(); tick(); expect("Third: working"); store.unread = []
        claudeApp("r1", title: "First", more: remote + waiting); tick(); expect("First: needsYou", "Third: working"); XCTAssertEqual(store.unread, ["r1"])
        claudeApp("r1", title: "First", more: remote + turnSummary("completed")); tick(); XCTAssertEqual(card("r1")?.status, .finished)
    }

    /// Two threads of a Claude project share a folder. Both keep their cards through finishing, a rename, a day and a restart.
    func test_projectThreadsInOneFolderKeepTheirOwnCards() {
        let done = thread + turnSummary("completed", "Hooks work"), asks = thread + turnSummary("blocked", "Which licence?")
        claudeApp("t1", title: "Fix hooks", minutesAgo: 20, more: done); claudeApp("t2", title: "Write readme", more: thread); tick()
        expect("Fix hooks: finished", "Write readme: working")
        var s = card("t1")!; s.title = "Hooks"; store.update(s)
        claudeApp("t2", title: "Write readme", more: asks); tick(); expect("Hooks: finished", "Write readme: needsYou")
        letTimePass(hours: 26); claudeApp("t1", title: "Fix hooks", minutesAgo: 1580, more: done); claudeApp("t2", title: "Write readme", minutesAgo: 1560, more: asks)
        restart(); tick(); expect("Hooks: stopped", "Write readme: needsYou")
        claudeApp("t1", title: "Fix hooks", more: thread); tick(); expect("Hooks: working", "Write readme: needsYou")
    }
}
