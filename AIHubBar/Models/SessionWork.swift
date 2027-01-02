import Foundation

/// What one step changed in one file: shown under the step (docs/specs/SPEC-session-window.md, stage 6).
struct StepDiff: Equatable, Sendable {
    var path: String
    var added: Int
    var removed: Int
    /// The hunks as a unified diff writes them, without the file's header.
    var text: String
    /// The text is only the beginning.
    var cut = false

    static let maxFiles = 10
    static let maxText = 20_000

    init(path: String, added: Int, removed: Int, text: String, cut: Bool = false) {
        (self.path, self.added, self.removed, self.text, self.cut) = (path, added, removed, text, cut)
    }

    /// From a diff's lines: counted whole, kept up to the limit.
    init(path: String, lines: [String]) {
        added = lines.count { $0.hasPrefix("+") }
        removed = lines.count { $0.hasPrefix("-") }
        self.path = path
        text = ""
        (text, cut) = Self.head(lines, limit: Self.maxText)
    }

    /// Whole lines within a limit; only a first line longer than it is broken.
    static func head(_ lines: [String], limit: Int) -> (text: String, cut: Bool) {
        var kept: [String] = [], size = 0
        for line in lines {
            let length = line.unicodeScalars.count + (kept.isEmpty ? 0 : 1)
            guard size + length <= limit else {
                if kept.isEmpty { kept = [String(String.UnicodeScalarView(line.unicodeScalars.prefix(limit)))] }
                return (kept.joined(separator: "\n"), true)
            }
            kept.append(line)
            size += length
        }
        return (kept.joined(separator: "\n"), false)
    }

    /// What Claude Code writes down beside a tool's result: an edit's patch, a new file, or the files a command changed.
    static func of(claude result: Any?) -> [StepDiff] {
        guard let result = result as? [String: Any] else { return [] }
        if let shell = result["bashEditDiff"] as? [String: Any] {
            return (shell["files"] as? [[String: Any]] ?? []).prefix(maxFiles).compactMap { file in
                (file["filePath"] as? String).flatMap { path in hunks(file["hunks"]).map { StepDiff(path: path, lines: $0) } }
            }
        }
        guard let path = result["filePath"] as? String else { return [] }
        if let lines = hunks(result["structuredPatch"]) { return [StepDiff(path: path, lines: lines)] }
        guard result["type"] as? String == "create", let content = result["content"] as? String, !content.isEmpty else { return [] }
        return [StepDiff(path: path, lines: added(content))]
    }

    private static func added(_ content: String) -> [String] {
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map { "+" + $0 }
        if lines.last == "+" { lines.removeLast() }
        return lines
    }

    private static func hunks(_ value: Any?) -> [String]? {
        guard let hunks = value as? [[String: Any]], !hunks.isEmpty else { return nil }
        return hunks.flatMap { hunk -> [String] in
            func number(_ key: String) -> Int { (hunk[key] as? NSNumber)?.intValue ?? 0 }
            return ["@@ -\(number("oldStart")),\(number("oldLines")) +\(number("newStart")),\(number("newLines")) @@"]
                + (hunk["lines"] as? [String] ?? []).filter { !$0.hasPrefix("\\") }
        }
    }

    /// Codex's `apply_patch`: its input is the whole patch.
    static func of(patch: String) -> [StepDiff] {
        guard patch.contains("*** Begin Patch") else { return [] }
        var files: [(path: String, lines: [String])] = []
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let head = ["*** Update File: ", "*** Add File: ", "*** Delete File: "].first(where: line.hasPrefix) {
                files.append((String(line.dropFirst(head.count)), []))
            } else if !line.hasPrefix("***"), !files.isEmpty, let first = line.first, "+- @".contains(first) {
                files[files.count - 1].lines.append(line)
            }
        }
        return files.prefix(maxFiles).filter { !$0.lines.isEmpty }.map { StepDiff(path: $0.path, lines: $0.lines) }
    }

    /// Antigravity's `write_file` and `edit_file`: the call says the text whole, or what becomes what.
    static func of(antigravity tool: String, _ args: [String: Any]) -> [StepDiff] {
        guard let path = args["Path"] as? String else { return [] }
        switch tool {
        case "write_file":
            guard let content = args["Content"] as? String, !content.isEmpty else { return [] }
            return [StepDiff(path: path, lines: added(content))]
        case "edit_file":
            let lines = (args["Edits"] as? [[String: Any]] ?? [args]).flatMap { edit in
                replaced(edit["Target"] as? String ?? "", with: edit["Replacement"] as? String ?? "")
            }
            return lines.isEmpty ? [] : [StepDiff(path: path, lines: lines)]
        default: return []
        }
    }

    /// The lines of a replaced piece; those both begin or end with are only around it.
    static func replaced(_ old: String, with new: String) -> [String] {
        guard old != new else { return [] }
        let old = added(old).map { String($0.dropFirst()) }, new = added(new).map { String($0.dropFirst()) }
        let same = zip(old, new).prefix { $0 == $1 }.count
        let left = min(old.count, new.count) - same
        let end = zip(old.reversed(), new.reversed()).prefix(left).prefix { $0 == $1 }.count
        return ["@@"] + old.prefix(same).map { " " + $0 } + old[same..<(old.count - end)].map { "-" + $0 }
            + new[same..<(new.count - end)].map { "+" + $0 } + old.suffix(end).map { " " + $0 }
    }
}

/// What a session runs beside its conversation — subagents and background commands — and, for Codex and Antigravity, its
/// task list, as the transcript tells (docs/specs/SPEC-session-window.md, stage 6).
struct SessionWork: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        enum Kind: String, Sendable { case agent, command }
        /// Claude Code's id of the task; of an agent the answer waits for — its tool call's.
        let id: String
        var kind: Kind
        var title: String
        var since: Date?
        /// Claude Code takes `stop_task` for it: not for an agent the answer waits for.
        var stoppable = true
    }

    private(set) var items: [Item] = []
    /// The task list as it stands. Claude Code's comes with its row, through the hook.
    private(set) var todos: [SessionTodo] = []
    /// What the calls say they do, until their results come.
    private var calls: [String: (kind: Item.Kind, title: String)] = [:]
    /// Antigravity's calls in order: its results name none.
    private var unnamed: [(kind: Item.Kind, title: String)?] = []

    static func == (a: SessionWork, b: SessionWork) -> Bool { a.items == b.items && a.todos == b.todos }

    /// What is running: started by this process of Claude Code, when its start is known — the old one's went with it.
    func running(since start: Date?) -> [Item] {
        guard let start else { return items }
        return items.filter { $0.since.map { $0 >= start } ?? true }
    }

    mutating func take(_ record: [String: Any], at: Date?) {
        if record["isSidechain"] as? Bool == true { return }
        if let payload = record["payload"] as? [String: Any] { return takeCodex(payload) }
        if record["step_index"] != nil { return takeAntigravity(record, at: at) }
        switch record["type"] as? String {
        case "assistant":
            for block in content(record) where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                let input = block["input"] as? [String: Any] ?? [:]
                let kind: Item.Kind
                switch name {
                case "Agent", "Task": kind = .agent
                case "Bash": kind = .command
                default: continue
                }
                let title = [input["description"], input["command"], input["subagent_type"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? name
                calls[id] = (kind, String(title.prefix(200)))
                if kind == .agent { add(Item(id: id, kind: .agent, title: String(title.prefix(200)), since: at, stoppable: false)) }
            }
        case "user":
            let results = content(record).filter { $0["type"] as? String == "tool_result" }.compactMap { $0["tool_use_id"] as? String }
            let result = record["toolUseResult"] as? [String: Any]
            for id in results {
                let call = calls.removeValue(forKey: id)
                items.removeAll { $0.id == id }
                if let task = result?["backgroundTaskId"] as? String {
                    add(Item(id: task, kind: .command, title: call?.title ?? task, since: at))
                } else if result?["status"] as? String == "async_launched", let agent = result?["agentId"] as? String {
                    add(Item(id: agent, kind: .agent, title: call?.title ?? (result?["description"] as? String).map { String($0.prefix(200)) } ?? agent, since: at))
                }
            }
            if let stopped = result?["task_id"] as? String, (result?["message"] as? String)?.hasPrefix("Successfully stopped") == true {
                items.removeAll { $0.id == stopped }
            }
            if let text = (record["message"] as? [String: Any])?["content"] as? String { ended(text) }
        case "queue-operation":
            // Written the moment one ends, before the agent reads it.
            if let text = record["content"] as? String { ended(text) }
        case "attachment":
            if let text = (record["attachment"] as? [String: Any])?["prompt"] as? String { ended(text) }
        default: break
        }
    }

    // MARK: Codex

    private mutating func takeCodex(_ payload: [String: Any]) {
        guard payload["type"] as? String == "function_call", payload["name"] as? String == "update_plan",
              let text = payload["arguments"] as? String,
              let input = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let plan = input["plan"] as? [[String: Any]] else { return }
        todos = Self.todos(plan, text: "step")
    }

    private static func todos(_ list: [[String: Any]], text key: String) -> [SessionTodo] {
        list.compactMap { item in
            guard let text = item[key] as? String, !text.isEmpty else { return nil }
            let status: SessionTodo.Status = switch item["status"] as? String {
            case "completed", "done": .completed
            case "in_progress": .inProgress
            default: .pending
            }
            return SessionTodo(content: text, status: status)
        }
    }

    // MARK: Antigravity

    private mutating func takeAntigravity(_ record: [String: Any], at: Date?) {
        let content = record["content"] as? String ?? ""
        switch record["type"] as? String {
        case "USER_INPUT": unnamed = []
        case "PLANNER_RESPONSE":
            for call in record["tool_calls"] as? [[String: Any]] ?? [] {
                let input = call["args"] as? [String: Any] ?? [:]
                let title = [input["toolSummary"], input["Role"], input["CommandLine"], input["Prompt"]].compactMap { $0 as? String }.first { !$0.isEmpty }
                switch call["name"] as? String {
                case "run_command": unnamed.append((.command, String((title ?? "run_command").prefix(200))))
                case "invoke_subagent": unnamed.append((.agent, String((title ?? "subagent").prefix(200))))
                case "update_steps":
                    unnamed.append(nil)
                    if let steps = input["steps"] as? [[String: Any]] { todos = Self.todos(steps, text: "title") }
                default: unnamed.append(nil)
                }
            }
        case "GENERIC":
            let call = unnamed.isEmpty ? nil : unnamed.removeFirst()
            if let task = content.firstMatch(of: /Tool is running as a background task with task id: (\S+)/)?.output.1 {
                add(Item(id: String(task), kind: .command, title: call?.title ?? String(task), since: at, stoppable: false))
            } else if call?.kind == .agent, let agent = content.firstMatch(of: /"conversationId":\s*"([^"]+)"/)?.output.1 {
                add(Item(id: String(agent), kind: .agent, title: call?.title ?? String(agent), since: at, stoppable: false))
            } else if let task = content.firstMatch(of: /(?:^|\n)Task:? "?([^"\s]+)"?(?: cancelled|\nStatus: DONE)/)?.output.1 {
                items.removeAll { $0.id == task }
            }
        case "SYSTEM_MESSAGE":
            if content.contains("background tasks have been stopped") { items = [] }
            if let task = content.firstMatch(of: /content=Task id "([^"]+)" (?:finished|was cancell?ed)/)?.output.1 { items.removeAll { $0.id == task } }
            // A subagent's message is its report.
            if let sender = content.firstMatch(of: /\ssender=(\S+)/)?.output.1 { items.removeAll { $0.kind == .agent && $0.id == sender } }
        default: break
        }
    }

    private func content(_ record: [String: Any]) -> [[String: Any]] {
        (record["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    private mutating func add(_ item: Item) {
        items.removeAll { $0.id == item.id }
        items.append(item)
    }

    /// A notice about a task ends it only when it says how it ended: one from a command still watched has no status.
    private mutating func ended(_ text: String) {
        guard text.hasPrefix("<task-notification>"), let id = text.firstMatch(of: /<task-id>([^<]+)<\/task-id>/)?.output.1,
              text.contains("<status>") else { return }
        items.removeAll { $0.id == id }
    }

    /// When a process started: what an earlier one left running is gone.
    static func started(_ pid: Int32?) -> Date? {
        guard let pid, pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }
}
