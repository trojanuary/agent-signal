import Foundation
import Security
import XCTest
@testable import AgentSignal

/// The update badge and the swap behind it. GitHub is the FakeServer from FakeLoginTests, and the
/// swap runs on a tiny made-up app and DMG in the test's own folder.
@MainActor
final class UpdaterTests: AgentSignalTestCase {
    let updater = Updater()
    let latest = "/repos/trojanuary/agent-signal/releases/latest"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.set(true, forKey: "setupDone")
        Online.offline = false
        FakeServer.reset()
        MainActor.assumeIsolated {
            Online.lastRequest = [:]
            Online.backoffUntil = [:]
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FakeServer.self]
            Online.gitHub = URLSession(configuration: config)
        }
    }

    override func tearDown() {
        MainActor.assumeIsolated { Online.gitHub = URLSession(configuration: .ephemeral) }
        Online.offline = ProcessInfo.processInfo.environment["AGENTSIGNAL_OFFLINE"] != nil
        UserDefaults.standard.removeObject(forKey: "setupDone")
        UserDefaults.standard.removeObject(forKey: "updateCheck")
        super.tearDown()
    }

    // MARK: The badge

    func test_V01_whichVersionIsNewer() {
        XCTAssertTrue(Updater.isNewer("0.3.0", than: "0.2.0"))
        XCTAssertTrue(Updater.isNewer("0.10.0", than: "0.9.1"), "compared as numbers, not letters")
        XCTAssertTrue(Updater.isNewer("0.3.0", than: "0.3.0-beta"), "a pre-release gets the real one")
        XCTAssertFalse(Updater.isNewer("0.2.0", than: "0.2.0"))
        XCTAssertFalse(Updater.isNewer("0.2.0", than: "0.3.0"))
        XCTAssertFalse(Updater.isNewer("0.2.0", than: "0.3.0-beta"))
    }

    func test_V02_aNewerReleaseShowsTheBadge() {
        FakeServer.routes[latest] = (200, release("v0.3.0"))
        updater.check(version: "0.2.0")
        waitForCheck()
        XCTAssertEqual(updater.release?.version, "0.3.0")
        XCTAssertEqual(updater.release?.dmg.lastPathComponent, "AgentSignal.dmg")
        XCTAssertNil(FakeServer.requests.first?.value(forHTTPHeaderField: "Authorization"), "no login is sent")
        updater.check(version: "0.2.0")
        XCTAssertEqual(FakeServer.requests.count, 1, "at most once an hour")
    }

    func test_V03_theSameReleaseShowsNothing() {
        FakeServer.routes[latest] = (200, release("v0.3.0"))
        updater.check(version: "0.3.0")
        waitForCheck()
        XCTAssertNil(updater.release)
    }

    func test_V04_nothingIsAskedWhenItShouldNotBe() {
        updater.check(version: "0.0.0")                                  // a build of your own
        UserDefaults.standard.set(false, forKey: "updateCheck")          // turned off in Settings
        updater.check(version: "0.2.0")
        UserDefaults.standard.removeObject(forKey: "updateCheck")
        UserDefaults.standard.removeObject(forKey: "setupDone")          // the setup window is still open
        updater.check(version: "0.2.0")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(FakeServer.requests.isEmpty)
    }

    // MARK: The swap

    func test_V05_theNewAppTakesTheOldOnesPlace() throws {
        let app = try makeApp("0.2.0", in: "Applications")
        try Updater.replace(app, from: makeDMG("0.3.0"), version: "0.3.0", signedAs: requirement("app.test"))
        XCTAssertEqual(version(of: app), "0.3.0")
    }

    func test_V06_anythingWrongLeavesTheOldAppAlone() throws {
        let app = try makeApp("0.2.0", in: "Applications")
        let dmg = try makeDMG("0.3.0")
        XCTAssertThrowsError(try Updater.replace(app, from: dmg, version: "0.3.0", signedAs: requirement("someone.else"))) {
            XCTAssertEqual($0.localizedDescription, "The download isn't signed by AgentSignal's developer.")
        }
        XCTAssertThrowsError(try Updater.replace(app, from: dmg, version: "0.4.0", signedAs: requirement("app.test")), "not the version GitHub named")
        XCTAssertThrowsError(try Updater.replace(app, from: makeDMG("0.3.0", tampered: true), version: "0.3.0", signedAs: requirement("app.test")))
        let notADMG = TestEnv.root.appendingPathComponent("page.dmg")
        TestEnv.write("<html>", to: notADMG.path)
        XCTAssertThrowsError(try Updater.replace(app, from: notADMG, version: "0.3.0", signedAs: requirement("app.test")))
        XCTAssertEqual(version(of: app), "0.2.0")
    }

    // MARK: Helpers

    private func release(_ tag: String) -> String {
        """
        {"tag_name":"\(tag)","html_url":"https://github.com/x/releases/tag/\(tag)","assets":[
          {"name":"AgentSignal.dmg.sha256","browser_download_url":"https://github.com/x/AgentSignal.dmg.sha256"},
          {"name":"AgentSignal.dmg","browser_download_url":"https://github.com/x/AgentSignal.dmg"}]}
        """
    }

    private func waitForCheck() {
        let end = Date().addingTimeInterval(10)
        while updater.lastCheck == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertNotNil(updater.lastCheck)
    }

    /// A signed app that is only a script, with the id "app.test".
    private func makeApp(_ version: String, in folder: String) throws -> URL {
        let app = TestEnv.root.appendingPathComponent(folder).appendingPathComponent("AgentSignal.app")
        try? FileManager.default.removeItem(at: app)
        TestEnv.write("#!/bin/sh\n", to: app.path + "/Contents/MacOS/AgentSignal")
        let info: NSDictionary = ["CFBundleIdentifier": "app.test", "CFBundleExecutable": "AgentSignal",
                                  "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        run("/bin/chmod", "+x", app.path + "/Contents/MacOS/AgentSignal")
        run("/usr/bin/codesign", "--force", "--sign", "-", app.path)
        return app
    }

    private func makeDMG(_ version: String, tampered: Bool = false) throws -> URL {
        let app = try makeApp(version, in: "disk")
        if tampered { TestEnv.write("#!/bin/sh\necho changed\n", to: app.path + "/Contents/MacOS/AgentSignal") }
        let dmg = TestEnv.root.appendingPathComponent("AgentSignal.dmg")
        run("/usr/bin/hdiutil", "create", "-quiet", "-ov", "-srcfolder", app.deletingLastPathComponent().path, dmg.path)
        return dmg
    }

    private func requirement(_ id: String) -> SecRequirement {
        var requirement: SecRequirement?
        SecRequirementCreateWithString("identifier \"\(id)\"" as CFString, [], &requirement)
        return requirement!
    }

    private func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    private func run(_ tool: String, _ arguments: String...) {
        let process = try! Process.run(URL(fileURLWithPath: tool), arguments: arguments)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, tool)
    }
}
