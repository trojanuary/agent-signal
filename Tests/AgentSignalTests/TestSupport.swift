import Foundation
import XCTest
@testable import AgentSignal

/// Every test runs in a throwaway folder: a fake home (AGENTSIGNAL_HOME) and a fake data folder
/// (AGENTSIGNAL_SUPPORT). Nothing touches your real ~/.claude, ~/.codex, ~/.gemini or AgentSignal data.
enum TestEnv {
    static let root: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AgentSignalTests-\(UUID().uuidString)")
        setenv("AGENTSIGNAL_HOME", url.appendingPathComponent("home").path, 1)
        setenv("AGENTSIGNAL_SUPPORT", url.appendingPathComponent("support").path, 1)
        return url
    }()
    static var home: String { root.appendingPathComponent("home").path }
    static var support: URL { root.appendingPathComponent("support") }

    /// Empty fake home and data folder before each test.
    static func reset() {
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    static func write(_ text: String, to path: String) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func readJSON(_ path: String) -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// Base class: resets the fake folders before every test.
class AgentSignalTestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        TestEnv.reset()
    }

    /// Appends one hook event line to events.jsonl, as the hook helper would.
    func sendEvent(_ agent: AgentKind, _ name: String, session: String = "s1", cwd: String = "/work/app",
                   payload extra: [String: JSONValue] = [:], pid: Int32? = nil, bundleID: String? = nil,
                   termProgram: String? = nil, configDir: String = "/cfg/claude", decisionID: String? = nil) {
        var payload: [String: JSONValue] = ["hook_event_name": .string(name), "session_id": .string(session), "cwd": .string(cwd)]
        payload.merge(extra) { _, new in new }
        let event = HookEvent(agent: agent, event: name, time: Date(), payload: payload, agentPid: pid, tty: nil,
                              bundleID: bundleID, termProgram: termProgram, configDir: configDir, decisionID: decisionID)
        appendRaw(try! encoder.encode(event))
    }

    /// A time this many seconds from now, as agents write it. Use these two for every time a test gives the app:
    /// a fixed date works until that day has passed, and then the test fails for no reason.
    func isoTime(in seconds: Double) -> String { ISO8601DateFormatter.withFractions.string(from: Date() + seconds) }

    /// The same in this Mac's own time, for logs like "2026-12-13 08:52".
    func localTime(in seconds: Double, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: Date() + seconds)
    }

    func appendRaw(_ line: Data) {
        var line = line
        line.append(0x0A)
        if let handle = FileHandle(forWritingAtPath: Paths.events.path) {
            handle.seekToEndOfFile(); handle.write(line); handle.closeFile()
        } else {
            FileManager.default.createFile(atPath: Paths.events.path, contents: line)
        }
    }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    /// The built AgentSignal binary, next to the test bundle.
    var binary: URL {
        let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }!
        return bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("AgentSignal")
    }

    /// Runs the AgentSignal binary with the fake folders, feeding `stdin`. Returns exit code and output.
    @discardableResult
    func runBinary(_ args: [String], stdin: String = "", environment: [String: String]? = nil,
                   whileRunning: (() -> Void)? = nil) -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = binary
        process.arguments = args
        process.environment = environment ?? ProcessInfo.processInfo.environment   // carries AGENTSIGNAL_HOME / _SUPPORT
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try! process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
        whileRunning?()
        process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, text)
    }

    /// Lines currently in events.jsonl, decoded.
    func pendingEvents() -> [HookEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let text = (try? String(contentsOf: Paths.events)) ?? ""
        return text.split(separator: "\n").compactMap { try? decoder.decode(HookEvent.self, from: Data($0.utf8)) }
    }
}
