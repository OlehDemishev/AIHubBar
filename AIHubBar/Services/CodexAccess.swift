import Foundation

/// What a Codex session may do without asking, from the newest record of its mode in its rollout file
/// (docs/specs/SPEC-session-window.md, «Security»). Codex takes a queued message as the person's own, so a device is not
/// let into a session with no sandbox that runs commands without asking, or whose mode can't be read.
///
/// With no sandbox of its own Codex asks only under `untrusted`: under `on-request` and the granular policy a command not
/// marked dangerous runs without a question (`render_decision_for_unmatched_command` in codex-cli 0.173.0's
/// `core/src/exec_policy.rs`).
enum CodexAccess: Equatable, Sendable {
    /// It asks before anything not known to be safe (`untrusted`), or its own sandbox holds it.
    case limited
    /// No sandbox of its own, and not `untrusted`.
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
        if approval as? String == "untrusted" { return .limited }
        // Two fields may say it: the freer one counts, and one that isn't understood leaves it unknown.
        let said = [settings["sandbox_policy"].map(sandbox(policy:)), settings["permission_profile"].map(sandbox(profile:))]
            .compactMap { $0 }
        if said.contains(.free) { return .free }
        return !said.isEmpty && said.allSatisfy { $0 == .limited } ? .limited : .unknown
    }

    /// `sandbox_policy`: the sandbox alone, whatever is asked.
    private static func sandbox(policy: Any) -> CodexAccess {
        switch (policy as? [String: Any])?["type"] as? String {
        case "read-only", "workspace-write": .limited
        case "danger-full-access", "external-sandbox": .free
        default: .unknown
        }
    }

    /// `permission_profile`, the same in newer words. «External» is a sandbox Codex is told of and doesn't apply; write
    /// access to the root leaves nothing held.
    private static func sandbox(profile: Any) -> CodexAccess {
        guard let profile = profile as? [String: Any], let type = profile["type"] as? String else { return .unknown }
        if type == "disabled" || type.hasPrefix("external") { return .free }
        let files = profile["file_system"] as? [String: Any]
        let kind = files?["type"] as? String
        if kind == "unrestricted" || kind?.hasPrefix("external") == true { return .free }
        guard type == "managed", kind == "restricted" else { return .unknown }
        let writesEverywhere = (files?["entries"] as? [[String: Any]] ?? []).contains { entry in
            entry["access"] as? String == "write"
                && ((entry["path"] as? [String: Any])?["value"] as? [String: Any])?["kind"] as? String == "root"
        }
        return writesEverywhere ? .free : .limited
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

extension CodexAccess {
    /// The mode in the session's file as it is now; a file that isn't there says nothing.
    static func now(transcript: String?) async -> CodexAccess {
        guard let transcript, transcript.hasPrefix("/"), transcript.hasSuffix(".jsonl") else { return .unknown }
        let url = URL(fileURLWithPath: transcript)
        return await Task.detached(priority: .userInitiated) {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return .unknown }
            return CodexAccess.read(url)?.access ?? .unknown
        }.value
    }
}
