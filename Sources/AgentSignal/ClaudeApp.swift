import Foundation

/// The Claude desktop app keeps a small record file for each session it runs:
///   - Code tab sessions (on this Mac, over SSH, or Remote Control):
///     ~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_*.json
///   - Cowork sessions:
///     ~/Library/Application Support/Claude/local-agent-mode-sessions/<account>/<org>/local_*.json
///     plus local_*/audit.jsonl, the session's event log.
/// We only read these files (title, folder, times, SSH host and the "needs you" flags). Fields
/// we don't decode, like the account name, email or prompts, are skipped by the decoder.
/// Nothing here goes online. Cloud sessions are not in these files (the app fetches them live).
enum ClaudeApp {
    static let folder = Paths.home + "/Library/Application Support/Claude"
    static let codeFolder = folder + "/claude-code-sessions"
    static let coworkFolder = folder + "/local-agent-mode-sessions"

    /// The fields of a Code tab record we use.
    struct CodeRecord: Decodable {
        struct Summary: Decodable { var status_category: String?; var needs_action: String?; var status_detail: String? }
        struct SSH: Decodable { var name: String?; var sshHost: String?; var remoteCwd: String? }
        var sessionId: String
        var cliSessionId: String?
        var cwd: String?
        var title: String?
        var createdAt: Double?
        var lastActivityAt: Double?
        var isArchived: Bool?
        var interruptedAwaitingPerson: Bool?
        var postTurnSummary: Summary?
        var postTurnSummaryFor: String?
        var lastAssistantUuid: String?
        var sshConfig: SSH?
        /// Present when Remote Control (claude.ai or the phone app) started this session.
        var remoteControlSpawn: RemoteControl?
        struct RemoteControl: Decodable {
            var ccrSessionId: String?
            /// A thread a Claude project started on this Mac (not a Remote Control reconnect).
            var projectThreadChild: Bool?
        }
    }

    /// The fields of a Cowork record we use.
    struct CoworkRecord: Decodable {
        var sessionId: String
        var cliSessionId: String?
        var title: String?
        var userSelectedFolders: [String]?
        var createdAt: Double?
        var lastActivityAt: Double?
        var isArchived: Bool?
    }

    /// One session the app knows about, already turned into what AgentSignal shows.
    struct Found: Equatable {
        var id, title, folder: String
        var recordID = ""   // the app's own id (local_…); `id` is the Claude Code session id when known
        var sshHost: String?
        /// The Claude organization the app was signed in to. Its records are in <account>/<organization>/.
        var organization = ""
        var cowork: Bool
        var remoteControl = false
        /// A thread of a Claude project, and its first request when the app left it untitled.
        var projectThread = false
        var firstAsk = ""
        /// The app's own one-line note on where the session stands after its latest turn
        /// ("release out; no machine updates needed"). "" while a newer turn is running.
        var report = ""
        /// Which turn that note is about. nil: no note.
        var noteID: String?
        /// When you archived it.
        var archived: Date?
        var status: SessionStatus
        var created, lastActivity: Date
    }

    /// Sessions whose record changed in the last `hours` hours.
    static func recentSessions(hours: Double = 24, now: Date = Date()) -> [Found] {
        let since = now.addingTimeInterval(-hours * 3600)
        let code = recordFiles(in: codeFolder, since: since).compactMap { url -> Found? in
            guard let r = decode(CodeRecord.self, url) else { return nil }
            var f = found(code: r, now: now)
            f.organization = url.deletingLastPathComponent().lastPathComponent
            if r.isArchived == true { f.archived = modified(url) }   // the record itself doesn't say when
            if f.projectThread, f.title.isEmpty, let cli = r.cliSessionId {
                f.firstAsk = firstAsk(transcriptHead: transcriptHead(session: cli, folder: r.cwd ?? ""))
            }
            return f
        }
        let cowork = recordFiles(in: coworkFolder, since: since).compactMap { url -> Found? in
            guard let r = decode(CoworkRecord.self, url) else { return nil }
            let audit = url.deletingPathExtension().appendingPathComponent("audit.jsonl")
            var f = found(cowork: r, auditTail: tail(of: audit), now: now)
            f.organization = url.deletingLastPathComponent().lastPathComponent
            return f
        }
        return code + cowork
    }

    static func found(code r: CodeRecord, now: Date = Date()) -> Found {
        let last = date(r.lastActivityAt) ?? now
        let summaryIsFresh = r.postTurnSummaryFor != nil && r.postTurnSummaryFor == r.lastAssistantUuid
        let category = summaryIsFresh ? r.postTurnSummary?.status_category : nil
        let needsAction = summaryIsFresh && !(r.postTurnSummary?.needs_action ?? "").isEmpty

        let status: SessionStatus
        if r.isArchived == true { status = .stopped }
        else if r.interruptedAwaitingPerson == true || needsAction || ["blocked", "need_input"].contains(category) { status = .needsYou }
        else if category != nil { status = idle(since: last, now: now) }
        else { status = quiet(since: last, now: now) }

        let folder = r.sshConfig?.remoteCwd ?? r.cwd ?? ""
        return Found(id: r.cliSessionId ?? r.sessionId, title: isPlaceholder(r.title) ? "" : r.title!, folder: folder, recordID: r.sessionId,
                     sshHost: r.sshConfig.flatMap { $0.name ?? $0.sshHost }, cowork: false,
                     remoteControl: r.remoteControlSpawn != nil, projectThread: r.remoteControlSpawn?.projectThreadChild == true,
                     report: summaryIsFresh ? (r.postTurnSummary?.status_detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : "",
                     noteID: summaryIsFresh ? "\(r.postTurnSummaryFor!) \(r.postTurnSummary?.status_detail ?? "")" : nil, status: status,
                     created: date(r.createdAt) ?? last, lastActivity: last)
    }

    /// Cowork's status comes from the end of its event log: a permission request with no answer
    /// yet is "needs you", a final "result" line is finished, anything else is working.
    static func found(cowork r: CoworkRecord, auditTail: [String], now: Date = Date()) -> Found {
        let last = date(r.lastActivityAt) ?? now
        var status = quiet(since: last, now: now)
        for line in auditTail.reversed() {
            if line.contains(#""subtype":"permission_request""#) { status = .needsYou; break }
            if line.contains(#""subtype":"permission_response""#) { break }
            if line.hasPrefix(#"{"type":"result""#) { status = idle(since: last, now: now); break }
            if line.hasPrefix(#"{"type":"assistant""#) || line.hasPrefix(#"{"type":"user""#) { break }
        }
        if r.isArchived == true { status = .stopped }
        return Found(id: r.cliSessionId ?? r.sessionId, title: r.title ?? "",
                     folder: r.userSelectedFolders?.first ?? "", recordID: r.sessionId, sshHost: nil, cowork: true, status: status,
                     created: date(r.createdAt) ?? last, lastActivity: last)
    }

    /// Claude app projects, oldest first. The app lists them in
    /// local-agent-mode-sessions/<account>/<org>/remote-session-spaces.json with only an id and a folder name.
    static func projectSpaces() -> [(id: String, name: String, organization: String)] {
        struct File: Decodable {
            struct Entry: Decodable { var sessionId: String; var folders: [String]? }
            var entries: [Entry]
        }
        let fm = FileManager.default
        func children(_ path: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: path)) ?? []).map { path + "/" + $0 } }
        return children(coworkFolder).flatMap(children)
            .flatMap { folder in
                (decode(File.self, URL(fileURLWithPath: folder + "/remote-session-spaces.json"))?.entries ?? []).compactMap { e in
                    e.folders?.first.map { (e.sessionId, ($0 as NSString).lastPathComponent, (folder as NSString).lastPathComponent) }
                }
            }
    }

    /// When each cloud session last ran a command on this Mac. A cloud session that was given a
    /// folder here works in it through the Claude app, and the app notes each command in its own log:
    ///     2026-12-10 08:48:40 [info] [remote-bash] vmUser=rcw-<session id> mounts=SciML-Course:rw+hide cmdLen=491
    /// Only the time and the session id of those lines are read (the log doesn't hold the command
    /// itself), from the last 2 MB of ~/Library/Logs/Claude/main.log. Keys are ids in lower case, without prefix.
    static func cloudCommandTimes() -> [String: Date] {
        guard let handle = FileHandle(forReadingAtPath: Paths.home + "/Library/Logs/Claude/main.log") else { return [:] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 2_000_000 ? size - 2_000_000 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"   // the log is in this Mac's own time
        var times: [String: Date] = [:]
        for line in text.split(separator: "\n") where line.contains("[remote-bash] vmUser=rcw-") {
            guard let user = line.range(of: "vmUser=rcw-"), let date = format.date(from: String(line.prefix(19))) else { continue }
            let id = String(line[user.upperBound...].prefix { $0.isLetter || $0.isNumber })
            if date > (times[id] ?? .distantPast) { times[id] = date }
        }
        return times
    }

    /// The app's default name for a session it hasn't titled, like "Local session (from a project)".
    /// The folder name says more, so we keep that instead.
    static func isPlaceholder(_ title: String?) -> Bool {
        (title ?? "").isEmpty || title!.hasPrefix("Local session")
    }

    // MARK: A project thread's first request

    /// The first 64 KB (to the end of a line) of a Claude Code transcript (~/.claude/projects/<folder>/<session>.jsonl).
    /// Only read for a Claude project thread the app hasn't titled, and only its first request is kept.
    static func transcriptHead(session: String, folder: String) -> [String] {
        let root = Paths.home + "/.claude/projects"
        let encoded = String(folder.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let fm = FileManager.default
        var path = root + "/" + encoded + "/" + session + ".jsonl"
        if !fm.fileExists(atPath: path) {
            let dirs = (try? fm.contentsOfDirectory(atPath: root)) ?? []
            guard let dir = dirs.first(where: { fm.fileExists(atPath: root + "/" + $0 + "/" + session + ".jsonl") }) else { return [] }
            path = root + "/" + dir + "/" + session + ".jsonl"
        }
        return transcriptHead(path: path)
    }

    static func transcriptHead(path: String) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        var head = handle.readData(ofLength: 65_536)
        // A first request with a pasted log can be longer than that: read its line to the end, up to 4 MB.
        while head.last != 0x0A, head.count < 4_000_000, case let more = handle.readData(ofLength: 65_536), !more.isEmpty {
            head += more.contains(0x0A) ? more[...more.firstIndex(of: 0x0A)!] : more
        }
        let text = String(decoding: head, as: UTF8.self)
        return text.split(separator: "\n").map(String.init)
    }

    /// The name Claude Code itself gave a session, kept in its transcript as one-line records:
    /// the name you typed with /rename ("custom-title"), else its own ("agent-name", "ai-title").
    /// The newest of each kind counts. Only those lines are read; the file is searched from its end.
    static let yourTitle = [("custom-title", "customTitle")], claudesTitle = [("agent-name", "agentName"), ("ai-title", "aiTitle")]

    static func transcriptTitle(path: String, kinds: [(String, String)] = yourTitle + claudesTitle) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return nil }
        for (kind, key) in kinds {
            // Only at the start of a line: inside a message the same words are escaped.
            let marker = Data(("\n{\"type\":\"" + kind + "\"").utf8)
            var end = data.endIndex
            // The newest one can be cut off while the file is being written: then the one before it counts.
            while end > data.startIndex {
                let start: Data.Index
                if let found = data.range(of: marker, options: .backwards, in: data.startIndex..<end) { start = found.lowerBound + 1 }
                else if data.starts(with: marker.dropFirst()) { start = data.startIndex }
                else { break }
                let lineEnd = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
                if let json = try? JSONSerialization.jsonObject(with: data[start..<lineEnd]) as? [String: Any] {
                    let title = (json[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if title.isEmpty { break }
                    if !isPlaceholder(title) { return title }
                    // "Local session (from a project)" is no name: look for an older one.
                }
                end = start
            }
        }
        return nil
    }

    /// What a Claude project thread calls itself, from the tools it uses in its own transcript:
    /// the newest title it set when it renamed itself, and the heading of its first task list.
    /// Tool results quote the same words escaped, so only real calls match.
    static func threadNames(path: String) -> (renamed: String?, firstTask: String?) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return (nil, nil) }
        /// The input of that tool call, from the line (one message) that holds `marker`.
        func input(of tool: String, marker: String, backwards: Bool = false) -> [String: Any]? {
            guard let found = data.range(of: Data(marker.utf8), options: backwards ? .backwards : []) else { return nil }
            let start = data[..<found.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let end = data[found.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
            guard let json = try? JSONSerialization.jsonObject(with: data[start..<end]) as? [String: Any],
                  let parts = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return nil }
            let calls = parts.filter { $0["type"] as? String == "tool_use" && ($0["name"] as? String)?.hasSuffix(tool) == true }
            return (backwards ? calls.last : calls.first)?["input"] as? [String: Any]
        }
        func line(_ text: Any?) -> String? {
            let first = (text as? String)?.split(separator: "\n").first.map { clean(String($0)) } ?? ""
            return first.isEmpty ? nil : first
        }
        // A thread working on this Mac sends its task list as a message marked live_status; its other messages are reports.
        return (line(input(of: "rename_thread", marker: #"rename_thread","input":{"#, backwards: true)?["title"]),
                line(input(of: "update_progress_checklist", marker: #"update_progress_checklist","input":{"#)?["text"])
                    ?? line(input(of: "send_message", marker: #""live_status":"update""#)?["message"]))
    }

    /// The cloud session of the Claude project thread that started this session, without its prefix. It is
    /// in the first message: <relay from="coordinator" session="session_X" …>. That thread's title is the best name.
    static func threadID(transcriptHead lines: [String]) -> String? {
        guard let first = messages(in: lines).first,
              let tag = first.range(of: #"^\s*<relay from="coordinator"[^>]*>"#, options: .regularExpression),
              let id = first[tag].range(of: #"(?<= session=")\w+"#, options: .regularExpression) else { return nil }
        return bridgeTail(String(first[id]))
    }

    /// Messages sent to the session, in order. The one a project thread starts with is marked isMeta, so those count too.
    private static func messages(in lines: [String]) -> [String] {
        lines.filter { $0.contains(#""type":"user""#) }.compactMap { line in
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  json["type"] as? String == "user", let message = json["message"] as? [String: Any] else { return nil }
            if let s = message["content"] as? String { return s }
            let parts = message["content"] as? [[String: Any]] ?? []
            return parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
    }

    /// A short name from the thread's first request. A thread a coordinator started is named after what
    /// you wrote in it, unless that says too little ("?"), else after the coordinator's note (the task
    /// itself; the messages quoted with it are only context); one you started directly, after your own
    /// words. "" if there is no text, such as only a picture.
    static func firstAsk(transcriptHead lines: [String], noteFirst: Bool = true) -> String {
        let texts = messages(in: lines)
        if noteFirst, texts.first?.contains("<relay") == true,
           let yours = texts.lazy.filter({ $0.contains("<wake") })
               .compactMap({ tagText("message", attributes: #"\s[^>]*from="human"[^>]*"#, in: $0).map(clean) }).first(where: { $0.count >= 12 }) {
            return shorten(yours)
        }
        for text in texts {
            if noteFirst, text.contains("<relay"), let note = tagText("note", attributes: #"(?:\s[^>]*)?"#, in: text).map(clean), !note.isEmpty { return shorten(note) }
            if let words = personsWords(in: text) { return shorten(words) }
        }
        for text in texts {
            if let note = tagText("note", attributes: #"(?:\s[^>]*)?"#, in: text).map(clean), !note.isEmpty { return shorten(note) }
        }
        return ""
    }

    /// What the person wrote in one message sent to a session: the text itself when it was typed
    /// straight in, or their words inside a Claude project's envelope (their message, or what a
    /// coordinator quoted of theirs). nil when the message holds none, like a notice or a picture.
    static func personsWords(in text: String) -> String? {
        for (tag, attributes) in [("cited", #"\s[^>]*author="user"[^>]*"#), ("message", #"(?:\s[^>]*)?"#)] {
            if let words = tagText(tag, attributes: attributes, in: text).map(clean), !words.isEmpty { return words }
        }
        // Anything else in tags (<name …>…</name>) wasn't typed by a person. A lone "<" was: "why is a < b?".
        let inTags = text.range(of: #"^\s*<[A-Za-z]|<([A-Za-z][\w-]*)[^>]*>[\s\S]*</\1>"#, options: .regularExpression) != nil
        let typed = clean(text, keepTags: true)
        return inTags || typed.isEmpty ? nil : typed
    }

    /// The latest request in a message: the person's words, else a coordinator's note, cut to 200 characters.
    static func ask(in text: String) -> String? {
        let words = personsWords(in: text) ?? tagText("note", attributes: #"(?:\s[^>]*)?"#, in: text).map(clean)
        guard let words, !words.isEmpty else { return nil }
        return words.count > 200 ? String(words.prefix(200)) + "…" : words
    }

    /// The latest request Claude Code noted in a transcript ("last-prompt" lines), for sessions
    /// that were already there before AgentSignal started keeping it from hook events.
    static func transcriptLastAsk(path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return nil }
        let marker = Data("\n{\"type\":\"last-prompt\"".utf8)
        var end = data.endIndex
        // The newest of these lines can be empty (a turn started by something other than you): look a few back.
        for _ in 0..<8 {
            guard let found = data.range(of: marker, options: .backwards, in: data.startIndex..<end) else { return nil }
            let start = found.lowerBound + 1
            let lineEnd = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            if let json = try? JSONSerialization.jsonObject(with: data[start..<lineEnd]) as? [String: Any],
               let prompt = json["lastPrompt"] as? String, let ask = ask(in: prompt) { return ask }
            end = found.lowerBound
            if end <= data.startIndex { return nil }
        }
        return nil
    }

    /// The text inside the first <tag ...>…</tag>.
    private static func tagText(_ tag: String, attributes: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "<" + tag + attributes + #">([\s\S]*?)</"# + tag + ">"),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    /// Without tags, file mentions (@"…") or extra spaces.
    private static func clean(_ text: String) -> String { clean(text, keepTags: false) }
    private static func clean(_ text: String, keepTags: Bool) -> String {
        // A message copied into a Claude project's envelope has its < > & written as &lt; &gt; &amp;.
        // What you typed straight in (keepTags) stays as you wrote it.
        var text = text
        if !keepTags {
            for (code, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: code, with: character)
            }
        }
        // A reply starts with a marker and the quoted line it answers ("> …"): neither is the request.
        let unquoted = text.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s*>.*$"#, with: " ", options: .regularExpression)
        if !unquoted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = unquoted }
        // Pasted output (``` blocks) says nothing about the request, unless it is all there is.
        let prose = text.replacingOccurrences(of: #"```[\s\S]*?(```|$)"#, with: " ", options: .regularExpression)
        let kept = prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text.replacingOccurrences(of: "```", with: " ") : prose
        return (keepTags ? kept : kept.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression))
            .replacingOccurrences(of: #"@"[^"]*""#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Its first sentence, at most about 60 characters, cut between words. "e.g.", "i.e." and "vs." don't end one.
    private static func shorten(_ text: String) -> String {
        var s = text
        if let end = s.range(of: #"(?i)(?<!\b(?:e\.g|i\.e|vs))[.?!](\s|$)"#, options: .regularExpression), s.distance(from: s.startIndex, to: end.lowerBound) >= 12 {
            s = String(s[...end.lowerBound])
            while s.hasSuffix(".") { s.removeLast() }
        }
        guard s.count > 60 else { return s }
        let cut = s.prefix(60)
        return String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut) + "…"
    }

    /// Nothing says its turn is over, so it is working, also through a long command that writes nothing.
    /// After 2 hours of silence it counts as stopped.
    private static func quiet(since last: Date, now: Date) -> SessionStatus {
        now.timeIntervalSince(last) > 2 * 3600 ? .stopped : .working
    }

    /// Done with its turn: Finished, or Stopped after 2 quiet hours.
    private static func idle(since last: Date, now: Date) -> SessionStatus {
        now.timeIntervalSince(last) > 2 * 3600 ? .stopped : .finished
    }

    private static func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// Each running Claude Code (terminal or app) keeps ~/.claude/sessions/<pid>.json. With Remote
    /// Control on it names its copy in Anthropic's session list (bridgeSessionId), and in the app the
    /// app's own record id (hostSessionId). Read-only, a few small files.
    struct Running: Decodable {
        var pid: Int32?
        var sessionId: String
        var bridgeSessionId: String?
        var hostSessionId: String?
        /// "busy", "idle" or "shell", and when it last changed (ms).
        var status: String?
        var statusUpdatedAt: Double?
        /// The session's name. "derived" names are made from the folder ("agentfs-9c") and say nothing.
        var name: String?
        var nameSource: String?
        /// Set when this session was sent to the background: it carries on as that job's session.
        var parkedJobId: String?
    }

    /// `configDirs` are the config folders of your Claude logins (~/.claude, and any CLAUDE_CONFIG_DIR).
    static func running(configDirs: Set<String>) -> [Running] {
        let files = configDirs.sorted().flatMap { dir in
            (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir + "/sessions"), includingPropertiesForKeys: nil)) ?? []
        }
        return files.filter { $0.pathExtension == "json" }.compactMap { decode(Running.self, $0) }
    }

    /// cse_X and session_X name the same session.
    static func bridgeTail(_ id: String) -> String { id.split(separator: "_", maxSplits: 1).last.map(String.init) ?? id }

    private static func decode<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// local_*.json files two folders down (<account>/<org>/), changed since `since`.
    private static func recordFiles(in root: String, since: Date) -> [URL] {
        let fm = FileManager.default
        func children(_ path: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: path)) ?? []).map { path + "/" + $0 } }
        return children(root).flatMap(children).flatMap(children)
            .filter { ($0 as NSString).lastPathComponent.hasPrefix("local_") && $0.hasSuffix(".json") }
            .map { URL(fileURLWithPath: $0) }
            .filter { modified($0) > since }
    }

    /// The app's own ids (local_…) of the records changed in the last day, from their file names.
    static func recentRecordIDs() -> Set<String> {
        let since = Date().addingTimeInterval(-24 * 3600)
        return Set((recordFiles(in: codeFolder, since: since) + recordFiles(in: coworkFolder, since: since)).map { $0.deletingPathExtension().lastPathComponent })
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// The last few lines of a log, reading only its last 64 KB.
    private static func tail(of url: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").suffix(20).map(String.init)
    }
}
