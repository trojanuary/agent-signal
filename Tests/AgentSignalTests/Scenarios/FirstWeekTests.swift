import XCTest
@testable import AgentSignal

/// Connecting and disconnecting: stories about the hooks and status lines in the agents' own settings files.
@MainActor
final class FirstWeekTests: ReplayTestCase {
    override func tearDown() {
        HookInstaller.runningExecutable = Bundle.main.executablePath
        super.tearDown()
    }

    var claudeFile: String { HookInstaller.claudeSettings }
    var attentionIds: [String] { store.attention.map(\.id) }

    func commands(_ json: [String: Any], _ event: String) -> [String] {
        let groups = (json["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
    }

    /// Adds one hook of your own to Claude's settings, the way you would by hand.
    func addUserHook(_ event: String, _ command: String) throws {
        var json = TestEnv.readJSON(claudeFile)
        var hooks = json["hooks"] as? [String: Any] ?? [:]
        var groups = hooks[event] as? [[String: Any]] ?? []
        groups.append(["hooks": [["type": "command", "command": command]]])
        hooks[event] = groups
        json["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]).write(to: URL(fileURLWithPath: claudeFile))
    }

    /// Marks every Codex hook in this home as approved, the way Codex's /hooks screen writes it.
    func approveCodex(_ home: String, _ tag: String = "v1") {
        var text = ""
        for event in HookInstaller.codexEvents {
            let name = event.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1_$2", options: .regularExpression).lowercased()
            text += "[hooks.state.\"\(home)/hooks.json:\(name):0:0\"]\ntrusted_hash = \"\(tag)-\(name)\"\n\n"
        }
        TestEnv.write(text, to: home + "/config.toml")
    }

    // MARK: Claude hooks

    // Connect, use, add your own hook by hand, disconnect, reconnect. Your hooks stay, ours come and go.
    func test_claudeConnectUseAddHookDisconnectReconnect() throws {
        TestEnv.write(#"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#, to: claudeFile)
        try HookInstaller.install(.claude)
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        claude("UserPromptSubmit", ask: "Fix the login bug"); tick()
        expect("app: working")
        try addUserHook("PreToolUse", "say before")
        restart()
        expect("app: working")
        XCTAssertTrue(HookInstaller.isInstalled(.claude), "your hand edit doesn't make us disconnected")
        claude("Stop"); tick()
        expect("app: finished")
        try HookInstaller.uninstall(.claude)
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
        XCTAssertFalse(attentionIds.contains("connect claude"), "you disconnected it, so no alert")
        let json = TestEnv.readJSON(claudeFile)
        XCTAssertEqual(json["model"] as? String, "opus")
        XCTAssertEqual(commands(json, "PreToolUse"), ["say before"])
        XCTAssertEqual(commands(json, "Stop"), ["say done"])
        try HookInstaller.install(.claude)
        XCTAssertEqual(commands(TestEnv.readJSON(claudeFile), "Stop").count, 2, "yours plus ours, no duplicate")
        restart()
        expect("app: finished")
    }

    // Claude Code rewrites the file with another layout and a new key. Connection and disconnection still work.
    func test_claudeSettingsReformattedByHandStillConnectsAndDisconnects() throws {
        try HookInstaller.install(.claude)
        let before = TestEnv.readJSON(claudeFile)
        TestEnv.write(#"{ "env" : {"A":"1"},   "hooks": {}}"#, to: claudeFile)
        var json = TestEnv.readJSON(claudeFile)
        json["hooks"] = before["hooks"]
        try JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed]).write(to: URL(fileURLWithPath: claudeFile))
        restart()
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        try HookInstaller.uninstall(.claude)
        let after = TestEnv.readJSON(claudeFile)
        XCTAssertEqual((after["env"] as? [String: Any])?["A"] as? String, "1", "the key you added stays")
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
    }

    // The settings file is emptied (0 bytes) after connecting. The app shows it as disconnected, then connecting again works.
    func test_emptiedClaudeSettingsShowsNotConnectedAndConnectsAgain() throws {
        XCTExpectFailure("Known issue 61: Connecting handles some settings files badly: links, empty files, a deleted status line")
        try HookInstaller.install(.claude)
        restart()
        TestEnv.write("", to: claudeFile)
        restart()
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
        XCTAssertTrue(attentionIds.contains("connect claude"), "it was connected, so say it isn't anymore")
        try HookInstaller.install(.claude)
        XCTAssertTrue(HookInstaller.isInstalled(.claude), "an empty file is an empty settings file")
        restart()
        XCTAssertFalse(attentionIds.contains("connect claude"))
    }

    // A broken settings file (trailing comma after your edit) is never overwritten. Fixing it lets you connect.
    func test_brokenClaudeSettingsIsNeverOverwrittenByConnect() throws {
        try HookInstaller.install(.claude)
        let broken = #"{"model":"opus""#
        TestEnv.write(broken, to: claudeFile)
        restart()
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
        XCTAssertThrowsError(try HookInstaller.install(.claude))
        XCTAssertEqual(try String(contentsOfFile: claudeFile, encoding: .utf8), broken, "your broken file is left as it is")
        TestEnv.write(#"{"model":"opus"}"#, to: claudeFile)
        try HookInstaller.install(.claude)
        restart()
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        XCTAssertFalse(attentionIds.contains("connect claude"))
    }

    // Dotfiles setups link ~/.claude/settings.json to a file in a repo. Connecting must not break that link.
    func test_symlinkedClaudeSettingsStaysASymlink() throws {
        XCTExpectFailure("Known issue 61: Connecting handles some settings files badly: links, empty files, a deleted status line")
        let real = Paths.home + "/dotfiles/claude-settings.json"
        TestEnv.write(#"{"model":"opus"}"#, to: real)
        try FileManager.default.createDirectory(atPath: (claudeFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: claudeFile, withDestinationPath: real)
        try HookInstaller.install(.claude)
        let type = try FileManager.default.attributesOfItem(atPath: claudeFile)[.type] as? FileAttributeType
        XCTAssertEqual(type, .typeSymbolicLink, "your link to the dotfiles is still a link")
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        XCTAssertEqual(commands(TestEnv.readJSON(real), "Stop").count, 1, "the hooks went into your real file")
    }

    // You locked the settings file read-only. Connecting must respect that, not silently replace it.
    func test_lockedReadOnlySettingsFileIsNotReplacedSilently() throws {
        TestEnv.write(#"{"model":"opus"}"#, to: claudeFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: claudeFile)
        _ = try? HookInstaller.install(.claude)
        let mode = try FileManager.default.attributesOfItem(atPath: claudeFile)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o444, "a file you locked stays locked")
    }

    // Claude Code's update wipes our hooks. The app says so until you connect again, and then it's quiet.
    func test_claudeHooksWipedByAnUpdateShowAnAlertUntilConnectedAgain() throws {
        try HookInstaller.install(.claude)
        restart()
        XCTAssertFalse(attentionIds.contains("connect claude"))
        var json = TestEnv.readJSON(claudeFile)
        json["hooks"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: claudeFile))
        restart()
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
        XCTAssertTrue(attentionIds.contains("connect claude"))
        try HookInstaller.install(.claude)
        restart()
        XCTAssertFalse(attentionIds.contains("connect claude"))
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
    }

    // Removing Claude's hooks while a session runs: the agent keeps going and its events still arrive.
    func test_claudeRemovedWhileSessionRunsKeepsTheCardTruthful() throws {
        let agent = process()
        try HookInstaller.install(.claude)
        claude("UserPromptSubmit", ask: "Run the tests", pid: agent.processIdentifier); tick()
        expect("app: working")
        try HookInstaller.uninstall(.claude)
        XCTAssertFalse(attentionIds.contains("connect claude"))
        claude("PreToolUse", tool: "Bash", input: "ls", pid: agent.processIdentifier); tick()
        expect("app: working")
        claude("PermissionRequest", tool: "Bash", input: "npm test", pid: agent.processIdentifier); tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        agent.terminate(); agent.waitUntilExit()
        tick()
        XCTAssertNotEqual(card("s1")?.status, .working, "a process that ended is not still working")
        XCTAssertNotEqual(card("s1")?.status, .needsYou)
        restart()
        XCTAssertNotEqual(card("s1")?.status, .needsYou)
    }

    // Upgrade from Agent Deck in the middle of a session: its hooks become ours, your own hooks stay,
    // and the session that was running keeps its card.
    func test_upgradeFromAgentDeckInTheMiddleOfASession() throws {
        let oldCommand = "'/Applications/AgentDeck.app/Contents/MacOS/AgentDeck' hook claude"
        TestEnv.write("{}", to: claudeFile)
        var hooks: [String: Any] = [:]
        for event in HookInstaller.claudeEvents { hooks[event] = [["hooks": [["type": "command", "command": oldCommand]]]] }
        hooks["Stop"] = [["hooks": [["type": "command", "command": oldCommand]]], ["hooks": [["type": "command", "command": "say done"]]]]
        try JSONSerialization.data(withJSONObject: ["model": "opus", "hooks": hooks]).write(to: URL(fileURLWithPath: claudeFile))
        UserDefaults.standard.removeObject(forKey: "movedFromAgentDeck")
        defer { UserDefaults.standard.removeObject(forKey: "movedFromAgentDeck") }

        let agent = process()
        claude("PermissionRequest", tool: "Bash", input: "npm test", pid: agent.processIdentifier); tick()
        expect("app: needsYou (Allow Bash: npm test?)")

        FromAgentDeck.moveSettingsAndHooks()
        tick()
        expect("app: needsYou (Allow Bash: npm test?)")
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
        let json = TestEnv.readJSON(claudeFile)
        XCTAssertEqual(commands(json, "Stop").filter { $0 == "say done" }.count, 1, "your own hook stays once")
        XCTAssertFalse(commands(json, "Stop").contains { $0.contains("AgentDeck") }, "no hook points at the old app")
        XCTAssertFalse(attentionIds.contains("connect claude"))

        claude("PostToolUse", tool: "Bash", input: "npm test", pid: agent.processIdentifier); tick()
        expect("app: working")
        agent.terminate(); agent.waitUntilExit()
    }

    // MARK: Status line

    // Your own status line was there before ours. Connect keeps yours running; disconnect puts it back as it was.
    func test_ownStatusLineBeforeOursComesBackOnDisconnect() throws {
        TestEnv.write(#"{"statusLine":{"type":"command","command":"'/usr/bin/mine' --fast"}}"#, to: claudeFile)
        try HookInstaller.installStatusline()
        XCTAssertTrue(HookInstaller.statuslineInstalled)
        XCTAssertEqual(try String(contentsOf: Paths.statuslinePassthrough), "'/usr/bin/mine' --fast")
        try HookInstaller.uninstallStatusline()
        XCTAssertFalse(HookInstaller.statuslineInstalled)
        let line = TestEnv.readJSON(claudeFile)["statusLine"] as? [String: Any]
        XCTAssertEqual(line?["command"] as? String, "'/usr/bin/mine' --fast")
    }

    // You replace the status line while it is connected (ours is gone). Disconnect must not overwrite yours.
    func test_statusLineReplacedWhileConnectedIsNotOverwrittenByDisconnect() throws {
        TestEnv.write(#"{"statusLine":{"type":"command","command":"'/usr/bin/mine' --fast"}}"#, to: claudeFile)
        try HookInstaller.installStatusline()
        TestEnv.write(#"{"statusLine":{"type":"command","command":"'/usr/bin/other'"}}"#, to: claudeFile)
        restart()
        XCTAssertFalse(HookInstaller.statuslineInstalled, "it shows Install again, since ours is gone")
        try HookInstaller.uninstallStatusline()
        let line = TestEnv.readJSON(claudeFile)["statusLine"] as? [String: Any]
        XCTAssertEqual(line?["command"] as? String, "'/usr/bin/other'")
        try HookInstaller.installStatusline()
        try HookInstaller.uninstallStatusline()
        let again = TestEnv.readJSON(claudeFile)["statusLine"] as? [String: Any]
        XCTAssertEqual(again?["command"] as? String, "'/usr/bin/other'", "the status line you chose last is the one that comes back")
    }

    // You had a status line, connected, then deleted the status line on purpose. Connecting again and
    // disconnecting must not bring the deleted one back.
    func test_deletedStatusLineDoesNotComeBackOnDisconnect() throws {
        XCTExpectFailure("Known issue 61: Connecting handles some settings files badly: links, empty files, a deleted status line")
        TestEnv.write(#"{"statusLine":{"type":"command","command":"'/usr/bin/mine' --fast"}}"#, to: claudeFile)
        try HookInstaller.installStatusline()
        var json = TestEnv.readJSON(claudeFile)
        json["statusLine"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: claudeFile))
        XCTAssertFalse(HookInstaller.statuslineInstalled)
        try HookInstaller.installStatusline()
        XCTAssertTrue(HookInstaller.statuslineInstalled)
        try HookInstaller.uninstallStatusline()
        XCTAssertNil(TestEnv.readJSON(claudeFile)["statusLine"], "you had none before, so none is left")
    }

    // MARK: Codex

    // A second Codex login (its own folder) appears after Codex was connected.
    func test_secondCodexLoginAppearingLaterIsNotReportedAsDisconnected() throws {
        XCTExpectFailure("Known issue 61: Connecting handles some settings files badly: links, empty files, a deleted status line")
        codexLogin("me@example.com", plan: "plus")
        try HookInstaller.install(.codex)
        approveCodex(TestEnv.home + "/.codex")
        restart()
        XCTAssertFalse(attentionIds.contains { $0.hasPrefix("connect codex") || $0.hasPrefix("approve") })

        codexLogin("second@example.com", plan: "plus", home: ".codex-work")
        restart()
        XCTAssertFalse(attentionIds.contains("connect codex"), "Codex itself is still connected; only the new login has no hooks")
        XCTAssertEqual(HookInstaller.codexHomes.count, 2)

        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [TestEnv.home + "/.codex-work"])
        approveCodex(TestEnv.home + "/.codex-work", "w1")
        restart()
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [])
        XCTAssertFalse(attentionIds.contains { $0.hasPrefix("approve") })
    }

    // Codex hooks are approved, then the app changes them (after a move, see below), then approved again.
    func test_codexHooksApprovedChangedApprovedAgain() throws {
        let home = TestEnv.home + "/.codex"
        codexLogin("me@example.com", plan: "plus")
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [home])
        XCTAssertTrue(attentionIds.contains { $0.hasPrefix("approve") })
        approveCodex(home, "v1")
        restart()
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [])
        XCTAssertFalse(attentionIds.contains { $0.hasPrefix("approve") })

        HookInstaller.runningExecutable = "/Users/x/Applications/AgentSignal.app/Contents/MacOS/AgentSignal"
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [home], "the changed hooks wait for you again")
        approveCodex(home, "v2")
        restart()
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [])
        XCTAssertTrue(HookInstaller.isInstalled(.codex))
    }

    // Codex is connected, then the app is moved to another folder and opened there.
    // Claude's hooks follow the app at launch. Codex's and the status line should point at the new place too.
    func test_appMovedToAnotherFolderUpdatesEveryHookItWrote() throws {
        XCTExpectFailure("Known issue 29: After the app is moved, Codex hooks and the status line still point at the old place")
        let old = "/Users/x/Applications/AgentSignal.app/Contents/MacOS/AgentSignal"
        let new = "/Applications/AgentSignal.app/Contents/MacOS/AgentSignal"
        HookInstaller.runningExecutable = old
        codexLogin("me@example.com", plan: "plus")
        try HookInstaller.install(.claude)
        try HookInstaller.install(.codex)
        try HookInstaller.installStatusline()
        approveCodex(TestEnv.home + "/.codex")

        HookInstaller.runningExecutable = new
        restart()
        HookInstaller.updateClaudeHooksIfNeeded()
        XCTAssertTrue(commands(TestEnv.readJSON(claudeFile), "Stop").contains { $0.contains("'\(new)'") }, "Claude follows the app")
        let codex = TestEnv.readJSON(TestEnv.home + "/.codex/hooks.json")
        XCTAssertTrue(commands(codex, "Stop").contains { $0.contains("'\(new)'") }, "Codex hooks point at the app that is open")
        let line = TestEnv.readJSON(claudeFile)["statusLine"] as? [String: Any]
        XCTAssertTrue((line?["command"] as? String ?? "").contains("'\(new)'"), "the status line points at the app that is open")
    }

    // Codex is disconnected while its session is still running; its events keep arriving afterwards.
    func test_codexRemovedWhileSessionRunsKeepsTheCardTruthful() throws {
        codexLogin("me@example.com", plan: "plus")
        try HookInstaller.install(.codex)
        approveCodex(TestEnv.home + "/.codex")
        let agent = process()
        codex("SessionStart", "x1", pid: agent.processIdentifier); tick()
        codex("UserPromptSubmit", "x1", ask: "Refactor the parser", pid: agent.processIdentifier); tick()
        expect("app: working")
        try HookInstaller.uninstall(.codex)
        XCTAssertFalse(attentionIds.contains("connect codex"))
        codex("PermissionRequest", "x1", tool: "Bash", input: "swift test", pid: agent.processIdentifier); tick()
        expect("app: needsYou (Allow Bash: swift test?)")
        codex("Stop", "x1", pid: agent.processIdentifier); tick()
        expect("app: finished")
        XCTAssertFalse(HookInstaller.isInstalled(.codex))
        agent.terminate(); agent.waitUntilExit()
        restart()
        expect("app: finished")
    }
}
