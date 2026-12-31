import XCTest
@testable import AgentSignal

/// Guards for the promises in the README: one network request only (live Claude usage),
/// Antigravity left alone, tests isolated.
/// These scan the app's source code, so a future change that breaks a promise fails here.
final class SafetyTests: AgentSignalTestCase {

    /// All Swift source of the app, file name → text.
    private var sources: [String: String] {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AgentSignal")
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        return Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, (try? String(contentsOf: $0)) ?? "") })
    }

    func test_X01_onlyTheOnlineFileUsesTheNetwork() {
        XCTAssertFalse(sources.isEmpty)
        for (file, text) in sources where file != "Online.swift" {
            // Codex's login token names one of its fields with a URL; reading that field is not a network call.
            let text = text.replacingOccurrences(of: #""https://api.openai.com/auth""#, with: "")
            for api in ["URLSession", "URLRequest", "NWConnection", "NWBrowser", "CFSocket", "http://", "https://", "WebSocket"] {
                XCTAssertFalse(text.contains(api), "\(file) uses \(api)")
            }
        }
    }

    func test_X02_antigravityCredentialsAndServerAreNeverTouched() {
        for (file, text) in sources {
            var forbidden = ["oauth_creds", "google_accounts", "antigravity/daemon", "hub_", "csrf", "SecItem"]
            // Only the live Claude usage file reads a keychain item (and Settings explains it).
            if !["Online.swift", "SettingsView.swift"].contains(file) { forbidden.append("Keychain") }
            for word in forbidden {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(file) mentions \(word)")
            }
        }
    }

    func test_X06_theOnlyNetworkRequestsAreTheseReadOnlyOnes() {
        let text = sources["Online.swift"] ?? ""
        let urls = try! NSRegularExpression(pattern: #""(https?://[^"]+)""#)
        let found = urls.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .map { String(text[Range($0.range(at: 1), in: text)!]) }
        XCTAssertEqual(Set(found), ["https://api.anthropic.com/api/oauth/usage", "https://api.anthropic.com/v1/code/sessions?limit=50",
                                    "https://api.anthropic.com/v1/code/sessions/",
                                    "https://api.anthropic.com/v1/code/channels?scope=joined&limit=200",
                                    "https://api.anthropic.com/v1/code/channels/",
                                    "https://api.github.com/repos/trojanuary/agent-signal/releases/latest",
                                    "https://codex-cloud-backend.chatgpt.com/v1/threads?limit=100",
                                    "https://codex-cloud-backend.chatgpt.com/oaiproto.codex_app_server_backend.ThreadService/Attach",
                                    "https://claude.ai/code/\\(session.id)", "https://chatgpt.com/codex/tasks/\\(session.id)"],
                       "the last two are web pages opened in your browser, not requests")
        let store = sources["Store.swift"] ?? ""
        XCTAssertEqual(store.components(separatedBy: "Online.fetchCodexCloudSessions").count, 2, "Codex's login is read from one place…")
        XCTAssertTrue(store.contains(#"if UserDefaults.standard.bool(forKey: "codexCloudSessions") {"#), "…and only once you turned it on (off by default)")
        XCTAssertTrue(text.contains(#"["cloud", "list", "--json""#), "the only Codex command is the read-only list")
        XCTAssertEqual(text.components(separatedBy: "httpMethod").count, 2, "only plain GET requests, except listening to a Codex cloud session")
        // Reading the date the sign-in ends (refreshTokenExpiresAt) is fine; using the refresh token is not.
        // So is asking Codex's own app server to renew its login, for a hard refresh.
        let rest = text.replacingOccurrences(of: "refreshTokenExpiresAt", with: "").replacingOccurrences(of: #""params":{"refreshToken":true}"#, with: "")
        XCTAssertFalse(rest.contains("refresh_token") || rest.contains("refreshToken"), "never refreshes the login itself")
        XCTAssertTrue(text.contains(#""Claude Code-credentials""#))
        XCTAssertFalse(text.contains("add-generic-password") || text.contains("delete-generic-password"), "never changes the keychain")
    }

    func test_X07_loginsAreOnlyRenewedByAClickOrForAClaudeCloudCard() {
        let online = sources["Online.swift"] ?? "", store = sources["Store.swift"] ?? ""
        XCTAssertTrue(online.contains("process.arguments = renewClaude"), "the only claude command")
        XCTAssertEqual(Array(Online.renewClaude.prefix(2)), ["-p", "/usage"], "a built-in command: it sends no message")
        XCTAssertTrue(Online.renewClaude.contains(#"{"disableAllHooks":true}"#), "or the run would show up as a card")
        for renew in ["renewClaudeLogin", "renewCodexLogin"] {
            let calls = sources.flatMap { file, text in text.components(separatedBy: "Online." + renew).dropFirst().map { _ in file } }
            XCTAssertEqual(calls, renew == "renewClaudeLogin" ? ["Store.swift", "Store.swift"] : ["Store.swift"], "\(renew) is called from nowhere else")
            let hardRefresh = store.components(separatedBy: "func hardRefresh(")[1].components(separatedBy: "\n    }\n")[0]
            XCTAssertTrue(hardRefresh.contains("Online." + renew), "one place is hardRefresh")
        }
        let onItsOwn = store.components(separatedBy: "func renewForCloudCards(")[1].components(separatedBy: "\n    }\n")[0]
        XCTAssertTrue(onItsOwn.contains("isOutdated($0)") && onItsOwn.contains("onItsOwn: true"), "the other only runs for a cloud card, at most every 8 hours")
        for (file, text) in sources where text.replacingOccurrences(of: "func hardRefresh(", with: "").contains("hardRefresh(") {
            XCTAssertEqual(file, "Cards.swift", "which only the hard refresh menu item calls, never a timer")
        }
    }

    func test_X03_onlyTheseAntigravityPathsAreUsed() {
        // Every .gemini path inside a string literal must be one of these (a leading ~ is ignored,
        // so user-facing text like "~/.gemini/config/hooks.json" is checked too).
        let allowed: Set<String> = ["/.gemini/config/hooks.json", "/.gemini", "/.gemini/antigravity-cli/settings.json"]
        let literals = try! NSRegularExpression(pattern: #""([^"\n]*\.gemini[^"\n]*)""#)
        let paths = try! NSRegularExpression(pattern: #"[A-Za-z0-9_~/.-]*\.gemini[A-Za-z0-9_/.-]*"#)
        for (file, text) in sources {
            for match in literals.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let literal = String(text[Range(match.range(at: 1), in: text)!])
                for p in paths.matches(in: literal, range: NSRange(literal.startIndex..., in: literal)) {
                    var path = String(literal[Range(p.range, in: literal)!])
                    if path.hasPrefix("~") { path.removeFirst() }
                    while path.hasSuffix(".") { path.removeLast() }   // end of a sentence
                    XCTAssertTrue(allowed.contains(path), "\(file) uses Antigravity path \(path)")
                }
            }
        }
    }

    func test_X04_antigravityIsOnlyRunAsAgyUsageWhenYouClickRefresh() {
        // Starting `agy` plainly in your terminal is the same as typing it; no extra arguments.
        let actions = sources["Actions.swift"] ?? ""
        XCTAssertTrue(actions.contains(#"case .agy: "agy""#))
        XCTAssertFalse(actions.contains("agy --"))
        // The one other way agy runs: `agy -p /usage`, and only from the refresh buttons.
        let online = sources["Online.swift"] ?? ""
        XCTAssertTrue(online.contains(#"process.arguments = ["-p", "/usage"]"#))
        let calls = sources.flatMap { file, text in text.components(separatedBy: "Online.fetchAgyUsage").dropFirst().map { _ in file } }
        XCTAssertEqual(calls, ["Store.swift"], "called from one place")
        let store = sources["Store.swift"] ?? ""
        let refresh = store.components(separatedBy: "func refreshUsageNow(")[1].components(separatedBy: "\n    }\n")[0]
        XCTAssertTrue(refresh.contains("Online.fetchAgyUsage"), "that place is refreshUsageNow, which only the refresh buttons call")
        XCTAssertTrue(refresh.contains(#"UserDefaults.standard.bool(forKey: "agyUsage")"#), "and only once you allowed it (off by default)")
    }

    func test_X05_testsUseOnlyTheFakeFolders() {
        XCTAssertEqual(Paths.home, TestEnv.home)
        XCTAssertEqual(Paths.support.path, TestEnv.support.path)
        XCTAssertFalse(Paths.home == FileManager.default.homeDirectoryForCurrentUser.path)
    }

    func test_X06_nothingGoesOnlineBeforeSetupIsDone() {
        let store = sources["Store.swift"] ?? ""
        for function in ["fetchLiveClaudeUsage", "fetchLiveCodexUsage", "fetchCloudSessions", "checkSignInEnds"] {
            let body = store.components(separatedBy: "func \(function)(")[1].components(separatedBy: "\n    }\n")[0]
            XCTAssertTrue(body.contains("guard Store.setupDone"), "\(function) waits for the setup window")
        }
        let updater = sources["Updater.swift"] ?? ""
        XCTAssertTrue(updater.components(separatedBy: "func check(")[1].components(separatedBy: "\n    }\n")[0].contains("guard Store.setupDone"))
        let launch = store.components(separatedBy: "init(live: Bool = true) {")[1].components(separatedBy: "\n    }\n")[0]
        XCTAssertTrue(launch.contains("if Store.setupDone { askForNotifications() }"), "macOS isn't asked about pop-ups at first launch")
    }
}
