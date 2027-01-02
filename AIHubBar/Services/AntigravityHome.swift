import Darwin
import Foundation

/// What `agy` keeps on disk about its conversations, read and never written (checked on agy 1.6.4, 2026-12-26).
struct AntigravityHome: Sendable {
    /// Gemini's folder, `~/.gemini`.
    var folder: URL

    static let live = AntigravityHome(folder: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".gemini"))

    var cli: URL { folder.appending(path: "antigravity-cli") }

    /// Where the Gemini app and the Antigravity app keep theirs (2026-12/2027-01: the same layout as the CLI's). `agy acp`
    /// does not see them, so they are read here and gone on with there.
    var apps: URL { folder.appending(path: "antigravity") }

    static func isConversationID(_ id: String) -> Bool { UUID(uuidString: id) != nil }

    /// The whole conversation, one JSON record per line.
    func transcript(_ id: String) -> URL { cli.appending(path: Self.transcriptPath(id)) }

    func database(_ id: String) -> URL { cli.appending(path: "conversations/\(id).db") }

    /// Made by a Terminal window, which holds it while it has the conversation; an ACP conversation makes none.
    func presenceLock(_ id: String) -> URL { cli.appending(path: "presence/\(id).lock") }

    /// The model the conversation was last answered by (its transcript's newest `model`), read from the end.
    func lastModel(_ id: String, tail: Int = 1_048_576) -> String? {
        guard Self.isConversationID(id), let file = try? FileHandle(forReadingFrom: transcript(id)) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return nil }
        guard (try? file.seek(toOffset: size > UInt64(tail) ? size - UInt64(tail) : 0)) != nil,
              let data = try? file.readToEnd() else { return nil }
        for line in data.split(separator: 0x0A).reversed() where line.range(of: Data(#""model""#.utf8)) != nil {
            if let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               let model = record["model"] as? String, !model.isEmpty { return model }
        }
        return nil
    }

    /// Whether another process has the conversation open: a Terminal window holds its lock and its database; another
    /// `agy acp` (an editor, AI Hub Bar elsewhere) holds only the database. agy refuses neither, so AI Hub Bar looks
    /// before it goes on and before each message. Only an `agy` counts — nothing else writes a conversation, and an
    /// indexer or a backup reading the file is not a second writer — and `own` with every process it started is left
    /// out. Nil — it can't be told: no such conversation, or the processes couldn't be listed.
    func isOpen(_ id: String, own: Int32 = getpid(), processes: () -> [Int32] = CodexProcesses.ofThisUser,
                isAgy: (Int32) -> Bool = AntigravityHome.isAgy) -> Bool? {
        let all = processes()
        guard !all.isEmpty else { return nil }
        return isOpen(id, own: own, agys: all.filter(isAgy))
    }

    /// The same with the `agy` processes already listed: for a look at many conversations at once.
    private func isOpen(_ id: String, own: Int32, agys: [Int32], in root: URL? = nil) -> Bool? {
        guard Self.isConversationID(id) else { return nil }
        let root = root ?? cli
        var database = stat(), lock = stat()
        guard stat(root.appending(path: "conversations/\(id).db").path, &database) == 0 else { return nil }
        let locked = stat(root.appending(path: "presence/\(id).lock").path, &lock) == 0
        return agys.contains { pid in
            guard pid != own, !OpenSessions.isDescendant(pid, of: own) else { return false }
            return CodexQueue.hasOpen(pid: pid, device: database.st_dev, inode: database.st_ino)
                || locked && CodexQueue.hasOpen(pid: pid, device: lock.st_dev, inode: lock.st_ino)
        }
    }

    // MARK: Closed conversations

    /// How far back, and how many, «Можно продолжить» offers.
    static let closedWithin: TimeInterval = 7 * 86_400, closedCount = 10

    /// Where scripts and reviews run agy: a conversation there is not offered.
    static let temporaryFolders = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders", NSTemporaryDirectory()]

    /// The newest conversations of the past week that a person had and can go on with, as sessions that ended: not a
    /// subagent's, with a folder that is still there and is not a temporary one, and open in no other process.
    ///
    /// «A person had»: AI Hub Bar ran it itself (`ran`), or agy gave it a title and does not mark it `non_top_level`.
    /// Most of the rest are `agy -p` runs of scripts and other agents: agy 1.6.4 marks its own so, the earlier ones have
    /// no mark and no title (tried 2026-12-26).
    func closedSessions(now: Date = .now, limit: Int = closedCount, ran: Set<String> = [],
                        temporary: [String] = temporaryFolders, processes: () -> [Int32] = CodexProcesses.ofThisUser,
                        isAgy: (Int32) -> Bool = AntigravityHome.isAgy, isOpen: ((String) -> Bool?)? = nil) -> [Session] {
        let summaries = cli.appending(path: "conversation_summaries.db")
        let marked = !SQLiteReader.rows(summaries, "SELECT 1 FROM pragma_table_info('conversation_summaries') WHERE name = 'non_top_level'",
                                        []).isEmpty
        let ids = ran.filter(Self.isConversationID).sorted()
        // Picked in the query, so that no number of machine runs stands in front of the person's own.
        let rows = SQLiteReader.rows(summaries, """
            SELECT conversation_id, title, workspace_uris, last_modified_time FROM conversation_summaries
            WHERE last_modified_time >= ? AND parent_conversation_id = ''
              AND ((title != ''\(marked ? " AND non_top_level = 0" : "")) OR conversation_id IN (\(ids.map { _ in "?" }.joined(separator: ","))))
            ORDER BY last_modified_time DESC
            """, [.text(AntigravityConversations.stamp(now.addingTimeInterval(-Self.closedWithin)))] + ids.map { .text($0) })
        guard !rows.isEmpty else { return [] }
        let all = processes()
        let agys = all.filter(isAgy)
        var closed: [Session] = []
        for row in rows where closed.count < limit {
            let id = row[0].text
            let workspaces = (try? JSONSerialization.jsonObject(with: Data(row[2].text.utf8))) as? [String] ?? []
            var isFolder: ObjCBool = false
            guard Self.isConversationID(id), let updated = AntigravityConversations.date(row[3].text),
                  let folder = workspaces.first.flatMap(URL.init(string:))?.path, !folder.isEmpty,
                  FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue,
                  SessionFolderFiles.isSessionFolder(folder), !Self.isInside(folder, temporary),
                  (isOpen.map { $0(id) } ?? (all.isEmpty ? nil : self.isOpen(id, own: getpid(), agys: agys))) == false
            else { continue }
            let title = row[1].text.isEmpty ? firstMessage(transcript(id)) : row[1].text
            var record: [String: Any] = [
                "session_id": id, "cwd": folder, "project": URL(fileURLWithPath: folder).lastPathComponent,
                "project_path": folder, "state": "ended", "agent": AgentKind.antigravity.rawValue,
                "updated_at": HostedRow.stamp(updated), "transcript_path": transcript(id).path,
            ]
            if let title { record["first_prompt"] = String(title.prefix(HostedRow.promptLimit)) }
            guard let data = try? JSONSerialization.data(withJSONObject: record),
                  let session = try? JSONDecoder().decode(Session.self, from: data) else { continue }
            closed.append(session)
        }
        return closed
    }

    // MARK: Open conversations

    /// The conversations open in another process now — a Terminal window, the Gemini app, the Antigravity app — as
    /// sessions of the list: agy has no hook that would report them. An app lets a conversation go while it still shows
    /// it, so one of its last two hours counts too while the app runs. Runs of scripts are left out as in
    /// `closedSessions`; in an app every conversation is a person's.
    func openSessions(now: Date = .now, temporary: [String] = temporaryFolders, processes: () -> [Int32] = CodexProcesses.ofThisUser,
                      holders: (Int32) -> Bool = { ["agy", "language_server"].contains(AntigravityHome.executable($0)) },
                      own: Int32 = getpid(), home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Session] {
        let places = [(cli, false), (apps, true)].filter { FileManager.default.fileExists(atPath: Self.summaries($0.0).path) }
        guard !places.isEmpty else { return [] }
        let holding = processes().filter(holders)
        guard !holding.isEmpty else { return [] }
        return places.flatMap { root, isApp in
            let summaries = Self.summaries(root)
            let marked = !isApp && !SQLiteReader.rows(summaries, "SELECT 1 FROM pragma_table_info('conversation_summaries') WHERE name = 'non_top_level'", []).isEmpty
            let persons = isApp ? "" : marked ? " AND non_top_level = 0" : " AND title != ''"
            let rows = SQLiteReader.rows(summaries, """
                SELECT conversation_id, title, workspace_uris, last_modified_time, status FROM conversation_summaries
                WHERE last_modified_time >= ? AND parent_conversation_id = ''\(persons) ORDER BY last_modified_time DESC LIMIT 30
                """, [.text(AntigravityConversations.stamp(now.addingTimeInterval(-Self.closedWithin)))])
            return rows.compactMap { row -> Session? in
                let id = row[0].text
                // The app's list names the CLI's conversations too: those have no file here.
                guard let updated = AntigravityConversations.date(row[3].text),
                      let open = isOpen(id, own: own, agys: holding, in: root),
                      open || isApp && now.timeIntervalSince(updated) < SessionRules.staleAfter else { return nil }
                let workspaces = (try? JSONSerialization.jsonObject(with: Data(row[2].text.utf8))) as? [String] ?? []
                let folder = workspaces.first.flatMap(URL.init(string:))?.path ?? ""
                guard isApp || !folder.isEmpty && !Self.isInside(folder, temporary) else { return nil }
                let transcript = root.appending(path: Self.transcriptPath(id))
                var record: [String: Any] = [
                    // An app's conversation needs no project; the home folder is one no device gets files from.
                    "session_id": id, "cwd": folder.isEmpty ? home.path : folder,
                    "project": folder.isEmpty ? "Antigravity" : URL(fileURLWithPath: folder).lastPathComponent,
                    "state": open && row[4].text.contains("RUNNING") ? "running" : "done", "agent": AgentKind.antigravity.rawValue,
                    "updated_at": HostedRow.stamp(updated), "transcript_path": transcript.path,
                ]
                if !folder.isEmpty { record["project_path"] = folder }
                if isApp { record["entrypoint"] = Session.antigravityApp }
                if let title = row[1].text.isEmpty ? firstMessage(transcript) : row[1].text {
                    record["first_prompt"] = String(title.prefix(HostedRow.promptLimit))
                }
                return (try? JSONSerialization.data(withJSONObject: record)).flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
            }
        }
    }

    private static func summaries(_ root: URL) -> URL { root.appending(path: "conversation_summaries.db") }

    private static func transcriptPath(_ id: String) -> String { "brain/\(id)/.system_generated/logs/transcript_full.jsonl" }

    private static func isInside(_ folder: String, _ places: [String]) -> Bool {
        let paths = [folder, URL(fileURLWithPath: folder).resolvingSymlinksInPath().path]
        return places.contains { place in
            let root = place.count > 1 && place.hasSuffix("/") ? String(place.dropLast()) : place
            return paths.contains { $0 == root || $0.hasPrefix(root + "/") }
        }
    }

    /// The first thing the person wrote, for a conversation agy gave no title.
    private func firstMessage(_ transcript: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: transcript) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 65_536) else { return nil }
        var lines: [SessionTranscript.Line] = []
        for record in String(decoding: head, as: UTF8.self).split(separator: "\n") {
            SessionTranscript.append(record: record, to: &lines)
            if let first = lines.first(where: { $0.kind == .user }) {
                return String(first.text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(HostedRow.promptLimit))
            }
        }
        return nil
    }

    static func isAgy(_ pid: Int32) -> Bool { executable(pid) == "agy" }

    static func executable(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return (path as NSString).lastPathComponent
    }
}
