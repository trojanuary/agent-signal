import XCTest
@testable import AgentSignal

/// Stories about what a card is called and what its second line says, over a session's life.
/// Transcripts are written as Claude Code writes them: one JSON record per line.
@MainActor
final class TitlesOverTimeTests: ReplayTestCase {

    /// One user message as a line of the transcript.
    private func said(_ text: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": text]]), as: UTF8.self)
    }

    /// Writes a transcript for session `name` and returns its path (the hook's transcript_path).
    private func transcript(_ name: String, _ lines: [String]) -> String {
        let path = Paths.home + "/.claude/projects/-w-app/\(name).jsonl"
        TestEnv.write(lines.joined(separator: "\n") + "\n", to: path)
        return path
    }

    // MARK: Names over a session's life

    // Folder name, then the first request, then Claude's own name, then /rename: the typed name wins, also after a restart.
    func test_slashRenameWinsOverClaudesNameAfterRestart() {
        let path = transcript("s1", [#"{"type":"mode","mode":"default"}"#])
        claude("SessionStart", "s1", folder: "/w/app", more: ["transcript_path": path])
        tick()
        XCTAssertEqual(card("s1")?.title, "app", "a new terminal session is first named after its folder")
        Thread.sleep(forTimeInterval: 1.1)
        _ = transcript("s1", [said("Fix the login bug")])
        claude("UserPromptSubmit", "s1", folder: "/w/app", more: ["transcript_path": path, "prompt": "Fix the login bug"])
        tick()
        XCTAssertEqual(card("s1")?.title, "Fix the login bug", "no name from Claude Code yet: your first request")
        Thread.sleep(forTimeInterval: 1.1)
        _ = transcript("s1", [said("Fix the login bug"), #"{"type":"ai-title","aiTitle":"Login bug fix","sessionId":"s1"}"#])
        tick()
        XCTAssertEqual(card("s1")?.title, "Login bug fix")
        Thread.sleep(forTimeInterval: 1.1)
        _ = transcript("s1", [said("Fix the login bug"), #"{"type":"ai-title","aiTitle":"Login bug fix","sessionId":"s1"}"#,
                              #"{"type":"custom-title","customTitle":"Auth sprint","sessionId":"s1"}"#])
        tick()
        XCTAssertEqual(card("s1")?.title, "Auth sprint")
        restart()
        XCTAssertEqual(card("s1")?.title, "Auth sprint", "still the typed name after the app restarts")
        claude("UserPromptSubmit", "s1", folder: "/w/app", more: ["transcript_path": path, "prompt": "Now the signup form"])
        tick()
        XCTAssertEqual(card("s1")?.title, "Auth sprint", "a new request does not rename the card")
        XCTAssertEqual(card("s1")?.lastAsk, "Now the signup form", "the second line shows the new request")
    }

    // A name you gave with the pencil stays when Claude Code renames the session later, and after a restart.
    func test_pencilNameSurvivesClaudeRenameAndRestart() {
        let path = transcript("s1", [said("Write the export tests")])
        claude("UserPromptSubmit", "s1", folder: "/w/app", more: ["transcript_path": path, "prompt": "Write the export tests"])
        tick()
        var mine = card("s1")!
        mine.title = "Export tests"
        store.update(mine)
        Thread.sleep(forTimeInterval: 1.1)
        _ = transcript("s1", [said("Write the export tests"), #"{"type":"ai-title","aiTitle":"Export test suite","sessionId":"s1"}"#])
        tick()
        XCTAssertEqual(card("s1")?.title, "Export tests", "the pencil name is never replaced")
        restart()
        XCTAssertEqual(card("s1")?.title, "Export tests")
        XCTAssertEqual(card("s1")?.renamed, true)
    }

    // The app gives a Claude app card its title; the card keeps that title after a restart.
    func test_claudeAppTitleReplacesGuessAndSurvivesRestart() {
        let path = transcript("s2", [said("Hunt for grouping bugs")])
        claude("UserPromptSubmit", "s2", folder: "/w/app", more: ["transcript_path": path, "prompt": "Hunt for grouping bugs"])
        tick()
        claudeApp("s2", title: "Grouping bug hunt", folder: "/w/app")
        store.syncClaudeApp()
        XCTAssertEqual(card("s2")?.title, "Grouping bug hunt", "the app's title replaces our guess")
        restart()
        XCTAssertEqual(card("s2")?.title, "Grouping bug hunt")
    }

    // Claude Code's newest rename is cut off in the middle of a line (the file was being written): the older full rename still counts.
    func test_truncatedNewestRenameKeepsEarlierRename() {
        let path = transcript("s3", [said("Sync the folders"), #"{"type":"custom-title","customTitle":"My sync run","sessionId":"s3"}"#,
                                    #"{"type":"ai-title","aiTitle":"Folder sync","sessionId":"s3"}"#,
                                    #"{"type":"custom-title","customTit"#])
        claude("UserPromptSubmit", "s3", folder: "/w/app", more: ["transcript_path": path, "prompt": "Sync the folders"])
        tick()
        XCTAssertEqual(card("s3")?.title, "My sync run", "the rename that was written in full is still the name")
        restart()
        XCTAssertEqual(card("s3")?.title, "My sync run")
    }

    // Several sessions in one folder: each keeps its own name when the app restarts.
    func test_threeSessionsInOneFolderKeepTheirOwnNamesAcrossRestarts() {
        let a = transcript("a", [said("Check the cache"), #"{"type":"ai-title","aiTitle":"Cache check","sessionId":"a"}"#])
        let b = transcript("b", [said("Bump the version")])
        let c = transcript("c", [#"{"type":"mode","mode":"default"}"#])
        claude("UserPromptSubmit", "a", folder: "/w/app", more: ["transcript_path": a, "prompt": "Check the cache"])
        claude("UserPromptSubmit", "b", folder: "/w/app", more: ["transcript_path": b, "prompt": "Bump the version"])
        claude("SessionStart", "c", folder: "/w/app", more: ["transcript_path": c])
        tick()
        XCTAssertEqual(card("a")?.title, "Cache check")
        XCTAssertEqual(card("b")?.title, "Bump the version")
        XCTAssertEqual(card("c")?.title, "app", "nothing asked yet: the folder name")
        restart()
        XCTAssertEqual(card("a")?.title, "Cache check")
        XCTAssertEqual(card("b")?.title, "Bump the version")
        XCTAssertEqual(card("c")?.title, "app")
    }

    // A request, then an empty prompt: the second line still shows the real request, also after a restart.
    func test_emptyPromptDoesNotEraseTheSecondLine() {
        let path = transcript("s4", [said("Run the migration")])
        claude("UserPromptSubmit", "s4", folder: "/w/app", more: ["transcript_path": path, "prompt": "Run the migration"])
        tick()
        claude("UserPromptSubmit", "s4", folder: "/w/app", more: ["transcript_path": path, "prompt": ""])
        tick()
        XCTAssertEqual(card("s4")?.lastAsk, "Run the migration", "an empty prompt says nothing new")
        restart()
        XCTAssertEqual(card("s4")?.lastAsk, "Run the migration")
    }

    // MARK: "Local session (from a project)", the Claude app's default name

    /// The default name as Claude Code writes it into the transcript of a Claude project thread, often many times.
    private let defaultName = #"{"type":"ai-title","aiTitle":"Local session (from a project)","sessionId":"p1"}"#
    private let note = #"<relay from="coordinator"><note>Find the missing Codex session. Change nothing.</note></relay>"#

    /// A project thread on this Mac that the app never titled: its record, its transcript and a hook event.
    private func projectThread(_ lines: [String]) {
        let path = transcript("p1", lines)
        claudeApp("p1", title: "Local session (from a project)", folder: "/w/app",
                  more: #","titleSource":"auto","remoteControlSpawn":{"ccrSessionId":"cse_p1","projectThreadChild":true}"#)
        claude("UserPromptSubmit", "p1", folder: "/w/app", more: ["transcript_path": path])
        tick()
    }

    // The default name turns up in the transcript after the card has a good name: the name stays, also after a restart.
    func test_defaultNameInTranscriptDoesNotReplaceTheRequest() {
        projectThread([said(note)])
        XCTAssertEqual(card("p1")?.title, "Find the missing Codex session")
        Thread.sleep(forTimeInterval: 1.1)
        projectThread([said(note)] + Array(repeating: defaultName, count: 34))
        XCTAssertEqual(card("p1")?.title, "Find the missing Codex session")
        restart()
        tick()
        XCTAssertEqual(card("p1")?.title, "Find the missing Codex session")
    }

    // An earlier version already put the default name on the card: it gets its real name back.
    func test_cardAlreadyShowingTheDefaultNameIsCorrected() {
        projectThread([said(note), defaultName])
        let i = store.data.sessions.firstIndex { $0.id == "p1" }!
        store.data.sessions[i].title = "Local session (from a project)"
        store.data.sessions[i].guessedTitle = true
        Thread.sleep(forTimeInterval: 1.1)
        projectThread([said(note), defaultName, defaultName])
        XCTAssertEqual(card("p1")?.title, "Find the missing Codex session")
    }

    // A real title counts whether it comes before or after the default name.
    func test_realTitleWinsOverTheDefaultNameInAnyOrder() {
        projectThread([said(note), defaultName, #"{"type":"ai-title","aiTitle":"Missing session hunt","sessionId":"p1"}"#])
        XCTAssertEqual(card("p1")?.title, "Missing session hunt")
        Thread.sleep(forTimeInterval: 1.1)
        projectThread([said(note), #"{"type":"ai-title","aiTitle":"Codex session found","sessionId":"p1"}"#, defaultName])
        XCTAssertEqual(card("p1")?.title, "Codex session found")
    }

    // Nothing but the default name, in every file that can hold one: the card shows the project's folder.
    func test_onlyTheDefaultNameShowsTheFolder() {
        claudeSays("busy", "p1", more: #","name":"Local session (from a project)","nameSource":"auto""#)
        projectThread([defaultName, defaultName])
        XCTAssertEqual(card("p1")?.title, "app")
        restart()
        tick()
        XCTAssertEqual(card("p1")?.title, "app")
    }

    // MARK: A project thread whose title can't be looked up

    /// The heading of the task list a session on this Mac sends to its thread, or a report when `status` is empty.
    private func sent(_ text: String, status: String = #","live_status":"update""#) -> String {
        let message = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
        return #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"mcp__claude-code-remote__send_message","input":{"session_id":"@parent","visibility":"posted_to_shared_channel"\#(status),"message":\#(message)}}]}}"#
    }

    /// Your own message in the thread, as it reaches a session on this Mac.
    private func yours(_ text: String, from: String = "human") -> String {
        said(#"@"/Users/me/a.png" <wake reason="mention"><project id="p" type="project"><message trigger="true" from="\#(from)" trust="principal" id="m1">\#(text)<attachment kind="image" name="a.png"></attachment></message></project></wake>"#)
    }

    // The task list names the card; a report sent the same way, or a quoted list, doesn't.
    func test_taskListSentToTheThreadNamesTheCard() {
        projectThread([said(note), yours("where did my Codex session go?"), said(sent("Quoted list")), sent("Found it, all done", status: ""),
                       sent("Finding the missing session\n\n✱ Look"), sent("Second job\n\n✱ Go")])
        XCTAssertEqual(card("p1")?.title, "Finding the missing session")
    }

    // No task list: your own message names the card, not the instructions written for the session.
    func test_yourMessageBeatsTheInstructions() {
        projectThread([said(note), yours("system words here", from: "system"), yours("?"), yours("where did my Codex session go? I can&#39;t find it"), defaultName])
        XCTAssertEqual(card("p1")?.title, "where did my Codex session go?")
        restart()
        XCTAssertEqual(card("p1")?.title, "where did my Codex session go?")
    }

    // Dots at the end of the sentence aren't part of the name.
    func test_dotsAtTheEndAreLeftOut() {
        projectThread([said(note), yours("check the claude code... it is slow")])
        XCTAssertEqual(card("p1")?.title, "check the claude code")
    }

    // Only "?" or a picture from you: the instructions say more.
    func test_aMessageThatSaysTooLittleLeavesTheInstructions() {
        projectThread([said(note), yours("?"), yours("")])
        XCTAssertEqual(card("p1")?.title, "Find the missing Codex session")
    }

    // MARK: Odd first requests

    // A request with a code block: the pasted output is left out of the name, the words around it are the name.
    func test_codeBlockIsLeftOutOfTheName() {
        let text = "```\nremote: Total 107 (delta 80)\n```\nis the release out?"
        let path = transcript("s5", [said(text)])
        claude("UserPromptSubmit", "s5", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        tick()
        XCTAssertEqual(card("s5")?.title, "is the release out?")
        XCTAssertEqual(card("s5")?.lastAsk, "is the release out?")
        restart()
        XCTAssertEqual(card("s5")?.title, "is the release out?")
    }

    // Emoji, Japanese and right-to-left text in the first request come through whole.
    func test_emojiJapaneseAndRightToLeftRequestsKeepTheirText() {
        let texts = ["Fix the 🐛 in login 🚀", "ログインのバグを直してください", "أصلح خطأ تسجيل الدخول"]
        for (i, text) in texts.enumerated() {
            let path = transcript("u\(i)", [said(text)])
            claude("UserPromptSubmit", "u\(i)", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        }
        tick()
        XCTAssertEqual(card("u0")?.title, "Fix the 🐛 in login 🚀")
        XCTAssertEqual(card("u1")?.title, "ログインのバグを直してください")
        XCTAssertEqual(card("u2")?.title, "أصلح خطأ تسجيل الدخول")
        restart()
        XCTAssertEqual(card("u1")?.title, "ログインのバグを直してください")
    }

    // Quotes and backslashes in the request survive JSON and the name.
    func test_quotesAndBackslashesSurviveTheName() {
        let text = #"Why does "C:\temp\new" fail?"#
        let path = transcript("s6", [said(text)])
        claude("UserPromptSubmit", "s6", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        tick()
        XCTAssertEqual(card("s6")?.title, text)
        XCTAssertEqual(card("s6")?.lastAsk, text)
    }

    // A slash command (/rename, /cost) and its output are not the request: the next plain message is.
    func test_slashCommandRecordsAreSkipped() {
        let path = transcript("s7", [
            said("<command-name>/rename</command-name>\n<command-message>rename</command-message>\n<command-args>Mine</command-args>"),
            said("<local-command-stdout>Total cost: $0.42</local-command-stdout>"),
            said("Run the tests on discovery"),
        ])
        claude("SessionStart", "s7", folder: "/w/app", more: ["transcript_path": path])
        tick()
        XCTAssertEqual(card("s7")?.title, "Run the tests on discovery")
    }

    // A first message that is only a picture gives no name; the next text does.
    func test_imageOnlyFirstRequestFallsThroughToTheNextText() {
        let picture = #"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","data":"AAAA"}}]}}"#
        let path = transcript("s8", [picture, said("Why is the chart blank?")])
        claude("UserPromptSubmit", "s8", folder: "/w/app", more: ["transcript_path": path, "prompt": "Why is the chart blank?"])
        tick()
        XCTAssertEqual(card("s8")?.title, "Why is the chart blank?")
    }

    // An empty first request leaves the folder name, and a later real request names the card.
    func test_emptyFirstRequestKeepsFolderNameUntilSomethingIsAsked() {
        let path = transcript("s9", [said("")])
        claude("UserPromptSubmit", "s9", folder: "/w/app", more: ["transcript_path": path, "prompt": ""])
        tick()
        XCTAssertEqual(card("s9")?.title, "app")
        Thread.sleep(forTimeInterval: 1.1)
        _ = transcript("s9", [said(""), said("Add the dark mode toggle")])
        claude("UserPromptSubmit", "s9", folder: "/w/app", more: ["transcript_path": path, "prompt": "Add the dark mode toggle"])
        tick()
        XCTAssertEqual(card("s9")?.title, "Add the dark mode toggle")
    }

    // A long request with no sentence end is cut at a word, not in the middle of one.
    func test_longRequestWithoutASentenceEndIsCutAtAWord() {
        let text = "Please go through every single screen of the export flow and list each button that does nothing"
        let path = transcript("s10", [said(text)])
        claude("UserPromptSubmit", "s10", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        tick()
        XCTAssertEqual(card("s10")?.title, "Please go through every single screen of the export flow…")
        XCTAssertEqual(card("s10")?.lastAsk, text, "the second line keeps the whole request, up to 200 characters")
    }

    // MARK: Findings

    // A first request with a < in it (a comparison, a generic type) gets no name and no second line.
    func test_requestWithAngleBracketStillGetsAName() {
        let text = "Why does List<String> crash on empty input?"
        let path = transcript("f1", [said(text)])
        claude("UserPromptSubmit", "f1", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        tick()
        XCTAssertEqual(card("f1")?.title, text, "a request is not an envelope just because it has a < in it")
        XCTAssertEqual(card("f1")?.lastAsk, text)
    }

    // The second line of a later request with a < is never updated.
    func test_laterRequestWithAngleBracketUpdatesTheSecondLine() {
        let path = transcript("f2", [said("Run the tests")])
        claude("UserPromptSubmit", "f2", folder: "/w/app", more: ["transcript_path": path, "prompt": "Run the tests"])
        tick()
        claude("UserPromptSubmit", "f2", folder: "/w/app", more: ["transcript_path": path, "prompt": "Is a < b in the sort?"])
        tick()
        XCTAssertEqual(card("f2")?.lastAsk, "Is a < b in the sort?", "the newest request is the second line")
    }

    // A first request longer than the 64 KB head AgentSignal reads of the transcript (a pasted log) gets no name.
    func test_firstRequestWithAPastedLogOverSixtyFourKilobytesGetsAName() {
        let log = String(repeating: "log line 12345 ok\n", count: 6000)
        let text = "Why does this fail?\n" + log
        let path = transcript("f3", [said(text)])
        claude("SessionStart", "f3", folder: "/w/app", more: ["transcript_path": path])
        tick()
        XCTAssertEqual(card("f3")?.title, "Why does this fail?", "the words before the pasted log are the name")
    }

    // A request typed with &amp; keeps it (entity decoding is for messages copied into Claude's envelope only).
    func test_typedEntityTextIsNotDecoded() {
        let text = "Budget for R&amp;D this year"
        let path = transcript("f4", [said(text)])
        claude("UserPromptSubmit", "f4", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        tick()
        XCTAssertEqual(card("f4")?.title, text)
    }

    // The same text inside a Claude project's envelope was escaped on the way in, so there it is decoded.
    func test_entitiesInAProjectMessageAreDecoded() {
        XCTAssertEqual(ClaudeApp.ask(in: #"<message from="human">Budget for R&amp;D this year</message>"#), "Budget for R&D this year")
    }

    // "e.g." in the first sentence is not a sentence end: the name keeps the whole sentence.
    func test_abbreviationDoesNotCutTheName() {
        let text = "Check the e.g. config for the login flow"
        let path = transcript("f5", [said(text)])
        claude("UserPromptSubmit", "f5", folder: "/w/app", more: ["transcript_path": path, "prompt": text])
        tick()
        XCTAssertEqual(card("f5")?.title, text)
    }
}
