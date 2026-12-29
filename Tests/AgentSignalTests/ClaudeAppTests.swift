import XCTest
@testable import AgentSignal

/// Sessions the Claude desktop app records on this Mac (Code tab incl. SSH, and Cowork),
/// read from fake record files in the fake home.
@MainActor
final class ClaudeAppTests: AgentSignalTestCase {
    let now = Date()
    private func ms(_ secondsAgo: Double) -> Double { (now.timeIntervalSince1970 - secondsAgo) * 1000 }

    private func code(_ json: String) -> ClaudeApp.CodeRecord {
        try! JSONDecoder().decode(ClaudeApp.CodeRecord.self, from: Data(json.utf8))
    }

    func test_A01_codeTabStatusRules() {
        let base = #""sessionId":"local_1","cliSessionId":"c1","cwd":"/w","lastAssistantUuid":"a1""#
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(30))}"#), now: now).status, .working)
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(30)),"interruptedAwaitingPerson":true}"#), now: now).status, .needsYou)
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(30)),"postTurnSummaryFor":"a1","postTurnSummary":{"status_category":"need_input"}}"#), now: now).status, .needsYou)
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(30)),"postTurnSummaryFor":"a1","postTurnSummary":{"status_category":"completed","needs_action":""}}"#), now: now).status, .finished)
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(30)),"postTurnSummaryFor":"old","postTurnSummary":{"status_category":"completed"}}"#), now: now).status, .working, "an old summary doesn't count")
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(3 * 3600))}"#), now: now).status, .stopped)
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"lastActivityAt":\#(ms(30)),"isArchived":true}"#), now: now).status, .stopped)
        XCTAssertEqual(ClaudeApp.found(code: code(#"{\#(base),"title":"Local session (from a project)"}"#), now: now).title, "",
                       "the app's placeholder title is ignored, so the folder name stays")
    }

    func test_A02_coworkStatusComesFromTheEndOfItsLog() {
        let r = ClaudeApp.CoworkRecord(sessionId: "local_2", cliSessionId: "w1", title: "Review", userSelectedFolders: ["/Users/me/Downloads"],
                                       createdAt: ms(600), lastActivityAt: ms(20), isArchived: false)
        let ask = #"{"type":"system","subtype":"permission_request","tool_name":"Bash"}"#
        let answer = #"{"type":"system","subtype":"permission_response","granted":true}"#
        let status = #"{"type":"system","subtype":"status","status":"requesting"}"#
        let result = #"{"type":"result","subtype":"success","is_error":false}"#
        XCTAssertEqual(ClaudeApp.found(cowork: r, auditTail: [ask, status], now: now).status, .needsYou)
        XCTAssertEqual(ClaudeApp.found(cowork: r, auditTail: [ask, answer, status], now: now).status, .working)
        XCTAssertEqual(ClaudeApp.found(cowork: r, auditTail: [result], now: now).status, .finished)
        XCTAssertEqual(ClaudeApp.found(cowork: r, auditTail: [], now: now).folder, "/Users/me/Downloads")
    }

    func test_A03_sshAndCoworkSessionsShowUpInAgentSignal() {
        TestEnv.write(#"""
            {"recordKind":"ccd","sessionId":"local_s","cliSessionId":"ssh-1","cwd":"/home/me/train","title":"Train model",
             "createdAt":\#(ms(600)),"lastActivityAt":\#(ms(10)),"isArchived":false,
             "sshConfig":{"id":"x","name":"gpu-box","sshHost":"me@gpu.example.org","remoteCwd":"/home/me/train"}}
            """#, to: ClaudeApp.codeFolder + "/acct/org/local_s.json")
        TestEnv.write(#"""
            {"sessionId":"local_w","cliSessionId":"cw-1","title":"Lit review","userSelectedFolders":["/Users/me/Papers"],
             "createdAt":\#(ms(600)),"lastActivityAt":\#(ms(10)),"isArchived":false,
             "accountName":"Someone","emailAddress":"someone@example.com"}
            """#, to: ClaudeApp.coworkFolder + "/acct/org/local_w.json")
        TestEnv.write(#"{"type":"system","subtype":"permission_request","tool_name":"Bash"}"#,
                      to: ClaudeApp.coworkFolder + "/acct/org/local_w/audit.jsonl")
        TestEnv.write(#"{"sessionId":"local_old","cliSessionId":"old","cwd":"/w","lastActivityAt":\#(ms(5 * 3600))}"#,
                      to: ClaudeApp.codeFolder + "/acct/org/local_old.json")

        let store = Store(live: false)
        store.syncClaudeApp()
        let byID = Dictionary(uniqueKeysWithValues: store.data.sessions.map { ($0.id, $0) })
        XCTAssertEqual(Set(byID.keys), ["ssh-1", "cw-1"], "old finished sessions are not added on first sight")
        XCTAssertEqual(byID["ssh-1"]?.machine, "gpu-box")
        XCTAssertEqual(byID["ssh-1"]?.title, "Train model")
        XCTAssertEqual(byID["ssh-1"]?.status, .working)
        XCTAssertEqual(byID["ssh-1"]?.runsIn, .claudeApp)
        XCTAssertEqual(byID["cw-1"]?.status, .needsYou)
        XCTAssertEqual(byID["cw-1"]?.folder, "/Users/me/Papers")
        let saved = (try? String(contentsOf: Paths.data)) ?? ""
        XCTAssertFalse(saved.contains("someone@example.com"), "the account name and email in Cowork records are never kept")
    }

    func test_A04_hookTrackedSessionsKeepTheirHookStatus() {
        sendEvent(.claude, "PermissionRequest", session: "c1", cwd: "/work/app", payload: ["tool_name": .string("Bash")], pid: getpid())
        TestEnv.write(#"{"sessionId":"local_1","cliSessionId":"c1","cwd":"/work/app","title":"Fix login","lastActivityAt":\#(ms(5))}"#,
                      to: ClaudeApp.codeFolder + "/acct/org/local_1.json")
        let store = Store(live: false)
        store.processEvents()
        store.syncClaudeApp()
        XCTAssertEqual(store.data.sessions.count, 1)
        XCTAssertEqual(store.data.sessions[0].status, .needsYou, "hooks are more exact than the app's record")
        XCTAssertEqual(store.data.sessions[0].title, "Fix login", "but the app's title is used")
        XCTAssertEqual(store.data.sessions[0].runsIn, .claudeApp)
    }

    func test_A05_onlyTheNewestRemoteControlSessionPerFolderIsShown() {
        for (id, ago) in [("rc-old", 3000.0), ("rc-mid", 1200.0), ("rc-new", 5.0)] {
            TestEnv.write(#"{"sessionId":"local_\#(id)","cliSessionId":"\#(id)","cwd":"/Users/me/AI-PM","lastActivityAt":\#(ms(ago)),"remoteControlSpawn":{"ccrSessionId":"cse_1","folder":"/Users/me/AI-PM","rcChild":true}}"#,
                          to: ClaudeApp.codeFolder + "/acct/org/local_\(id).json")
        }
        let store = Store(live: false)
        store.syncClaudeApp()
        XCTAssertEqual(store.sessions.map(\.id), ["rc-new"], "older Remote Control sessions in the same folder are hidden")
        XCTAssertEqual(store.hiddenSessions.count, 2)

        // An older one whose process still runs is a second live session in that folder: it stays.
        let i = store.data.sessions.firstIndex { $0.id == "rc-mid" }!
        store.data.sessions[i].hidden = nil
        store.data.sessions[i].pid = getpid()
        store.data.sessions[i].lastActivity = Date()   // a hook event sets both
        store.syncClaudeApp()
        XCTAssertEqual(Set(store.sessions.map(\.id)), ["rc-new", "rc-mid"])
    }

    func test_A06_claudeAppProjectsBecomeProjects() {
        let old = (1...6).map { #"{"sessionId":"session_old\#($0)","folders":["Old\#($0)"],"memoryEnabled":true}"# }
        func spaces(_ extra: [String]) {
            TestEnv.write(#"{"entries":[\#((old + extra).joined(separator: ","))]}"#,
                          to: ClaudeApp.coworkFolder + "/acct/org/remote-session-spaces.json")
        }
        spaces([])
        let store = Store(live: false)
        store.syncClaudeProjects()
        let names = { Set(store.data.projects.filter { $0.claudeProject == true }.map(\.name)) }
        XCTAssertEqual(names(), ["Old2", "Old3", "Old4", "Old5", "Old6"], "first time: only the newest five")
        let untracked = store.sessions(status: .untracked)
        XCTAssertEqual(Set(untracked.map(\.title)), names(), "each gets one grey Untracked Claude session")
        XCTAssertTrue(untracked.allSatisfy { $0.agent == .claude && store.project($0.projectID)?.name == $0.title })

        spaces([#"{"sessionId":"session_new","folders":["AgentFS"]}"#])
        store.syncClaudeProjects()
        XCTAssertTrue(names().contains("AgentFS"), "a project made later is added")
        XCTAssertFalse(names().contains("Old1"))

        // Opening AgentFS again in the app adds a new entry: same card, moved up, Open goes to the new one.
        spaces([#"{"sessionId":"session_new","folders":["AgentFS"]}"#, #"{"sessionId":"session_again","folders":["AgentFS"]}"#])
        store.syncClaudeProjects()
        let agentFS = store.sessions(status: .untracked).filter { $0.title == "AgentFS" }
        XCTAssertEqual(agentFS.map(\.id), ["session_again"])
        XCTAssertEqual(agentFS.first?.lastReport, "2 cloud sessions use this folder. No names or status on this Mac",
                       "the one card says how many cloud sessions it stands for")
        XCTAssertNil(agentFS.first?.lastCommand)

        // The Claude app's log notes each command a cloud session runs on this Mac: the card shows when the last one was.
        let logFormat = "yyyy-MM-dd HH:mm:ss"
        let lastRun = localTime(in: -3600, logFormat)
        TestEnv.write("""
            \(localTime(in: -8 * 3600, logFormat)) [info] [remote-bash] vmUser=rcw-new mounts=AgentFS:rw+hide cmdLen=231
            \(lastRun) [info] [remote-bash] vmUser=rcw-again mounts=AgentFS:rw+hide,Downloads:rw+hide cmdLen=491
            \(localTime(in: -120, logFormat)) [info] [remote-bash] vmUser=rcw-someoneelse mounts=Other:rw+hide cmdLen=5
            \(localTime(in: -60, logFormat)) [info] [remote-tools-device] served get_device_info

            """, to: TestEnv.home + "/Library/Logs/Claude/main.log")
        store.syncClaudeProjects()
        let card = store.sessions(status: .untracked).first { $0.title == "AgentFS" }
        XCTAssertEqual(card?.lastReport, "2 cloud sessions use this folder · last ran a command here")
        let formatter = DateFormatter()
        formatter.dateFormat = logFormat
        XCTAssertEqual(card?.lastCommand.map(formatter.string), lastRun)

        // A removed one stays gone.
        store.remove(store.sessions(status: .untracked).first { $0.title == "Old2" }!)
        store.syncClaudeProjects()
        XCTAssertFalse(store.sessions(status: .untracked).contains { $0.title == "Old2" })

        // A session it starts on this Mac joins it instead of making a second "AgentFS".
        let project = store.projectFor(folder: "/Users/me/AgentFS")
        XCTAssertEqual(project.name, "AgentFS")
        XCTAssertEqual(project.claudeProject, true)
        XCTAssertEqual(store.data.projects.filter { $0.name == "AgentFS" }.count, 1)
    }


    func test_A07_remoteControlCopiesAreOneCard() {
        let store = Store(live: false)
        var local = Session(id: "ceb15f97", agent: .claude, machine: "Mac", folder: "/w/AgentFS", title: "AgentFS", runsIn: .ghostty)
        local.status = .working
        store.data.sessions.append(local)
        var early = Session(id: "local_b0", agent: .claude, machine: "Mac", folder: "/w/AgentFS", title: "Solve it", runsIn: .claudeApp)
        early.status = .working
        store.data.sessions.append(early)
        TestEnv.write(#"{"sessionId":"ceb15f97","bridgeSessionId":"session_01inbt","hostSessionId":"local_b0","pid":1}"#,
                      to: TestEnv.home + "/.claude/sessions/1.json")
        // The Remote Control copy in Anthropic's list uses another prefix for the same session.
        let copy = Online.CloudSession(id: "cse_01inbt", title: "lucidlink", repo: "", status: .working, created: Date(), lastActivity: Date())
        store.syncCloud([copy], agent: .claude, home: TestEnv.home + "/.claude")
        store.mergeDuplicates()
        store.syncCloud([copy], agent: .claude, home: TestEnv.home + "/.claude")
        XCTAssertEqual(store.data.sessions.map(\.id), ["ceb15f97"], "no cloud copy, no early app-record card")
        XCTAssertEqual(store.data.sessions.first?.bridgeID, "01inbt")
    }

    func test_A08_homeFolderDoesNotSwallowEverything() {
        let store = Store(live: false)
        let home = store.projectFor(folder: TestEnv.home)
        XCTAssertEqual(home.name, "Home folder")
        let deep = store.projectFor(folder: TestEnv.home + "/Documents/GitHub/AgentFS")
        XCTAssertEqual(deep.name, "AgentFS", "a folder inside home gets its own project")

        // Data from earlier versions: a project named after you, holding a subfolder's session.
        var old = home; old.name = (TestEnv.home as NSString).lastPathComponent; store.update(old)
        var s = Session(id: "s1", agent: .claude, machine: "Mac", folder: TestEnv.home + "/Code/web", title: "web")
        s.projectID = old.id
        store.data.sessions.append(s)
        store.fixHomeProject()
        XCTAssertEqual(store.project(old.id)?.name, "Home folder")
        XCTAssertEqual(store.project(store.data.sessions.first { $0.id == "s1" }?.projectID)?.name, "web")

        // A session started in the home folder itself was titled with your user name.
        var h = Session(id: "h1", agent: .claude, machine: "Mac", folder: TestEnv.home, title: (TestEnv.home as NSString).lastPathComponent)
        h.projectID = old.id
        store.data.sessions.append(h)
        store.fixHomeProject()
        XCTAssertEqual(store.data.sessions.first { $0.id == "h1" }?.title, "Home folder")
    }

    func test_A09_claudeCodesOwnSessionFileFixesStatusAndTitle() {
        let store = Store(live: false)
        func add(_ id: String, _ status: SessionStatus, pid: Int32) {
            var s = Session(id: id, agent: .claude, machine: "Mac", folder: "/w/AgentFS", title: "AgentFS", runsIn: .ghostty)
            s.status = status
            s.pid = pid
            s.statusSince = Date().addingTimeInterval(-600)
            store.data.sessions.append(s)
        }
        add("interrupted", .working, pid: 101)   // you pressed Esc: no Stop hook came
        add("parked", .working, pid: 102)        // sent to the background as job "job1abcd"
        add("job1abcd-0000", .finished, pid: 103)
        add("cleared", .finished, pid: 101)      // /clear in the same process started "interrupted"
        let now = Date().timeIntervalSince1970 * 1000
        TestEnv.write(#"{"pid":101,"sessionId":"interrupted","status":"idle","statusUpdatedAt":\#(now),"name":"LucidLink release tests","nameSource":"auto"}"#,
                      to: TestEnv.home + "/.claude/sessions/101.json")
        TestEnv.write(#"{"pid":102,"sessionId":"parked","status":"busy","statusUpdatedAt":\#(now),"parkedJobId":"job1abcd","name":"agentfs-9c","nameSource":"derived"}"#,
                      to: TestEnv.home + "/.claude/sessions/102.json")
        store.mergeDuplicates()
        let byID = Dictionary(uniqueKeysWithValues: store.data.sessions.map { ($0.id, $0) })
        XCTAssertEqual(byID["interrupted"]?.status, .finished, "Claude Code says idle again")
        XCTAssertEqual(byID["interrupted"]?.title, "LucidLink release tests")
        XCTAssertEqual(byID["parked"]?.status, .stopped)
        XCTAssertEqual(byID["parked"]?.hidden, true, "its work goes on in the job's card")
        XCTAssertEqual(byID["parked"]?.title, "AgentFS", "a name made from the folder says nothing new")
        XCTAssertEqual(byID["cleared"]?.status, .stopped, "its process now runs another session")
        XCTAssertEqual(byID["job1abcd-0000"]?.status, .finished)
    }

    func test_A10_sessionsWithoutAFolderShareOneUnsorted() {
        let store = Store(live: false)
        XCTAssertEqual(store.projectFor(folder: "").id, store.projectFor(folder: "").id)
        XCTAssertEqual(store.data.projects.filter { $0.name == "Unsorted" }.count, 1)

        // Data from earlier versions: several Unsorted projects.
        let extra = Project(name: "Unsorted")
        store.update(extra)
        var s = Session(id: "agy1", agent: .agy, machine: "Mac", folder: "", title: "")
        s.projectID = extra.id
        store.data.sessions.append(s)
        store.mergeUnsorted()
        XCTAssertEqual(store.data.projects.filter { $0.name == "Unsorted" }.count, 1)
        XCTAssertEqual(store.project(store.data.sessions.first?.projectID)?.name, "Unsorted")
        XCTAssertEqual(store.data.sessions.first?.title, "Antigravity", "its empty title is filled in too")

        // An agent that sends no folder gets its name as the title, not an empty one.
        sendEvent(.agy, "PreInvocation", session: "agy2", cwd: "")
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first { $0.id == "agy2" }?.title, "Antigravity")
        sendEvent(.claude, "SessionStart", session: "home1", cwd: TestEnv.home)
        store.processEvents()
        XCTAssertEqual(store.data.sessions.first { $0.id == "home1" }?.title, "Home folder", "not your user name")
    }

    func test_A11_claudeProjectThreadsGetTheirOwnNames() {
        // What the app leaves for a project thread it never titled, and the thread's transcript.
        func thread(_ id: String, title: String, ago: Double) {
            TestEnv.write(#"{"sessionId":"local_\#(id)","cliSessionId":"\#(id)","cwd":"/Users/me/AI-PM","title":"\#(title)","lastActivityAt":\#(ms(ago)),"remoteControlSpawn":{"ccrSessionId":"cse_\#(id)","folder":"/Users/me/AI-PM","projectThreadChild":true,"rcChild":true}}"#,
                          to: ClaudeApp.codeFolder + "/acct/org/local_\(id).json")
        }
        func transcript(_ id: String, _ prompt: String) {
            let line = try! JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": prompt]])
            TestEnv.write(#"{"type":"queue-operation"}"# + "\n" + String(decoding: line, as: UTF8.self) + "\n",
                          to: TestEnv.home + "/.claude/projects/-Users-me-AI-PM/\(id).jsonl")
        }
        thread("t1", title: "Local session (from a project)", ago: 600)
        transcript("t1", #"@"/Users/me/.claude/uploads/t1/a.png" <wake reason="mention"><project id="p"><message trigger="true" from="human" id="m1">can you do a bug search for stuff like this? it is frustrating<attachment kind="image" name="a.png"></attachment></message></project></wake>"#)
        thread("t2", title: "Local session (from a project)", ago: 300)
        transcript("t2", #"<relay from="coordinator"><cited author="user">also not sure what this is?????</cited><note>Add a trash button on the far right of each card. Do only the first part.</note></relay>"#)
        thread("t3", title: "Local session (from a project)", ago: 200)
        transcript("t3", #"<relay from="coordinator"><note>Fix the Safari export button. It does nothing when clicked on Safari 18, see the screenshot in the project chat for what Iman saw there</note></relay>"#)
        thread("t4", title: "Run release tests", ago: 100)

        let store = Store(live: false)
        store.syncClaudeApp()
        let byID = Dictionary(uniqueKeysWithValues: store.data.sessions.map { ($0.id, $0) })
        XCTAssertEqual(byID["t1"]?.title, "can you do a bug search for stuff like this?", "the person's own first request, not the project name")
        XCTAssertEqual(byID["t2"]?.title, "Add a trash button on the far right of each card", "the coordinator's note is the task; the message quoted with it is only context")
        XCTAssertEqual(byID["t3"]?.title, "Fix the Safari export button")
        XCTAssertEqual(byID["t4"]?.title, "Run release tests", "the app's own title comes first")
        XCTAssertEqual(store.hiddenSessions.count, 0, "each thread is its own work, not a Remote Control reconnect")

        // When the app titles the thread later, its title replaces the guess; a name you gave stays.
        thread("t1", title: "Hunt AgentSignal bugs", ago: 50)
        let i = store.data.sessions.firstIndex { $0.id == "t2" }!
        store.data.sessions[i].title = "Mine"
        store.data.sessions[i].renamed = true
        thread("t2", title: "Add trash button", ago: 40)
        store.syncClaudeApp()
        XCTAssertEqual(store.data.sessions.first { $0.id == "t1" }?.title, "Hunt AgentSignal bugs")
        XCTAssertEqual(store.data.sessions.first { $0.id == "t2" }?.title, "Mine")

        // A thread with no text (only a picture) keeps the folder name.
        XCTAssertEqual(ClaudeApp.firstAsk(transcriptHead: [#"{"type":"user","message":{"content":"<wake><message id=\"m\"><attachment kind=\"image\"></attachment></message></wake>"}}"#]), "")
    }

    func test_A12_terminalSessionsInOneFolderGetClaudeCodesOwnNames() {
        let store = Store(live: false)
        func transcript(_ id: String, _ lines: [String]) -> String {
            let path = TestEnv.home + "/.claude/projects/-w-AgentFS/\(id).jsonl"
            TestEnv.write(lines.joined(separator: "\n") + "\n", to: path)
            return path
        }
        func prompt(_ text: String) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": text]]), as: UTF8.self)
        }
        // Three sessions started in the same folder: all are first titled "AgentFS".
        for id in ["named", "renamed-by-you", "asked", "empty"] {
            sendEvent(.claude, "SessionStart", session: id, cwd: "/w/AgentFS", payload: ["transcript_path": .string(TestEnv.home + "/.claude/projects/-w-AgentFS/\(id).jsonl")])
        }
        store.processEvents()
        XCTAssertEqual(Set(store.data.sessions.map(\.title)), ["AgentFS"])

        _ = transcript("named", [prompt("Run the race test"), #"{"type":"ai-title","aiTitle":"Race test","sessionId":"named"}"#,
                                 prompt(#"a message that quotes {"type":"ai-title","aiTitle":"Not this"}"#),
                                 #"{"type":"ai-title","aiTitle":"LucidLink race test","sessionId":"named"}"#, prompt("and again")])
        _ = transcript("renamed-by-you", [#"{"type":"ai-title","aiTitle":"Sync tests","sessionId":"x"}"#,
                                          #"{"type":"custom-title","customTitle":"My sync run","sessionId":"x"}"#,
                                          #"{"type":"ai-title","aiTitle":"Sync tests, round 2","sessionId":"x"}"#])
        _ = transcript("asked", [prompt("<local-command-caveat>Caveat: the messages below were generated by a command.</local-command-caveat>"),
                                 prompt("see how we have been using lucidlink? I want the same for rsync")])
        _ = transcript("empty", [#"{"type":"mode","mode":"default"}"#])
        store.nameClaudeSessions()
        func title(_ id: String) -> String? { store.data.sessions.first { $0.id == id }?.title }
        XCTAssertEqual(title("named"), "LucidLink race test", "Claude Code's newest name for the session")
        XCTAssertEqual(title("renamed-by-you"), "My sync run", "a name you typed with /rename comes first")
        XCTAssertEqual(title("asked"), "see how we have been using lucidlink?", "not named yet: your first request")
        XCTAssertEqual(title("empty"), "AgentFS", "nothing was asked, so the folder name stays")

        // Claude Code renames the session later: the card follows. A name you gave the card stays.
        var mine = store.data.sessions.first { $0.id == "asked" }!
        mine.title = "Mine"
        store.update(mine)
        Thread.sleep(forTimeInterval: 1.1)   // file times have one-second steps on some disks
        _ = transcript("named", [#"{"type":"ai-title","aiTitle":"LucidLink race test, fixed","sessionId":"named"}"#])
        _ = transcript("asked", [#"{"type":"ai-title","aiTitle":"rsync sandbox","sessionId":"asked"}"#])
        store.nameClaudeSessions()
        XCTAssertEqual(title("named"), "LucidLink race test, fixed")
        XCTAssertEqual(title("asked"), "Mine")

        // A session from before AgentSignal kept requests gets its latest one from the transcript.
        XCTAssertNil(store.data.sessions.first { $0.id == "empty" }?.lastAsk)
        Thread.sleep(forTimeInterval: 1.1)
        _ = transcript("empty", [#"{"type":"last-prompt","lastPrompt":"run the tests on discovery","leafUuid":"1","sessionId":"empty"}"#,
                                 #"{"type":"last-prompt","lastPrompt":"then on hpc-transfer once that is done","leafUuid":"2","sessionId":"empty"}"#,
                                 #"{"type":"last-prompt","leafUuid":"3","sessionId":"empty"}"#])
        store.nameClaudeSessions()
        XCTAssertEqual(store.data.sessions.first { $0.id == "empty" }?.lastAsk, "then on hpc-transfer once that is done")
    }

    func test_A13_threadsNameThemselvesAndCardsSayWhereTheyStand() {
        let dir = TestEnv.home + "/.claude/projects/-Users-me-AI-PM/"
        func record(_ id: String, title: String, extra: String = "") {
            TestEnv.write(#"{"sessionId":"local_\#(id)","cliSessionId":"\#(id)","cwd":"/Users/me/AI-PM","title":"\#(title)","lastActivityAt":\#(ms(900))\#(extra),"remoteControlSpawn":{"ccrSessionId":"cse_\#(id)","projectThreadChild":true}}"#,
                          to: ClaudeApp.codeFolder + "/acct/org/local_\(id).json")
        }
        func line(_ object: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self) }
        // Written the way Claude Code writes a tool call: the name, then its input.
        func call(_ tool: String, _ input: [String: Any]) -> String {
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"mcp__projects__\#(tool)","input":\#(line(input))}]}}"#
        }
        func said(_ text: String) -> String { line(["type": "user", "message": ["role": "user", "content": text]]) }
        let relay = said(#"<relay from="coordinator"><cited author="user">hmm?</cited><note>Hunt for grouping bugs in the tracker.</note></relay>"#)

        // Renamed itself twice: the newest name wins, also over the title the app gave it at the start.
        record("renamed", title: "Fix thread names")
        TestEnv.write([relay, call("update_progress_checklist", ["text": "Fix the names\n\n✱ Look"]), call("rename_thread", ["title": "Make cards informative"]),
                       said(#"a result that quotes rename_thread","input":{"title":"Not this"}"#),
                       call("rename_thread", ["title": "Make AgentSignal more informative"])].joined(separator: "\n") + "\n", to: dir + "renamed.jsonl")
        // Untitled by the app and never renamed: the heading of its first task list.
        record("tasks", title: "Local session (from a project)")
        TestEnv.write([relay, call("update_progress_checklist", ["text": "Release tests, Mac to Mac\n\n✱ Run"]),
                       call("update_progress_checklist", ["text": "Tonight's work\n\n✱ Go"])].joined(separator: "\n") + "\n", to: dir + "tasks.jsonl")
        // Nothing but what it was sent: the coordinator's note.
        record("bare", title: "Local session (from a project)", extra: #","lastAssistantUuid":"a9","postTurnSummaryFor":"a9","postTurnSummary":{"status_category":"completed","status_detail":"build installed; live checks pass","needs_action":""}"#)
        TestEnv.write(relay + "\n", to: dir + "bare.jsonl")

        // Claude Code can also write the app's default name into the transcript as the session's title.
        let defaultName = #"{"type":"ai-title","aiTitle":"Local session (from a project)","sessionId":"x"}"#
        record("default", title: "Local session (from a project)")
        TestEnv.write([relay, defaultName, call("update_progress_checklist", ["text": "Restore the names\n\n✱ Look"]), defaultName].joined(separator: "\n") + "\n", to: dir + "default.jsonl")
        record("titled", title: "Local session (from a project)")
        TestEnv.write([relay, #"{"type":"ai-title","aiTitle":"Export tests","sessionId":"x"}"#, defaultName].joined(separator: "\n") + "\n", to: dir + "titled.jsonl")

        let store = Store(live: false)
        for id in ["renamed", "tasks", "bare", "default", "titled"] {
            sendEvent(.claude, "UserPromptSubmit", session: id, cwd: "/Users/me/AI-PM",
                      payload: ["transcript_path": .string(dir + id + ".jsonl"), "prompt": .string("```\nremote: Total 107 (delta 80)\n```\nis the release out?")])
        }
        store.processEvents()
        store.syncClaudeApp()
        store.nameClaudeSessions()
        store.syncClaudeApp()   // the app's record must not take the name back
        func card(_ id: String) -> Session? { store.data.sessions.first { $0.id == id } }
        XCTAssertEqual(card("renamed")?.title, "Make AgentSignal more informative")
        XCTAssertEqual(card("tasks")?.title, "Release tests, Mac to Mac")
        XCTAssertEqual(card("bare")?.title, "Hunt for grouping bugs in the tracker")
        XCTAssertEqual(card("default")?.title, "Restore the names", "the app's default name is never shown")
        XCTAssertEqual(card("titled")?.title, "Export tests", "a real name from before the default one still counts")
        XCTAssertEqual(card("bare")?.lastAsk, "is the release out?", "pasted output is left out of the request line")
        XCTAssertEqual(card("bare")?.lastReport, "build installed; live checks pass", "the app's note on where it stands")
        XCTAssertNil(card("tasks")?.lastReport)

        // An older AgentSignal ran in between and dropped the note that a title was a guess: a title
        // that is word for word an old guess is still replaced by a better one.
        record("lost", title: "Local session (from a project)")
        TestEnv.write([relay, call("update_progress_checklist", ["text": "Hunt grouping bugs\n\n✱ Look"])].joined(separator: "\n") + "\n", to: dir + "lost.jsonl")
        var lost = Session(id: "lost", agent: .claude, machine: "m", folder: "/Users/me/AI-PM", title: "hmm?", runsIn: .claudeApp)
        lost.transcriptPath = dir + "lost.jsonl"
        store.data.sessions.append(lost)
        store.nameClaudeSessions()
        XCTAssertEqual(card("lost")?.title, "Hunt grouping bugs")

        // A reply you wrote in the project chat arrives with its marker and the quoted line: only your words are kept.
        sendEvent(.claude, "UserPromptSubmit", session: "tasks", cwd: "/Users/me/AI-PM", payload: ["prompt": .string(
            "<relay><cited author=\"user\">&lt;!-- reply 1 --&gt;\n&gt; I'll work on making the card titles…\n\n\nI think that is a session we&#39;ve been working on</cited><note>n</note></relay>")])
        store.processEvents()
        XCTAssertEqual(card("tasks")?.lastAsk, "I think that is a session we've been working on")

        // A new request makes that note old news.
        sendEvent(.claude, "UserPromptSubmit", session: "bare", cwd: "/Users/me/AI-PM", payload: ["prompt": .string("now release it")])
        store.processEvents()
        XCTAssertNil(card("bare")?.lastReport)

        // A terminal session with Remote Control that Claude Code hasn't named yet: the name of its
        // copy in Anthropic's list. Claude Code's own name replaces it once there is one.
        sendEvent(.claude, "UserPromptSubmit", session: "term", cwd: "/w/AgentFS", payload: ["transcript_path": .string(dir + "term.jsonl")])
        store.processEvents()
        TestEnv.write(#"{"type":"mode","mode":"default"}"# + "\n", to: dir + "term.jsonl")
        let i = store.data.sessions.firstIndex { $0.id == "term" }!
        store.data.sessions[i].bridgeID = "01abc"
        store.syncCloud([Online.CloudSession(id: "cse_01abc", title: "rsync.net test", repo: "", status: .finished, created: now, lastActivity: now, remoteControl: true)],
                        agent: .claude, home: TestEnv.home + "/.claude")
        store.nameClaudeSessions()
        XCTAssertEqual(card("term")?.title, "rsync.net test")
        Thread.sleep(forTimeInterval: 1.1)
        TestEnv.write(#"{"type":"ai-title","aiTitle":"rsync.net sandbox modeled on LucidLink","sessionId":"term"}"# + "\n", to: dir + "term.jsonl")
        store.nameClaudeSessions()
        XCTAssertEqual(card("term")?.title, "rsync.net sandbox modeled on LucidLink")
        XCTAssertEqual(store.data.sessions.filter { $0.runsIn == .cloud }.count, 0, "the copy still gets no card of its own")
    }

    func test_A14_statusYouSetStaysUntilTheSessionChanges() {
        // A project thread the app says is waiting for you, as in the popover's "Needs you" section.
        func record(ago: Double, extra: String = #","interruptedAwaitingPerson":true"#) {
            TestEnv.write(#"{"sessionId":"local_t9","cliSessionId":"t9","cwd":"/Users/me/agent-deck-test","title":"Memory fix PR","lastActivityAt":\#(ms(ago))\#(extra),"remoteControlSpawn":{"ccrSessionId":"cse_t9","folder":"/Users/me/agent-deck-test","projectThreadChild":true,"rcChild":true}}"#,
                          to: ClaudeApp.codeFolder + "/acct/org/local_t9.json")
        }
        let store = Store(live: false)
        func status() -> SessionStatus? { store.data.sessions.first { $0.id == "t9" }?.status }
        record(ago: 60)
        store.syncClaudeApp()
        XCTAssertEqual(status(), .needsYou)

        // ✓ and ■ stick: the app's record still says waiting, but nothing new happened there.
        store.setStatus(store.data.sessions.first { $0.id == "t9" }!, .finished)
        store.syncClaudeApp()
        XCTAssertEqual(status(), .finished, "the app's old record doesn't take your ✓ back")
        store.setStatus(store.data.sessions.first { $0.id == "t9" }!, .stopped)
        store.syncClaudeApp()
        XCTAssertEqual(status(), .stopped, "nor your ■")

        // The thread does something new (answered elsewhere and working again): it is followed again.
        record(ago: -60, extra: "")
        store.syncClaudeApp()
        XCTAssertEqual(status(), .working)
        // And a new question after that shows as Needs you.
        record(ago: -120)
        store.syncClaudeApp()
        XCTAssertEqual(status(), .needsYou)

        // The same for a thread read from the cloud.
        let waiting = Online.CloudSession(id: "session_9", title: "Cloud thread", repo: "", status: .needsYou,
                                          created: now.addingTimeInterval(-600), lastActivity: now.addingTimeInterval(-60))
        store.syncProjectThread(waiting, folder: "agent-deck-test")
        store.setStatus(store.data.sessions.first { $0.id == "session_9" }!, .finished)
        store.syncProjectThread(waiting, folder: "agent-deck-test")
        XCTAssertEqual(store.data.sessions.first { $0.id == "session_9" }?.status, .finished)
        var later = waiting; later.lastActivity = Date().addingTimeInterval(60)
        store.syncProjectThread(later, folder: "agent-deck-test")
        XCTAssertEqual(store.data.sessions.first { $0.id == "session_9" }?.status, .finished,
                       "the cloud's activity time moves on without a new turn: that alone doesn't bring it back")
        var again = later; again.report = "Asks which mesh size to use"
        store.syncProjectThread(again, folder: "agent-deck-test")
        XCTAssertEqual(store.data.sessions.first { $0.id == "session_9" }?.status, .needsYou, "a new question shows again")
    }

    func test_A15_hiddenAndRemovedCloudCardsStayAway() {
        let store = Store(live: false)
        func card(_ id: String) -> Session? { store.data.sessions.first { $0.id == id } }
        var thread = Online.CloudSession(id: "session_h", title: "Meshing and CFD", repo: "", status: .finished,
                                         created: now.addingTimeInterval(-600), lastActivity: now.addingTimeInterval(-60))
        thread.report = "The README describes all three"
        store.syncProjectThread(thread, folder: "Three-Hour-Research")

        // Hidden: the cloud's newer activity time alone doesn't bring it back; a new turn does.
        store.setHidden(card("session_h")!, true)
        thread.lastActivity = Date().addingTimeInterval(60)
        store.syncProjectThread(thread, folder: "Three-Hour-Research")
        XCTAssertEqual(card("session_h")?.hidden, true)
        thread.status = .stopped   // the cloud calls a thread quiet for 2 hours stopped
        store.syncProjectThread(thread, folder: "Three-Hour-Research")
        XCTAssertEqual(card("session_h")?.hidden, true, "going quiet doesn't bring it back")
        XCTAssertEqual(card("session_h")?.status, .stopped)
        thread.status = .working
        store.syncProjectThread(thread, folder: "Three-Hour-Research")
        XCTAssertNil(card("session_h")?.hidden, "working again: it's back")

        // Stopped, then hidden: still stays away while nothing new happens.
        thread.status = .finished
        store.syncProjectThread(thread, folder: "Three-Hour-Research")
        store.setStatus(card("session_h")!, .stopped)
        store.setHidden(card("session_h")!, true)
        thread.lastActivity = Date().addingTimeInterval(120)
        store.syncProjectThread(thread, folder: "Three-Hour-Research")
        XCTAssertEqual(card("session_h")?.status, .stopped)
        XCTAssertEqual(card("session_h")?.hidden, true)

        // Removed for good: the cloud and the Claude app don't add it again.
        store.remove(card("session_h")!)
        store.syncProjectThread(thread, folder: "Three-Hour-Research")
        store.syncCloud([thread], agent: .claude, home: TestEnv.home + "/.claude")
        XCTAssertNil(card("session_h"))
    }

    func test_A16_removedAndHiddenSurviveUpdates() {
        defer {
            UserDefaults.standard.removeObject(forKey: "removedSessions")
            UserDefaults.standard.removeObject(forKey: "knownClaudeProjectSessions")
        }
        let store = Store(live: false)
        func card(_ store: Store, _ id: String) -> Session? { store.data.sessions.first { $0.id == id } }

        // The early app-record card was hidden: the card that replaces it stays hidden.
        var local = Session(id: "ceb15f97", agent: .claude, machine: "Mac", folder: "/w/AgentFS", title: "AgentFS", runsIn: .ghostty)
        local.status = .working
        store.data.sessions.append(local)
        var early = Session(id: "local_b0", agent: .claude, machine: "Mac", folder: "/w/AgentFS", title: "Solve it", runsIn: .claudeApp)
        early.status = .working
        early.hidden = true
        store.data.sessions.append(early)
        TestEnv.write(#"{"sessionId":"ceb15f97","hostSessionId":"local_b0","pid":1}"#, to: TestEnv.home + "/.claude/sessions/1.json")
        store.mergeDuplicates()
        XCTAssertEqual(store.data.sessions.map(\.id), ["ceb15f97"])
        XCTAssertEqual(card(store, "ceb15f97")?.hidden, true)

        // Removing a project remembers its cards, so the cloud adds neither them nor the project back.
        let thread = Online.CloudSession(id: "session_p", title: "Mesh", repo: "", status: .finished,
                                         created: now.addingTimeInterval(-600), lastActivity: now.addingTimeInterval(-60))
        store.syncProjectThread(thread, folder: "Research")
        store.remove(store.data.projects.first { $0.name == "Research" }!)
        store.syncProjectThread(thread, folder: "Research")
        XCTAssertNil(card(store, "session_p"))
        XCTAssertNil(store.data.projects.first { $0.name == "Research" })

        // Reinstalling or updating starts from the same data.json, so all of it holds.
        let again = Store(live: false)
        again.syncProjectThread(thread, folder: "Research")
        XCTAssertNil(card(again, "session_p"))
        XCTAssertEqual(card(again, "ceb15f97")?.hidden, true)

        // Lists that earlier versions kept in the app's settings move into data.json.
        UserDefaults.standard.set(["old_removed"], forKey: "removedSessions")
        UserDefaults.standard.set(["space1"], forKey: "knownClaudeProjectSessions")
        again.moveListsFromSettings()
        XCTAssertTrue(again.wasRemoved("old_removed"))
        XCTAssertTrue(again.wasRemoved("session_p"))
        XCTAssertEqual(again.data.knownClaudeProjects, ["space1"])
        XCTAssertNil(UserDefaults.standard.object(forKey: "removedSessions"))
    }
}
