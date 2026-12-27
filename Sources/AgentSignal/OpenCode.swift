import AppKit
import SQLite3

/// opencode keeps its sessions in a local SQLite database. We read it (read-only) instead of
/// installing anything. Only the session_v2 table is read; the tables holding logins and
/// secrets (account, control_account, credential) are never touched.
///
/// Limitation: opencode does not store pending permission requests, so from here its sessions show
/// Working / Finished / Stopped but never Needs you. Its plugin (see HookInstaller) reports those.
enum OpenCode {
    static let database = Paths.home + "/.local/share/opencode/opencode.db"
    static let configDir = Paths.home + "/.local/share/opencode"

    /// The two queries AgentSignal runs on opencode's database.
    static let query = """
        SELECT id, directory, title, time_created, time_updated, time_idle, time_archived
        FROM session_v2 WHERE parent_id IS NULL AND time_updated > ?
        """

    static let parentQuery = "SELECT parent_id FROM session_v2 WHERE id = ?"

    struct Row {
        let id, directory, title: String
        let updated, idle: Date?
        let created: Date
        let archived: Bool
    }

    /// The opencode desktop app. Its background server keeps running after you close the app,
    /// so we look for the app itself, not the server.
    static let desktopBundleID = "ai.opencode.desktop"

    /// The opencode desktop app's background server keeps running after the app closes, and
    /// serves opencode's web UI. Its address is in ~/.local/state/opencode/service.json; only the
    /// url and pid are read from that file (not the password it also holds).
    static func webURL() -> URL? {
        struct Service: Decodable { var url: String; var pid: Int32? }
        guard let data = FileManager.default.contents(atPath: Paths.home + "/.local/state/opencode/service.json"),
              let service = try? JSONDecoder().decode(Service.self, from: data),
              service.pid.map({ kill($0, 0) == 0 }) ?? true else { return nil }
        guard let url = URL(string: service.url),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// Whether opencode is open: the `opencode` command in a terminal, or the desktop app.
    /// (Tests swap this out.)
    nonisolated(unsafe) static var isRunning: () -> Bool = {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: desktopBundleID).isEmpty { return true }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "opencode"]
        process.standardOutput = Pipe()
        guard (try? process.run()) != nil else { return true }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func open() -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: database) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(database, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200)
        return db
    }

    /// The session you started: a sub-agent's leads to the one that started it. Any other id is returned as it is.
    static func topSession(of id: String) -> String {
        guard let db = open() else { return id }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, parentQuery, -1, &statement, nil) == SQLITE_OK else { return id }
        defer { sqlite3_finalize(statement) }
        var top = id
        for _ in 0..<10 {   // sub-agents can start their own
            sqlite3_reset(statement)
            sqlite3_bind_text(statement, 1, top, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(statement) == SQLITE_ROW, let parent = sqlite3_column_text(statement, 0) else { break }
            top = String(cString: parent)
        }
        return top
    }

    /// Sessions touched in the last `hours` hours. nil: the database can't be read right now.
    static func recentSessions(hours: Double = 24) -> [Row]? {
        guard let db = open() else { return nil }
        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64((Date().timeIntervalSince1970 - hours * 3600) * 1000))

        var rows: [Row] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
            func date(_ i: Int32) -> Date? {
                sqlite3_column_type(statement, i) == SQLITE_NULL ? nil
                    : Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, i)) / 1000)
            }
            rows.append(Row(id: text(0), directory: text(1), title: text(2),
                            updated: date(4), idle: date(5), created: date(3) ?? Date(),
                            archived: date(6) != nil))
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? rows : nil
    }

    /// Busy if updated after it last went idle. Idle for over 2 hours counts as stopped.
    /// If opencode isn't running at all, nothing is busy: closing it mid-task never marks it idle.
    static func status(of row: Row, opencodeRunning: Bool = true) -> SessionStatus {
        if row.archived { return .stopped }
        if !opencodeRunning { return .stopped }
        let updated = row.updated ?? row.created
        if let idle = row.idle, idle >= updated {
            return Date().timeIntervalSince(idle) > 2 * 3600 ? .stopped : .finished
        }
        return .working
    }
}
