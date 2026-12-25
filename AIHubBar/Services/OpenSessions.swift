import Darwin
import Foundation

/// Whether a session of this Mac is open anywhere (docs/specs/SPEC-session-window.md, stage 2 and «Security»). Claude
/// Code does not stop a second process from opening an open session, and two processes then write one file: AI Hub Bar
/// has to ask before it goes on with one. Two things are asked, since neither is enough alone: Claude Code's registry of
/// its live processes (`<config>/sessions/<pid>.json`, one file each) and the hook's record of the session — when one of
/// two processes ends, its `SessionEnd` writes `ended` over a session still open in the other.
enum OpenSessions {
    /// What a registry file says of its process; the rest of it is not read.
    private struct Holder: Decodable {
        var pid: Int32?
        var sessionId: String?
    }

    /// A live Claude Code (Copilot, Codex) process. The native installer's binary is named by its version
    /// (`…/claude/versions/2.1.358`): taken too, so a session open in one is not read as closed.
    static func isAlive(_ pid: Int32) -> Bool {
        if SessionStore.isClaudeProcessAlive(pid) { return true }
        guard pid > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return false }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .contains("/claude/versions/")
    }

    /// The live processes whose registry file names session `id`. A file that can't be read or isn't what is expected is
    /// skipped; the `*.key` files beside them are never opened.
    static func holders(of id: String, in directories: [URL], isAlive: (Int32) -> Bool = OpenSessions.isAlive) -> [Int32] {
        var found: [Int32] = []
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), let holder = try? JSONDecoder().decode(Holder.self, from: data),
                      holder.sessionId == id, let pid = holder.pid, pid > 0, !found.contains(pid), isAlive(pid) else { continue }
                found.append(pid)
            }
        }
        return found
    }

    /// Where the processes of this session register: the default config folder, and the one its transcript is in
    /// (`<config>/projects/<slug>/<file>.jsonl`, as under another account's `CLAUDE_CONFIG_DIR`).
    static func registries(for session: Session?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [home.appending(path: ".claude"), otherConfig(of: session, home: home)].compactMap {
            $0?.appending(path: "sessions", directoryHint: .isDirectory)
        }
    }

    /// The config folder of another account the session belongs to; nil for the default one. `claude --resume` finds the
    /// session only with it.
    static func otherConfig(of session: Session?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        guard session?.agent == .claudeCode, let path = session?.transcriptPath, path.hasPrefix("/"), path.hasSuffix(".jsonl") else { return nil }
        let projects = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        guard projects.lastPathComponent == "projects" else { return nil }
        let config = projects.deletingLastPathComponent().standardizedFileURL
        return config.path == home.appending(path: ".claude").standardizedFileURL.path ? nil : config
    }

    /// The hook's record of session `id` as it is on disk now.
    static func record(_ id: String, in records: URL) -> Session? {
        guard let data = try? Data(contentsOf: records.appending(path: "\(id).json")) else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    /// Whether session `id` is open somewhere; nil when nothing is known of it (no record) — never taken for closed.
    static func isOpen(_ id: String, records: URL, registries: [URL]? = nil, now: Date = .now,
                       isAlive: (Int32) -> Bool = OpenSessions.isAlive,
                       isCodexService: (Int32) -> Bool = { CodexDaemon.isService(pid: $0) },
                       codexHeld: (String) -> Bool = { CodexProcesses.anyoneHolds($0) }) -> Bool? {
        guard let session = record(id, in: records) else { return nil }
        if session.agent == .claudeCode,
           !holders(of: id, in: registries ?? Self.registries(for: session), isAlive: isAlive).isEmpty { return true }
        if session.state == .ended { return false }
        // Codex's background service outlives the windows: the thread is open while a process keeps its lock.
        if session.agent == .codex, let pid = session.claudePID, isAlive(pid), isCodexService(pid) { return codexHeld(id) }
        if let pid = session.claudePID { return isAlive(pid) }
        return now.timeIntervalSince(session.updatedAt) < SessionRules.staleAfter
    }

    /// Whether `pid` is `ancestor` or a process it started, at most 8 steps down.
    static func isDescendant(_ pid: Int32, of ancestor: Int32) -> Bool {
        var current = pid
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        for _ in 0..<8 {
            if current == ancestor { return true }
            var info = proc_bsdinfo()
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            current = Int32(info.pbi_ppid)
            if current <= 1 { return false }
        }
        return current == ancestor
    }
}
