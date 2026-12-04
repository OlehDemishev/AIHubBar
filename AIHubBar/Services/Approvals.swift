import Darwin
import Foundation

/// A permission Claude Code asked for, waiting for «Разрешить» / «Отклонить» from a notification or the panel.
/// The hook writes `approvals/<id>.request.json` and waits a few minutes for `<id>.decision`; Claude's own dialog is
/// on screen at the same time (checked live, 2026-10-30), so whichever answer comes first applies.
struct ApprovalRequest: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var sessionID: String
    var project: String?
    var tool: String
    /// The command, file or URL the tool wants, cut to 200 characters.
    var summary: String
    /// Seconds since 1970, as the hook writes them.
    var created: Double
    /// The waiting hook: once it is gone (Claude cancelled it), nobody would read an answer.
    var pid: Int32?
    /// The hook's `--agent`: `claude` (also when missing, from an older hook) or `codex`.
    var agent: String?
    /// The other computer that asks (`RemoteMachine`); nil on this Mac. Not in the hook's file.
    var machineID: String?

    enum CodingKeys: String, CodingKey { case id, sessionID = "session_id", project, tool, summary, created, pid, agent }

    /// «Codex просит разрешение»; Claude keeps its own, older wording.
    var asksTitle: String {
        agent == "codex" ? String(localized: "\(HubLimit.Source.codex.shortTitle) просит разрешение") : String(localized: "Claude просит разрешение")
    }

    var text: String { summary.isEmpty ? tool : "\(tool): \(summary)" }

    /// The hook's limit for `summary` (`PROMPT_LIMIT`).
    static let summaryLimit = 200
    /// Stands at the end of a summary the hook cut: «Разрешить» answers the whole command, so the person must see that
    /// there is more of it than shown (the agent's own dialog has all of it).
    static let cutMark = " […]"

    /// A summary as it may be shown: no invisible or direction-changing characters (they could make a command read
    /// as another one), and the cut marked.
    static func shown(_ summary: String) -> String {
        let visible = String(String.UnicodeScalarView(summary.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
        }))
        guard summary.unicodeScalars.count >= summaryLimit, !visible.hasSuffix(cutMark) else { return visible }
        return visible + cutMark
    }
}

extension ApprovalRequest {
    /// Read from the hook's file: the summary comes from the agent.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), sessionID: try c.decode(String.self, forKey: .sessionID),
                  project: try c.decodeIfPresent(String.self, forKey: .project), tool: try c.decode(String.self, forKey: .tool),
                  summary: Self.shown(try c.decode(String.self, forKey: .summary)), created: try c.decode(Double.self, forKey: .created),
                  pid: try c.decodeIfPresent(Int32.self, forKey: .pid), agent: try c.decodeIfPresent(String.self, forKey: .agent))
    }
}

/// The files shared with the hook. The hook only waits while AI Hub Bar keeps `alive` fresh (it is touched on every
/// session tick), so with AI Hub Bar closed or the option off Claude asks as usual.
enum ApprovalFiles {
    static let directory = SessionFiles.supportDirectory.appending(path: "approvals", directoryHint: .isDirectory)
    /// How long the hook waits for an answer; its settings.json timeout is a little longer.
    static let waitSeconds = 290

    nonisolated static func requests(in directory: URL = directory, now: Date = .now) -> [ApprovalRequest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(".request.json") }
            .compactMap { try? JSONDecoder().decode(ApprovalRequest.self, from: Data(contentsOf: $0)) }
            .filter { now.timeIntervalSince1970 - $0.created < Double(waitSeconds) && $0.pid.map(isRunning) != false }
            .sorted { $0.created < $1.created }
    }

    /// The newest open request of each session.
    nonisolated static func bySession(_ requests: [ApprovalRequest]) -> [String: ApprovalRequest] {
        Dictionary(requests.map { ($0.sessionID, $0) }) { older, newer in newer.created >= older.created ? newer : older }
    }

    nonisolated static func isRunning(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    nonisolated static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Writes the answer the hook waits for; false when it could not be written — then the request stays open, so
    /// the person can answer again or in Claude itself (SPEC-refactor §2.5).
    @discardableResult
    nonisolated static func decide(_ id: String, allow: Bool, in directory: URL = directory) -> Bool {
        guard isValidID(id) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data((allow ? "allow" : "deny").utf8).write(to: directory.appending(path: "\(id).decision"), options: .atomic)
            return true
        } catch {
            AppLog.error("Permission answer not written: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Requests a hosted session asks (`HostedSessions`): written as the hook writes its own

    nonisolated static func open(_ request: ApprovalRequest, in directory: URL = directory) throws {
        guard isValidID(request.id) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(request).write(to: directory.appending(path: "\(request.id).request.json"), options: .atomic)
    }

    /// The answer given to a request: true allow, false deny, nil none yet.
    nonisolated static func decision(_ id: String, in directory: URL = directory) -> Bool? {
        guard isValidID(id), let data = try? Data(contentsOf: directory.appending(path: "\(id).decision")) else { return nil }
        switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "allow": return true
        case "deny": return false
        default: return nil
        }
    }

    nonisolated static func close(_ id: String, in directory: URL = directory) {
        guard isValidID(id) else { return }
        for suffix in [".request.json", ".decision"] {
            try? FileManager.default.removeItem(at: directory.appending(path: id + suffix))
        }
    }

    nonisolated static func touchAlive(in directory: URL = directory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("\(Date.now.timeIntervalSince1970)".utf8).write(to: directory.appending(path: "alive"), options: .atomic)
    }

    nonisolated static func stopAlive(in directory: URL = directory) {
        try? FileManager.default.removeItem(at: directory.appending(path: "alive"))
    }
}
