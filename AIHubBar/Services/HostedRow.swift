import Darwin
import Foundation

/// The row (`sessions/<id>.json`) of a Codex session AI Hub Bar runs itself, written here as the hook writes a
/// terminal session's (`HookScript`, format 7: the same keys, the same `.lock`): `codex app-server` runs with its hooks
/// off (`CodexAppServer`), so nothing else writes it. The panel, the main window, the phone and other computers read it
/// as any session's.
struct HostedRow {
    var directory: URL
    let id: String

    /// The hook's `PROMPT_LIMIT`.
    static let promptLimit = 200

    enum Change {
        /// The thread is there and waits for a message (`SessionStart`).
        case started(folder: String, project: String, transcript: String?, pid: Int32)
        /// A message went in (`UserPromptSubmit`).
        case prompt(String)
        /// Waits for «Разрешить» or an answer (`PermissionRequest`); `nil` — that wait ended.
        case waiting(tool: String?)
        /// What it does now (`PostToolUse`).
        case action(tool: String, target: String)
        /// The answer ended (`Stop`); a failed one says so.
        case turnEnded(failed: Bool)
        case ended
    }

    func apply(_ change: Change, now: Date = .now) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = open(directory.appending(path: ".lock").path, O_WRONLY | O_CREAT, 0o644)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer {
            if lock >= 0 {
                flock(lock, LOCK_UN)
                close(lock)
            }
        }
        let url = directory.appending(path: "\(id).json")
        var record = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let stamp = Self.stamp(now)
        record["version"] = 1
        record["session_id"] = id
        record["updated_at"] = stamp
        if record["started_at"] == nil { record["started_at"] = stamp }
        record["agent"] = AgentKind.codex.rawValue
        record["entrypoint"] = "aihubbar"
        Self.apply(change, to: &record, stamp: stamp)
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func apply(_ change: Change, to record: inout [String: Any], stamp: String) {
        let tool = ["last_tool", "last_target", "last_tool_at"]
        switch change {
        case let .started(folder, project, transcript, pid):
            record["cwd"] = folder
            record["project"] = project
            record["project_path"] = folder
            if let transcript { record["transcript_path"] = transcript }
            record["claude_pid"] = Int(pid)
            if record["state"] == nil || record["state"] as? String == "ended" { record["state"] = "done" }
            record.removeValue(forKey: "message")
            record.removeValue(forKey: "end_reason")
            record["event"] = "SessionStart"
        case .prompt(let text):
            record["state"] = "running"
            record.removeValue(forKey: "message")
            record["prompt_at"] = stamp
            let prompt = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(promptLimit))
            if !prompt.isEmpty {
                record["last_prompt"] = prompt
                if record["first_prompt"] == nil { record["first_prompt"] = prompt }
            }
            record["event"] = "UserPromptSubmit"
        case .waiting(let asked):
            if let asked {
                record["state"] = "waiting"
                // The hook's wording: the app shows it in its language (`Session.localizedMessage`).
                record["message"] = "Нужно разрешение: " + asked
                record["event"] = "PermissionRequest"
            } else {
                record["state"] = "running"
                record.removeValue(forKey: "message")
            }
        case let .action(name, target):
            record["state"] = "running"
            record.removeValue(forKey: "message")
            record["last_tool"] = name
            record["last_target"] = target
            record["last_tool_at"] = stamp
            record["event"] = "PostToolUse"
        case .turnEnded(let failed):
            record["state"] = "done"
            if failed { record["message"] = "Ответ прерван ошибкой API" } else { record.removeValue(forKey: "message") }
            for key in tool { record.removeValue(forKey: key) }
            record["event"] = "Stop"
        case .ended:
            record["state"] = "ended"
            record["end_reason"] = "aihubbar"
            record.removeValue(forKey: "message")
            for key in tool { record.removeValue(forKey: key) }
            record["event"] = "SessionEnd"
        }
    }

    /// The hook's `now()`: local time with its offset, to the second.
    static func stamp(_ date: Date) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        format.timeZone = .current
        return format.string(from: date)
    }
}
