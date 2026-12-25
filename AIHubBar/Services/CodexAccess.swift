import Foundation

/// What a Codex session may do without asking, from the newest record of its mode in its rollout file
/// (docs/specs/SPEC-session-window.md, «Security»). Codex takes a queued message as the person's own, so a device is not
/// let into a session that asks nothing and has no sandbox, or whose mode can't be read.
enum CodexAccess: Equatable, Sendable {
    /// It asks before some things, or a sandbox holds it.
    case limited
    /// `approval_policy: never` with no sandbox.
    case free
    case unknown

    /// What one file said when it was last read: up to where, and how long it was.
    struct Known: Sendable {
        var end: UInt64
        var size: UInt64
        var access: CodexAccess
    }

    /// A line's mode, when it is a record of it: `turn_context` (written with every answer) or `thread_settings_applied`
    /// (written when the settings change).
    static func mode(_ line: Data) -> CodexAccess? {
        // Most lines are the conversation itself: only those naming such a record are parsed.
        guard line.range(of: Data(#""turn_context""#.utf8)) != nil || line.range(of: Data(#""thread_settings_applied""#.utf8)) != nil,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any] else { return nil }
        let settings: [String: Any]
        switch object["type"] as? String {
        case "turn_context":
            settings = payload
        case "event_msg" where payload["type"] as? String == "thread_settings_applied":
            settings = payload["thread_settings"] as? [String: Any] ?? [:]
        default:
            return nil
        }
        guard let approval = settings["approval_policy"], !(approval is NSNull) else { return .unknown }
        guard approval as? String == "never" else { return .limited }
        let sandbox = (settings["sandbox_policy"] as? [String: Any])?["type"] as? String
        let profile = settings["permission_profile"] as? [String: Any]
        guard sandbox != nil || profile != nil else { return .unknown }
        let open = sandbox == "danger-full-access" || profile?["type"] as? String == "disabled"
            || (profile?["file_system"] as? [String: Any])?["type"] as? String == "unrestricted"
        return open ? .free : .limited
    }

    /// Reads the file from its end back to `start` for the newest record: nil `access` when there is none there, and
    /// where the last whole line ends. Nil when the file can't be read.
    static func read(_ url: URL, from start: UInt64 = 0, piece: Int = 262_144) -> (access: CodexAccess?, end: UInt64)? {
        guard let file = try? FileHandle(forReadingFrom: url), let size = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        var position = size
        // The end of a line whose beginning is in the piece before.
        var rest = Data()
        var end: UInt64?
        while position > start {
            let count = Int(min(UInt64(piece), position - start))
            position -= UInt64(count)
            guard (try? file.seek(toOffset: position)) != nil, let read = try? file.read(upToCount: count), read.count == count
            else { return nil }
            let data = read + rest
            if end == nil, let newline = data.lastIndex(of: 0x0A) { end = position + UInt64(newline - data.startIndex) + 1 }
            var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
            rest = position > start ? Data(lines.removeFirst()) : Data()
            for line in lines.reversed() {
                if let access = mode(Data(line)) { return (access, end ?? start) }
            }
        }
        return (nil, end ?? start)
    }
}

extension HostedSessions {
    /// The session's mode for the rows and the window: only what the file gained since the last look is read.
    func codexAccess(of session: Session) -> CodexAccess {
        guard let file = Self.rollout(of: session) else { return .unknown }
        let known = codexModes[file.url.path]
        if let known, known.size == file.size { return known.access }
        let from = known.map { file.size > $0.size ? $0.end : 0 } ?? 0
        guard let read = CodexAccess.read(file.url, from: from) else { return .unknown }
        let access = read.access ?? (from > 0 ? known?.access : nil) ?? .unknown
        codexModes[file.url.path] = CodexAccess.Known(end: read.end, size: file.size, access: access)
        return access
    }

    /// The same, read anew off the main thread: for a request that is about to be passed on.
    func codexAccessNow(of session: Session) async -> CodexAccess {
        guard let url = Self.rollout(of: session)?.url else { return .unknown }
        return await Task.detached(priority: .userInitiated) { CodexAccess.read(url)?.access ?? .unknown }.value
    }

    private static func rollout(of session: Session) -> (url: URL, size: UInt64)? {
        guard let path = session.transcriptPath, path.hasPrefix("/"), path.hasSuffix(".jsonl") else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize else { return nil }
        return (url, UInt64(size))
    }
}
