import XCTest
@testable import AgentSignal

/// Installing and removing hooks in each agent's settings file (in the fake home).
final class HookInstallerTests: AgentSignalTestCase {
    var claudeFile: String { TestEnv.home + "/.claude/settings.json" }

    /// A settings file with the user's own hook and other settings, which must survive.
    private func writeUserClaudeSettings() {
        TestEnv.write("""
        {"model":"opus","theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}
        """, to: claudeFile)
    }

    private func commands(_ json: [String: Any], _ event: String) -> [String] {
        let groups = (json["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
    }

    func test_H01_claudeInstallKeepsYourSettingsAndHooks() throws {
        writeUserClaudeSettings()
        try HookInstaller.install(.claude)

        let json = TestEnv.readJSON(claudeFile)
        XCTAssertEqual(json["model"] as? String, "opus")
        XCTAssertEqual(json["theme"] as? String, "dark")
        XCTAssertTrue(commands(json, "Stop").contains("say done"))
        for event in HookInstaller.claudeEvents {
            XCTAssertEqual(commands(json, event).filter { $0.contains("AgentSignal") }.count, 1, event)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: claudeFile + ".agentsignal-backup"))
        XCTAssertTrue(HookInstaller.isInstalled(.claude))
    }

    func test_H11_claudeHooksUpdateThemselvesWhenAnEventIsAdded() throws {
        writeUserClaudeSettings()
        HookInstaller.updateHooksIfNeeded()
        XCTAssertFalse(HookInstaller.isInstalled(.claude), "never installs hooks you didn't turn on")

        try HookInstaller.install(.claude)
        // Installed by an older version that didn't listen to StopFailure yet.
        var json = TestEnv.readJSON(claudeFile)
        var hooks = json["hooks"] as! [String: Any]
        hooks["StopFailure"] = nil
        json["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: claudeFile))

        HookInstaller.updateHooksIfNeeded()
        let updated = TestEnv.readJSON(claudeFile)
        XCTAssertEqual(commands(updated, "StopFailure").filter { $0.contains("AgentSignal") }.count, 1)
        XCTAssertTrue(commands(updated, "Stop").contains("say done"), "your own hooks stay")
    }

    func test_H02_installingTwiceAddsNoDuplicates() throws {
        writeUserClaudeSettings()
        try HookInstaller.install(.claude)
        try HookInstaller.install(.claude)
        XCTAssertEqual(commands(TestEnv.readJSON(claudeFile), "Stop").count, 2)   // yours + ours
    }

    func test_H03_uninstallRemovesOnlyOurs() throws {
        writeUserClaudeSettings()
        try HookInstaller.install(.claude)
        try HookInstaller.uninstall(.claude)

        let json = TestEnv.readJSON(claudeFile)
        XCTAssertEqual(commands(json, "Stop"), ["say done"])
        XCTAssertEqual(commands(json, "SessionStart"), [])
        XCTAssertEqual(json["model"] as? String, "opus")
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
    }

    func test_H04_codexHooksGoToEveryCodexLogin() throws {
        for dir in [".codex", ".codex-work"] { TestEnv.write("{}", to: TestEnv.home + "/\(dir)/auth.json") }
        TestEnv.write("{}", to: TestEnv.home + "/.codex-old/config.toml")   // no login: skipped

        try HookInstaller.install(.codex)
        for dir in [".codex", ".codex-work"] {
            let json = TestEnv.readJSON(TestEnv.home + "/\(dir)/hooks.json")
            let stop = commands(json, "Stop")
            XCTAssertEqual(stop.count, 1)
            XCTAssertTrue(stop[0].contains("--home '\(TestEnv.home)/\(dir)'"), stop[0])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: TestEnv.home + "/.codex-old/hooks.json"))
        XCTAssertTrue(HookInstaller.isInstalled(.codex))
    }

    func test_H05_antigravityGetsOnlyItsOwnBlock() throws {
        let file = TestEnv.home + "/.gemini/config/hooks.json"
        TestEnv.write(#"{"claude-mem":{"Stop":[{"type":"command","command":"mem"}]}}"#, to: file)

        try HookInstaller.install(.agy)
        var json = TestEnv.readJSON(file)
        XCTAssertNotNil(json["claude-mem"], "other tools' hooks must stay")
        let ours = try XCTUnwrap(json["agentsignal"] as? [String: Any])
        XCTAssertEqual(Set(ours.keys), Set(HookInstaller.agyEvents))

        try HookInstaller.uninstall(.agy)
        json = TestEnv.readJSON(file)
        XCTAssertNil(json["agentsignal"])
        XCTAssertNotNil(json["claude-mem"])
    }

    func test_H06_yourOwnStatusLineKeepsWorking() throws {
        TestEnv.write(#"{"statusLine":{"type":"command","command":"~/my-status.sh"}}"#, to: claudeFile)

        try HookInstaller.installStatusline()
        XCTAssertTrue(HookInstaller.statuslineInstalled)
        XCTAssertEqual(try String(contentsOf: Paths.statuslinePassthrough), "~/my-status.sh")

        try HookInstaller.uninstallStatusline()
        let json = TestEnv.readJSON(claudeFile)
        XCTAssertEqual((json["statusLine"] as? [String: Any])?["command"] as? String, "~/my-status.sh")
    }

    func test_H07_permissionHookHasLongerTimeout() {
        let hooks = HookInstaller.addingOurs(to: [:], events: ["PermissionRequest", "Stop"], command: "AgentSignal hook claude")
        let timeout = { (event: String) in
            (((hooks[event] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int)
        }
        XCTAssertEqual(timeout("PermissionRequest"), 120)
        XCTAssertEqual(timeout("Stop"), 5)
        let short = HookInstaller.addingOurs(to: [:], events: ["SessionEnd", "Interrupt"], command: "AgentSignal hook codex")
        for event in ["SessionEnd", "Interrupt"] {   // Codex rejects more than 3 s for these
            XCTAssertEqual(((short[event] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int, 3)
        }
    }

    func test_H08_codexHooksShowAsWaitingUntilApprovedWithSlashHooks() throws {
        TestEnv.write("{}", to: TestEnv.home + "/.codex/auth.json")
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [TestEnv.home + "/.codex"])

        // What Codex writes after you approve the hooks in /hooks.
        approveCodexHooks(TestEnv.home + "/.codex", hash: "abc")
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [])
    }

    /// Writes what Codex puts in config.toml when you approve our hooks.
    private func approveCodexHooks(_ home: String, hash: String) {
        let entries = ["pre_tool_use", "stop"].map {
            "[hooks.state.\"\(home)/hooks.json:\($0):0:0\"]\ntrusted_hash = \"sha256:\(hash)-\($0)\"\n"
        }
        TestEnv.write("model = \"x\"\n\n" + entries.joined(separator: "\n"), to: home + "/config.toml")
    }

    func test_H13_codexHooksNeedApprovalAgainWhenTheyChange() throws {
        let home = TestEnv.home + "/.codex", running = HookInstaller.runningExecutable
        UserDefaults.standard.removeObject(forKey: "codexApprovals")
        defer {
            HookInstaller.runningExecutable = running
            UserDefaults.standard.removeObject(forKey: "codexApprovals")
        }
        TestEnv.write("{}", to: home + "/auth.json")
        HookInstaller.runningExecutable = "/Old/AgentSignal.app/Contents/MacOS/AgentSignal"
        try HookInstaller.install(.codex)
        approveCodexHooks(home, hash: "old")
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [])

        try HookInstaller.uninstall(.codex)
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [], "the same hooks are still approved")

        // The app moved: Remove, then Install. Codex still has the old approval.
        try HookInstaller.uninstall(.codex)
        HookInstaller.runningExecutable = "/New/AgentSignal.app/Contents/MacOS/AgentSignal"
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [home])
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [home], "installing again doesn't approve them")

        approveCodexHooks(home, hash: "new")
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [])
    }

    func test_H14_approvalsOfOtherCodexHooksDontCountAsOurs() throws {
        let home = TestEnv.home + "/.codex"
        TestEnv.write("{}", to: home + "/auth.json")
        TestEnv.write(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#, to: home + "/hooks.json")
        TestEnv.write("[hooks.state.\"\(home)/hooks.json:stop:0:0\"]\ntrusted_hash = \"sha256:yours\"\n", to: home + "/config.toml")
        try HookInstaller.install(.codex)
        XCTAssertEqual(HookInstaller.codexHomesAwaitingApproval, [home])
    }

    func test_H15_nothingIsConnectedFromATemporaryPlace() throws {
        let running = HookInstaller.runningExecutable
        defer { HookInstaller.runningExecutable = running }
        XCTAssertFalse(HookInstaller.runsFromTemporaryPlace)
        writeUserClaudeSettings()
        try HookInstaller.install(.claude)
        let before = try String(contentsOfFile: claudeFile)

        HookInstaller.runningExecutable = "/private/var/folders/x/T/AppTranslocation/1234/d/AgentSignal.app/Contents/MacOS/AgentSignal"
        XCTAssertTrue(HookInstaller.runsFromTemporaryPlace)
        for agent in AgentKind.allCases { XCTAssertThrowsError(try HookInstaller.install(agent)) }
        XCTAssertThrowsError(try HookInstaller.installStatusline())
        HookInstaller.updateHooksIfNeeded()
        XCTAssertEqual(try String(contentsOfFile: claudeFile), before, "hooks that work are left alone")

        try HookInstaller.uninstall(.claude)
        XCTAssertFalse(HookInstaller.isInstalled(.claude), "removing still works")
    }

    /// Codex's Settings → Hooks is empty on a new Mac (no project open), so Trust hooks asks Codex's
    /// own app server to trust AgentSignal's hooks, and only those.
    func test_H12_trustHooksAsksCodexToTrustOnlyOurs() throws {
        let home = TestEnv.home + "/.codex"
        TestEnv.write("{}", to: home + "/auth.json")
        try HookInstaller.install(.codex)
        let ours = "'\(HookInstaller.executable)' hook codex --home '\(home)'"
        let list: [String: Any] = ["data": [["cwd": "/", "hooks": [
            ["key": home + "/hooks.json:stop:0:0", "command": ours, "currentHash": "sha256:ours", "trustStatus": "untrusted"],
            ["key": home + "/hooks.json:stop:1:0", "command": "say done", "currentHash": "sha256:yours", "trustStatus": "untrusted"],
        ]]]]
        TestEnv.write(String(decoding: try JSONSerialization.data(withJSONObject: list), as: UTF8.self), to: home + "/fake-hooks.json")

        // A stand-in for `codex app-server`: answers each request and keeps what it was asked to write.
        let codex = TestEnv.home + "/.local/bin/codex"
        TestEnv.write(#"""
            #!/bin/bash
            while read -r line; do
              id=$(echo "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
              case "$line" in
                *'"hooks/list"'*) echo "{\"id\":$id,\"result\":$(cat "$CODEX_HOME/fake-hooks.json")}" ;;
                *'"config/batchWrite"'*) echo "$line" > "$CODEX_HOME/batch-write.json"; echo "{\"id\":$id,\"result\":{\"status\":\"ok\"}}" ;;
                *'"id"'*) echo "{\"id\":$id,\"result\":{}}" ;;
              esac
            done
            """#, to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex)

        var finished = false, failure: String?
        HookInstaller.trustCodexHooks { error in failure = error; finished = true }
        let end = Date().addingTimeInterval(10)
        while !finished, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        XCTAssertTrue(finished)
        XCTAssertNil(failure)
        let params = TestEnv.readJSON(home + "/batch-write.json")["params"] as? [String: Any]
        let edits = params?["edits"] as? [[String: Any]] ?? []
        XCTAssertEqual(edits.count, 1, "only AgentSignal's own hook is trusted")
        XCTAssertEqual(edits.first?["keyPath"] as? String, "hooks.state.\"\(home)/hooks.json:stop:0:0\".trusted_hash")
        XCTAssertEqual(edits.first?["value"] as? String, "sha256:ours")
    }

    func test_H09_opencodePluginInstallsAndRemoves() throws {
        XCTAssertFalse(HookInstaller.isInstalled(.opencode))
        try HookInstaller.install(.opencode)
        XCTAssertTrue(HookInstaller.isInstalled(.opencode))
        let source = try String(contentsOfFile: HookInstaller.opencodePlugin, encoding: .utf8)
        XCTAssertTrue(source.contains(#""hook", "opencode""#))
        XCTAssertTrue(source.contains("permission.asked"))
        XCTAssertFalse(source.contains("fetch("), "the plugin never goes online")
        try HookInstaller.uninstall(.opencode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: HookInstaller.opencodePlugin))
    }

    func test_H10_antigravityStatusLineIsAddedAndYourOwnKeepsWorking() throws {
        let file = HookInstaller.agyCLISettings
        // No status line of your own: ours goes below agy's built-in one.
        try HookInstaller.install(.agy)
        var line = try XCTUnwrap(TestEnv.readJSON(file)["statusLine"] as? [String: Any])
        XCTAssertTrue((line["command"] as? String)?.hasSuffix("statusline agy") == true)
        XCTAssertEqual(line["stack_with_default"] as? Bool, true)
        XCTAssertTrue(HookInstaller.isInstalled(.agy))
        try HookInstaller.uninstall(.agy)
        XCTAssertNil(TestEnv.readJSON(file)["statusLine"])
        XCTAssertFalse(HookInstaller.isInstalled(.agy))

        // Your own status line: it runs through ours, and comes back with its other settings on removal.
        TestEnv.write(#"{"theme":"dark","statusLine":{"type":"command","command":"~/my-agy.sh","padding":1}}"#, to: file)
        try HookInstaller.install(.agy)
        XCTAssertEqual(try String(contentsOf: Paths.agyStatuslinePassthrough), "~/my-agy.sh")
        line = try XCTUnwrap(TestEnv.readJSON(file)["statusLine"] as? [String: Any])
        XCTAssertEqual(line["padding"] as? Int, 1)
        try HookInstaller.uninstall(.agy)
        let json = TestEnv.readJSON(file)
        XCTAssertEqual((json["statusLine"] as? [String: Any])?["command"] as? String, "~/my-agy.sh")
        XCTAssertEqual(json["theme"] as? String, "dark", "other settings stay")
    }

    func test_statusLineAloneDoesNotInstallClaudeHooks() throws {
        try HookInstaller.installStatusline()
        HookInstaller.updateHooksIfNeeded()
        XCTAssertFalse(HookInstaller.isInstalled(.claude))
        XCTAssertNil(TestEnv.readJSON(claudeFile)["hooks"])
    }

    func test_unrelatedCommandsSurviveInstallAndRemoval() throws {
        TestEnv.write(#"{"hooks":{"Stop":[{"hooks":[{"command":"echo AgentSignal"}]}]},"statusLine":{"command":"echo AgentSignal","padding":2}}"#, to: claudeFile)
        try HookInstaller.install(.claude)
        try HookInstaller.uninstall(.claude)
        try HookInstaller.uninstallStatusline()
        let json = TestEnv.readJSON(claudeFile)
        XCTAssertEqual(commands(json, "Stop"), ["echo AgentSignal"])
        XCTAssertEqual((json["statusLine"] as? [String: Any])?["padding"] as? Int, 2)
    }

    func test_unrecognizedSettingsAreLeftIntact() throws {
        for original in ["[]", "invalid", #"{"hooks":"custom"}"#, #"{"hooks":{"Stop":"custom"}}"#] {
            TestEnv.write(original, to: claudeFile)
            XCTAssertThrowsError(try HookInstaller.install(.claude))
            XCTAssertEqual(try String(contentsOfFile: claudeFile), original)
        }
    }

    func test_codexHomeWithApostropheIsQuoted() throws {
        let dir = TestEnv.home + "/.codex-sam's work"
        TestEnv.write("{}", to: dir + "/auth.json")
        try HookInstaller.install(.codex)
        let command = try XCTUnwrap(commands(TestEnv.readJSON(dir + "/hooks.json"), "Stop").first)
        XCTAssertTrue(command.hasSuffix("sam'\\''s work'"))
        try HookInstaller.uninstall(.codex)
        XCTAssertTrue(commands(TestEnv.readJSON(dir + "/hooks.json"), "Stop").isEmpty)
    }

    func test_existingPluginBelongingToUserIsPreserved() throws {
        TestEnv.write("// personal plugin", to: HookInstaller.opencodePlugin)
        XCTAssertThrowsError(try HookInstaller.install(.opencode))
        try HookInstaller.uninstall(.opencode)
        XCTAssertEqual(try String(contentsOfFile: HookInstaller.opencodePlugin), "// personal plugin")
    }

    func test_H16_codexSignedOutIsNotMarkedConnected() {
        UserDefaults.standard.removeObject(forKey: "connectedAgents")
        defer { UserDefaults.standard.removeObject(forKey: "connectedAgents") }
        TestEnv.write("{}", to: TestEnv.home + "/.codex/config.toml")   // Codex is here, but no auth.json
        XCTAssertThrowsError(try HookInstaller.install(.codex)) { error in
            XCTAssertEqual(error.localizedDescription, HookInstaller.codexSignInFirst)
        }
        XCTAssertFalse(HookInstaller.wasConnected(.codex))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TestEnv.home + "/.codex/hooks.json"))
    }

    func test_H17_brokenCodexFileStopsTheInstallBeforeAnythingIsWritten() {
        for dir in [".codex", ".codex-work"] { TestEnv.write("{}", to: TestEnv.home + "/\(dir)/auth.json") }
        TestEnv.write("invalid", to: TestEnv.home + "/.codex-work/hooks.json")
        XCTAssertThrowsError(try HookInstaller.install(.codex))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TestEnv.home + "/.codex/hooks.json"), "the good folder is left alone too")
        XCTAssertEqual(try String(contentsOfFile: TestEnv.home + "/.codex-work/hooks.json"), "invalid")
    }

    func test_H18_brokenAntigravitySettingsStopTheInstallBeforeAnythingIsWritten() {
        TestEnv.write(#"{"mine":{}}"#, to: HookInstaller.agyHooks)
        TestEnv.write("invalid", to: HookInstaller.agyCLISettings)
        XCTAssertThrowsError(try HookInstaller.install(.agy))
        XCTAssertEqual(try String(contentsOfFile: HookInstaller.agyHooks), #"{"mine":{}}"#)
        XCTAssertEqual(try String(contentsOfFile: HookInstaller.agyCLISettings), "invalid")
        XCTAssertFalse(HookInstaller.isInstalled(.agy))
    }

    func test_H19_hooksFromAgentDeckArePointedAtAgentSignal() throws {
        let oldCommand = "'/Applications/AgentDeck.app/Contents/MacOS/AgentDeck' hook claude"
        let oldHooks = HookInstaller.claudeEvents.map { #""\#($0)":[{"hooks":[{"type":"command","command":"\#(oldCommand)"}]}]"# }
        TestEnv.write(#"{"hooks":{"# + oldHooks.joined(separator: ",") + #"}}"#, to: claudeFile)
        TestEnv.write(FromAgentDeck.oldOpencodeHeader + "\n", to: FromAgentDeck.oldOpencodePlugin)
        UserDefaults.standard.removeObject(forKey: "movedFromAgentDeck")
        defer { UserDefaults.standard.removeObject(forKey: "movedFromAgentDeck") }

        FromAgentDeck.moveSettingsAndHooks()

        let json = TestEnv.readJSON(claudeFile)
        for event in HookInstaller.claudeEvents {
            XCTAssertEqual(commands(json, event).count, 1, event)
            XCTAssertTrue(commands(json, event)[0].contains("/AgentSignal.app/"), event)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: FromAgentDeck.oldOpencodePlugin))
        XCTAssertTrue(HookInstaller.isInstalled(.opencode))
    }
}
