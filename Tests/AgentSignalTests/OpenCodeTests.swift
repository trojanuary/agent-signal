import XCTest
import SQLite3
@testable import AgentSignal

/// opencode sessions are read from its SQLite database (a fake one in the fake home).
@MainActor
final class OpenCodeTests: AgentSignalTestCase {
    let now = Date()

    private func row(updated: TimeInterval, idle: TimeInterval?, archived: Bool = false) -> OpenCode.Row {
        OpenCode.Row(id: "x", directory: "/d", title: "t",
                     updated: now.addingTimeInterval(updated), idle: idle.map { now.addingTimeInterval($0) },
                     created: now.addingTimeInterval(-7200), archived: archived)
    }

    func test_O01_statusRules() {
        XCTAssertEqual(OpenCode.status(of: row(updated: -5, idle: -60)), .working, "updated after going idle = busy")
        XCTAssertEqual(OpenCode.status(of: row(updated: -60, idle: -60)), .finished)
        XCTAssertEqual(OpenCode.status(of: row(updated: -4 * 3600, idle: -4 * 3600)), .stopped, "idle for hours")
        XCTAssertEqual(OpenCode.status(of: row(updated: -5, idle: nil)), .working)
        XCTAssertEqual(OpenCode.status(of: row(updated: -5, idle: nil, archived: true)), .stopped)
        XCTAssertEqual(OpenCode.status(of: row(updated: -5, idle: nil), opencodeRunning: false), .stopped,
                       "closing opencode mid-task never marks the session idle")
    }

    func test_O02_onlyTheSessionTableIsQueried() {
        let sql = OpenCode.query.lowercased()
        XCTAssertTrue(sql.contains("from session_v2"))
        for secret in ["account", "credential", "control_account", "token"] {
            XCTAssertFalse(sql.contains(secret), "must never read \(secret)")
        }
    }

    func test_O03_recentRootSessionsAreRead() throws {
        try makeDatabase(rows: [
            ("recent", nil, now.addingTimeInterval(-60), nil),
            ("child", "recent", now.addingTimeInterval(-60), nil),          // sub-agent: skipped
            ("old", nil, now.addingTimeInterval(-3 * 86400), nil),          // older than a day: skipped
        ])
        XCTAssertEqual(OpenCode.recentSessions()?.map(\.id), ["recent"])
    }

    func test_O04_busySessionShowsUpInAgentSignal() throws {
        try makeDatabase(rows: [
            ("busy", nil, now.addingTimeInterval(-10), now.addingTimeInterval(-120)),
            ("done-long-ago", nil, now.addingTimeInterval(-5 * 3600), now.addingTimeInterval(-5 * 3600)),
        ])
        OpenCode.isRunning = { true }
        let store = Store(live: false)
        store.syncOpenCode()
        XCTAssertEqual(store.data.sessions.map(\.id), ["busy"], "stopped sessions are not added on first sight")
        XCTAssertEqual(store.data.sessions.first?.status, .working)
        XCTAssertEqual(store.data.sessions.first?.agent, .opencode)
    }

    func test_O06_aSessionOpencodeNoLongerListsIsStopped() throws {
        OpenCode.isRunning = { true }
        try makeDatabase(rows: [])
        let store = Store(live: false)
        var gone = Session(id: "deleted", agent: .opencode, machine: "m", folder: "/w", title: "t")
        gone.status = .working
        store.data.sessions = [gone]
        store.syncOpenCode()   // the database lists no sessions
        XCTAssertEqual(store.data.sessions[0].status, .stopped)
    }

    func test_O05_noDatabaseMeansNoSessions() {
        XCTAssertTrue(OpenCode.recentSessions()?.isEmpty ?? true)
    }

    /// Writes a minimal opencode.db with the columns AgentSignal reads.
    private func makeDatabase(rows: [(id: String, parent: String?, updated: Date, idle: Date?)]) throws {
        try FileManager.default.createDirectory(atPath: OpenCode.configDir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(OpenCode.database, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER,
                                     time_updated INTEGER, time_idle INTEGER, time_archived INTEGER);
            CREATE TABLE credential (id TEXT, value TEXT);
            """, nil, nil, nil)
        for r in rows {
            let ms = { (d: Date?) in d.map { String(Int64($0.timeIntervalSince1970 * 1000)) } ?? "NULL" }
            let parent = r.parent.map { "'\($0)'" } ?? "NULL"
            sqlite3_exec(db, """
                INSERT INTO session_v2 VALUES ('\(r.id)', \(parent), '/work/\(r.id)', 'Title \(r.id)',
                    \(ms(r.updated.addingTimeInterval(-600))), \(ms(r.updated)), \(ms(r.idle)), NULL);
                """, nil, nil, nil)
        }
    }
}
