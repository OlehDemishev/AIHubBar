import Foundation

/// A session's conversation, read from its agent's own file (docs/specs/SPEC-remote-sessions.md, stage 1): Claude
/// Code's JSONL at the hooks' `transcript_path`, Codex's `rollout-*.jsonl`. The lines are the wire's `session.log` lines
/// (AIHubBar-mobile protocol/README.md «Reading and working in a session»): numbered from 0 in the order they were
/// written, a text past `maxText` characters going on in the next lines marked `cont`, nothing cut.
enum SessionTranscript {
    enum Kind: String, Sendable, Equatable {
        /// The person's message.
        case user
        /// The agent's text (Markdown).
        case assistant
        /// A tool call: `tool` its name, the text its input in one line.
        case tool
        /// What a tool call gave.
        case result
        case error
        /// A compaction, a command the person ran in the session.
        case note
    }

    /// Where a message came from, when that is known.
    enum Via: String, Sendable {
        /// AI Hub Bar: into a session open elsewhere (`SessionInbox`, `CodexQueue`) or one it runs itself.
        case hub
        /// Typed in the Claude app, in Terminal.
        case app, terminal
        /// Another Claude session, on a `note`: never the person's words.
        case session
    }

    struct Line: Equatable, Sendable, Identifiable {
        var n: Int
        var kind: Kind
        var at: Date?
        var text: String
        var tool: String?
        /// Goes on from the line before: one text longer than `maxText`.
        var cont = false
        var via: Via?
        /// With `via` `hub` the device it was sent from, with `session` the other session's title.
        var name: String?
        /// On a result: the `n` of the tool call it belongs to.
        var of: Int?
        /// The agent's own id of a tool call (never on the wire).
        var call: String?
        /// What the step changed, file by file.
        var diffs: [StepDiff] = []
        var id: Int { n }
    }

    /// One part of a record, before it is numbered and split.
    struct Part: Equatable, Sendable {
        var kind: Kind
        var text: String
        var tool: String?
        var via: Via?
        var name: String?
        /// The agent's id of the tool call this is, or is the result of.
        var call: String?
        var diffs: [StepDiff] = []
    }

    /// The wire's limit for one line's text.
    static let maxText = 8000

    /// How many lines back a result's tool call is looked for.
    static let callReach = 2000

    /// Every line of a whole file's text (for tests and one-off reads; a live session uses `Reader`).
    static func lines(fromJSONL text: String) -> [Line] {
        var lines: [Line] = []
        for record in text.split(separator: "\n") { append(record: record, to: &lines) }
        return lines
    }

    static func append(record: Substring, to lines: inout [Line]) {
        var work = SessionWork()
        append(record: record, to: &lines, work: &work)
    }

    static func append(record: Substring, to lines: inout [Line], work: inout SessionWork) {
        guard record.first == "{",
              let object = (try? JSONSerialization.jsonObject(with: Data(record.utf8))) as? [String: Any] else { return }
        let at = ((object["timestamp"] ?? object["created_at"]) as? String).flatMap(date)
        work.take(object, at: at)
        for part in parts(object) {
            var chunks = chunked(part.text)
            if chunks.isEmpty { chunks = [""] }
            let isResult = part.kind == .result || part.kind == .error
            let of = isResult ? part.call.flatMap { call in lines.suffix(callReach).last { $0.call == call && $0.kind == .tool && !$0.cont }?.n } : nil
            for (index, chunk) in chunks.enumerated() {
                lines.append(Line(n: lines.count, kind: part.kind, at: at, text: chunk, tool: part.tool, cont: index > 0, via: part.via,
                                  name: part.name, of: index == 0 ? of : nil, call: isResult ? nil : part.call, diffs: index == 0 ? part.diffs : []))
            }
        }
    }

    /// The parts of one record: a Codex record has a `payload`, an Antigravity one a `step_index`, a Claude Code one
    /// a `message`.
    static func parts(_ record: [String: Any]) -> [Part] {
        if let payload = record["payload"] as? [String: Any] {
            return record["type"] as? String == "response_item" ? codexParts(payload) : []
        }
        if record["step_index"] != nil { return antigravityParts(record) }
        return claudeParts(record)
    }

    // MARK: Claude Code

    private static func claudeParts(_ record: [String: Any]) -> [Part] {
        // A subagent's own conversation and the text Claude Code adds for itself are not the person's conversation.
        if record["isSidechain"] as? Bool == true { return [] }
        if let attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "hook_stopped_continuation" {
            return [Part(kind: .note, text: String(localized: "Ответ остановлен"))]
        }
        // Except what came from elsewhere: Claude Code files it as another process's message, or as one read mid-answer.
        if let parts = elsewhere(record) { return parts }
        // Its summary of what it compacted is filed as the person's too.
        if record["isMeta"] as? Bool == true || record["isCompactSummary"] as? Bool == true { return [] }
        let message = record["message"] as? [String: Any]
        switch record["type"] as? String {
        case "user":
            var parts = said(message?["content"], via: typedIn(record))
            // Written beside the record's one result.
            if let result = parts.firstIndex(where: { $0.kind == .result || $0.kind == .error }) {
                parts[result].diffs = StepDiff.of(claude: record["toolUseResult"])
            }
            return parts
        case "assistant":
            return (message?["content"] as? [[String: Any]] ?? []).compactMap { block in
                switch block["type"] as? String {
                case "text":
                    let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? nil : Part(kind: .assistant, text: text)
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    return Part(kind: .tool, text: toolInput(block["input"] as? [String: Any] ?? [:]), tool: name, call: block["id"] as? String)
                default: return nil // thinking is not shown
                }
            }
        case "system":
            return record["subtype"] as? String == "compact_boundary" ? [Part(kind: .note, text: String(localized: "Контекст сжат"))] : []
        default:
            return []
        }
    }

    /// A `user` record's content: a text, or blocks of texts, pictures and tool results.
    private static func said(_ content: Any?, via: Via?) -> [Part] {
        func typed(_ text: String) -> Part? {
            guard var part = userText(text) else { return nil }
            if part.kind == .user { part.via = via }
            return part
        }
        if let text = content as? String { return typed(text).map { [$0] } ?? [] }
        return (content as? [[String: Any]] ?? []).compactMap { block in
            switch block["type"] as? String {
            case "text": return (block["text"] as? String).flatMap(typed)
            case "tool_result":
                return Part(kind: block["is_error"] as? Bool == true ? .error : .result, text: resultText(block["content"]),
                            call: block["tool_use_id"] as? String)
            case "image": return Part(kind: .user, text: String(localized: "[изображение]"), via: via)
            default: return nil
            }
        }
    }

    /// Where the person typed a message: each record names how its Claude Code was started. AI Hub Bar's own says
    /// neither (`SentMessages` knows those).
    private static func typedIn(_ record: [String: Any]) -> Via? {
        switch record["entrypoint"] as? String {
        case "claude-desktop": .app
        case "cli": .terminal
        default: nil
        }
    }

    /// A message with an `origin` of its own: AI Hub Bar's (`SessionInbox`), another Claude session's, a background
    /// command's end, or the person's own read mid-answer, which Claude Code files as a `queued_command` attachment.
    /// Nil — an ordinary record; empty — nothing to show.
    private static func elsewhere(_ record: [String: Any]) -> [Part]? {
        let holder: [String: Any], content: Any?
        switch record["type"] as? String {
        case "user":
            (holder, content) = (record, (record["message"] as? [String: Any])?["content"])
        case "attachment":
            guard let attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command" else { return nil }
            (holder, content) = (attachment, attachment["prompt"])
        default:
            return nil
        }
        let origin = holder["origin"] as? [String: Any]
        let queued = record["type"] as? String == "attachment"
        switch origin?["kind"] as? String {
        case "peer":
            return (content as? String).flatMap { peerMessage($0, origin: origin ?? [:]) }.map { [$0] } ?? []
        case "task-notification":
            return (content as? String).flatMap(taskNote).map { [$0] } ?? []
        case "human" where queued:
            return said(content, via: typedIn(record))
        default:
            // Texts Claude Code or the app put in by themselves.
            return queued ? [] : nil
        }
    }

    /// Another process's message. Idle, its text stands in Claude Code's words about it; mid-answer it is bare. AI Hub
    /// Bar's starts with its mark and is the person's own (`SentMessages` checks that it is ours); another session's is
    /// a note under that session's name; a subagent's report is the agent's own business.
    private static func peerMessage(_ content: String, origin: [String: Any]) -> Part? {
        var text = content
        let head = "Another Claude session sent a message:\n"
        if text.hasPrefix(head) {
            text.removeFirst(head.count)
            // From the end: the person's own words can be the same.
            if let tail = text.range(of: "\n\nThis came from another Claude session", options: .backwards) {
                text = String(text[..<tail.lowerBound])
            }
        }
        if text.hasPrefix(SessionInbox.prefix) {
            let rest = text.dropFirst(SessionInbox.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? nil : Part(kind: .user, text: rest, via: .hub)
        }
        if origin["senderTaskId"] != nil || text.hasPrefix("<agent-message") { return nil }
        if text.hasPrefix("<cross-session-message"), let open = text.firstIndex(of: ">") {
            text = String(text[text.index(after: open)...])
            if let end = text.range(of: "</cross-session-message>", options: .backwards) { text = String(text[..<end.lowerBound]) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (origin["name"] as? String).map { String($0.prefix(nameLimit)) }.flatMap { $0.isEmpty ? nil : $0 }
        return text.isEmpty ? nil : Part(kind: .note, text: text, via: .session, name: name)
    }

    /// The wire's limit for a device's name and a session's title beside a message.
    static let nameLimit = 64

    /// A background command or agent that ended, or a task started on schedule: what it says in one line.
    private static func taskNote(_ text: String) -> Part? {
        if text.hasPrefix("<scheduled-task") {
            let name = between(text, "name=\"", "\"") ?? ""
            return Part(kind: .note, text: [String(localized: "Задача по расписанию"), name].filter { !$0.isEmpty }.joined(separator: ": "))
        }
        guard let summary = between(text, "<summary>", "</summary>"), !summary.isEmpty else { return nil }
        return Part(kind: .note, text: summary)
    }

    /// The person's text, or what a slash command stands for; nil for text Claude Code or the Claude app adds.
    private static func userText(_ raw: String) -> Part? {
        let text = withoutAdded(raw)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("<command-name>") || (text.hasPrefix("<command-message>") && text.contains("<command-name>")) {
            let name = between(text, "<command-name>", "</command-name>") ?? ""
            let args = between(text, "<command-args>", "</command-args>") ?? ""
            return Part(kind: .note, text: [name, args].filter { !$0.isEmpty }.joined(separator: " "))
        }
        if text.hasPrefix("<local-command-stdout>") {
            let output = between(text, "<local-command-stdout>", "</local-command-stdout>") ?? ""
            return output.isEmpty ? nil : Part(kind: .result, text: output)
        }
        if text.hasPrefix("<local-command-caveat>") { return nil }
        if text == "[Request interrupted by user]" || text == "[Request interrupted by user for tool use]" {
            return Part(kind: .note, text: String(localized: "Ответ остановлен"))
        }
        return Part(kind: .user, text: text)
    }

    /// The person's words without what the Claude app puts in front of them, as the hook strips it (`APP_TEXT`).
    private static func withoutAdded(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = ["<command-", "<local-command-"]
        while text.hasPrefix("<"), !kept.contains(where: text.hasPrefix),
              let tag = text.prefixMatch(of: /<([a-z]+(?:[-_][a-z]+)+)(?:\s[^>]*)?>/)?.output.1 {
            guard let end = text.range(of: "</\(tag)>") else { return tag == "system-reminder" ? "" : text }
            text = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func resultText(_ content: Any?) -> String {
        if let text = content as? String { return text }
        let blocks = content as? [[String: Any]] ?? []
        return blocks.map { block in
            block["type"] as? String == "image" ? String(localized: "[изображение]") : (block["text"] as? String ?? "")
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A tool call's input in one line: the command, the path, the pattern — else its JSON.
    static func toolInput(_ input: [String: Any]) -> String {
        for key in ["command", "cmd", "file_path", "path", "pattern", "url", "query", "description"] {
            if let text = input[key] as? String, !text.isEmpty { return text }
            if let parts = input[key] as? [String], !parts.isEmpty { return shellLine(parts) }
        }
        guard !input.isEmpty, let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// `["bash", "-lc", "npm test"]` as `npm test`; other argument lists joined with spaces.
    private static func shellLine(_ parts: [String]) -> String {
        if parts.count == 3, ["-lc", "-c"].contains(parts[1]) { return parts[2] }
        return parts.joined(separator: " ")
    }

    // MARK: Codex

    private static func codexParts(_ payload: [String: Any]) -> [Part] {
        switch payload["type"] as? String {
        case "message":
            let content = payload["content"] as? [[String: Any]] ?? []
            // A picture stands between two texts of its own.
            let text = content.compactMap { $0["text"] as? String }.filter { !$0.hasPrefix("<image ") && $0 != "</image>" }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let pictures = content.count { $0["type"] as? String == "input_image" }
            let shown = Array(repeating: Part(kind: .user, text: String(localized: "[изображение]")), count: pictures)
            guard !text.isEmpty else { return payload["role"] as? String == "user" ? shown : [] }
            switch payload["role"] as? String {
            case "assistant": return [Part(kind: .assistant, text: between(text, "<proposed_plan>", "</proposed_plan>") ?? text)]
            case "user":
                // Codex puts its environment and the project's instructions in the conversation as the person's text.
                let added = ["<environment_context>", "<user_instructions>", "<permissions", "# AGENTS.md"]
                if added.contains(where: text.hasPrefix) { return [] }
                // Sent through `codex queue` into the open session (`CodexQueue`).
                if text.hasPrefix(SessionInbox.prefix) {
                    let rest = text.dropFirst(SessionInbox.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty { return [Part(kind: .user, text: rest, via: .hub)] }
                }
                return [Part(kind: .user, text: text)] + shown
            default: return [] // developer: Codex's own instructions
            }
        case "function_call", "local_shell_call":
            let name = payload["name"] as? String ?? "shell"
            let arguments = (payload["arguments"] as? String).flatMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            } ?? (payload["action"] as? [String: Any]) ?? [:]
            return [Part(kind: .tool, text: toolInput(arguments), tool: name, call: payload["call_id"] as? String)]
        case "custom_tool_call":
            let input = payload["input"] as? String ?? ""
            if payload["name"] as? String == "exec", let step = CodexScript.read(input) {
                return [Part(kind: .tool, text: step.text, tool: step.tool, call: payload["call_id"] as? String, diffs: step.diffs)]
            }
            // apply_patch's input is the whole patch: its first file line says what it is about.
            let line = input.split(separator: "\n").first { $0.hasPrefix("*** ") && !$0.hasPrefix("*** Begin") }
            return [Part(kind: .tool, text: line.map(String.init) ?? input, tool: payload["name"] as? String ?? "tool",
                         call: payload["call_id"] as? String, diffs: StepDiff.of(patch: input))]
        case "function_call_output", "custom_tool_call_output":
            // A string (sometimes JSON with `output` inside), an object with `output`, or since 0.17x a list of text parts.
            let output = payload["output"]
            let parts = (output as? [[String: Any]])?.compactMap { $0["text"] as? String }
            let text = (output as? String).map(codexOutput) ?? ((output as? [String: Any])?["output"] as? String)
                ?? parts.map { CodexScript.output($0).joined().trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            return [Part(kind: .result, text: text, call: payload["call_id"] as? String)]
        default:
            return [] // reasoning is not shown
        }
    }

    /// A tool's output, which Codex sometimes wraps as `{"output": …, "metadata": …}` in a string.
    private static func codexOutput(_ text: String) -> String {
        guard text.hasPrefix("{"), let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let output = object["output"] as? String else { return text }
        return output
    }

    // MARK: Antigravity (`brain/<id>/.system_generated/logs/transcript_full.jsonl`, agy 1.6.4)

    private static func antigravityParts(_ record: [String: Any]) -> [Part] {
        let content = (record["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch record["type"] as? String {
        case "USER_INPUT":
            // Around the person's text agy writes the time and what was changed in its settings.
            var text = between(content, "<USER_REQUEST>", "</USER_REQUEST>") ?? content
            // Its planning mode puts this before what was written.
            if text.hasPrefix("/plan ") { text = String(text.dropFirst(6)) }
            let pictures = content.firstMatch(of: /The user has uploaded (\d+) image/).flatMap { Int($0.output.1) } ?? 0
            return (text.isEmpty ? [] : [Part(kind: .user, text: text)])
                + Array(repeating: Part(kind: .user, text: String(localized: "[изображение]")), count: min(pictures, 20))
        case "PLANNER_RESPONSE":
            // Its thinking is not shown.
            var parts = content.isEmpty ? [] : [Part(kind: .assistant, text: content)]
            for call in record["tool_calls"] as? [[String: Any]] ?? [] {
                let name = call["name"] as? String ?? "tool"
                let args = call["args"] as? [String: Any] ?? [:]
                parts.append(Part(kind: .tool, text: antigravityInput(args), tool: name, diffs: StepDiff.of(antigravity: name, args)))
            }
            return parts
        case "GENERIC":
            // Every result starts with when it ran.
            let text = content.split(separator: "\n", omittingEmptySubsequences: false)
                .drop { $0.hasPrefix("Created At: ") || $0.hasPrefix("Completed At: ") }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            let failed = ["ERROR", "CANCELED"].contains(record["status"] as? String ?? "")
            return [Part(kind: failed ? .error : .result, text: text)]
        default:
            return [] // messages agy writes to itself
        }
    }

    /// agy's tools name their inputs with capitals: the command, the file, else what `toolInput` makes of the rest.
    private static func antigravityInput(_ args: [String: Any]) -> String {
        for key in ["CommandLine", "Path", "TargetFile", "AbsolutePath", "DirectoryPath", "Query", "Url"] {
            if let text = args[key] as? String, !text.isEmpty { return text }
        }
        return toolInput(args.filter { $0.key != "toolSummary" })
    }

    // MARK: Helpers

    static func chunked(_ text: String) -> [String] {
        guard text.count > maxText else { return text.isEmpty ? [] : [text] }
        var chunks: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            chunks.append(String(rest.prefix(maxText)))
            rest = rest.dropFirst(maxText)
        }
        return chunks
    }

    private static func between(_ text: String, _ start: String, _ end: String) -> String? {
        guard let from = text.range(of: start), let to = text.range(of: end, range: from.upperBound..<text.endIndex) else { return nil }
        return text[from.upperBound..<to.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: Date.ISO8601FormatStyle()))
    }

    // MARK: Reading a live file

    /// Reads a transcript as it grows: only the bytes added since the last read are parsed, so a long session costs
    /// one read of its new part. A file that got shorter (rewritten) is read again from the start.
    struct Reader: Sendable {
        let url: URL
        private(set) var lines: [Line] = []
        /// Its subagents and background commands.
        private(set) var work = SessionWork()
        /// Where the whole lines read so far end; a half-written last one is read again once it is finished.
        private var offset: UInt64 = 0
        /// The file's size when it was last read, a half-written last line included.
        private var seen: UInt64 = 0
        /// How far the file was read, in bytes: the conversation's `log_rev` (it grows when the file does).
        var rev: Int64 { Int64(seen) }

        init(url: URL) { self.url = url }

        /// Reads what was added; true when there are new lines. The file goes through memory in pieces, and only the
        /// texts of its lines stay: a journal of hundreds of megabytes has a few megabytes of them.
        @discardableResult mutating func read() -> Bool {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.close()
            if size < seen {
                lines = []
                work = SessionWork()
                offset = 0
                seen = 0
            }
            guard size > seen else { return false }
            var lines = self.lines
            self.lines = [] // so that adding to it doesn't copy it
            var work = self.work
            let before = lines.count
            let end = WholeLines.read(url, from: offset) { whole in
                var start = whole.startIndex
                while let newline = whole[start...].firstIndex(of: 0x0A) {
                    SessionTranscript.append(record: Substring(String(decoding: whole[start..<newline], as: UTF8.self)), to: &lines, work: &work)
                    start = newline + 1
                }
            }
            self.lines = lines
            self.work = work
            guard let end else { return false }
            offset = end
            seen = max(size, end) // it may have grown while it was read
            return lines.count != before
        }
    }

    /// A text the way it is read: one written text, its `cont` lines put back together.
    struct Entry: Identifiable, Equatable, Sendable {
        /// The number of its first line.
        var id: Int
        var kind: Kind
        var at: Date?
        var text: String
        var tool: String?
        var via: Via?
        var name: String?
        /// On a result: the id of its tool call's entry.
        var of: Int?
        var diffs: [StepDiff] = []
    }

    static func entries(_ lines: some Sequence<Line>) -> [Entry] {
        var entries: [Entry] = []
        for line in lines {
            if line.cont, !entries.isEmpty, entries[entries.count - 1].kind == line.kind {
                entries[entries.count - 1].text += line.text
            } else {
                entries.append(Entry(id: line.n, kind: line.kind, at: line.at, text: line.text, tool: line.tool, via: line.via,
                                     name: line.name, of: line.of, diffs: line.diffs))
            }
        }
        return entries
    }

    /// The transcript file a local session's row names — a Claude Code or Codex session's hooks, or AI Hub Bar for
    /// Antigravity: a readable regular `.jsonl` file, else nil. Only this path is ever read for a session — never one from elsewhere (nor one from the wire).
    static func file(of session: Session) -> URL? {
        found(session)?.url
    }

    /// The session's `log_rev`: its transcript's size, which grows as the conversation does; nil when it has none.
    static func logRev(of session: Session) -> Int64? {
        found(session)?.size
    }

    private static func found(_ session: Session) -> (url: URL, size: Int64)? {
        guard session.machine == nil, [.claudeCode, .codex, .antigravity].contains(session.agent), let path = session.transcriptPath,
              path.hasPrefix("/"), path.hasSuffix(".jsonl") else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else {
            return nil
        }
        return (url, Int64(values.fileSize ?? 0))
    }
}

/// The transcripts being looked at, each read once and then only as it grows: the inspector and the conversation sheet
/// share a reader, and the file is read off the main thread.
actor SessionTranscriptCache {
    static let shared = SessionTranscriptCache()
    private var readers: [URL: SessionTranscript.Reader] = [:]
    private var used: [URL: Date] = [:]
    /// Files kept read at once; the one looked at longest ago goes first.
    private let keep = 8

    /// The file's texts, or nil when it has no lines past the `known` ones counted last time. `sent` names AI Hub Bar's
    /// own messages.
    func entries(of url: URL, known: Int, session: String, sent: SentMessages.Known) -> (count: Int, entries: [SessionTranscript.Entry])? {
        let reader = read(url)
        guard reader.lines.count != known else { return nil }
        return (reader.lines.count, SessionTranscript.entries(sent.marked(reader.lines, session: session)))
    }

    /// The file's lines as they are now, and how far it was read (`log_rev`).
    func lines(of url: URL) -> (lines: [SessionTranscript.Line], rev: Int64) {
        let reader = read(url)
        return (reader.lines, reader.rev)
    }

    /// What the session of the file runs beside its conversation.
    func work(of url: URL) -> SessionWork { read(url).work }

    private func read(_ url: URL) -> SessionTranscript.Reader {
        var reader = readers[url] ?? SessionTranscript.Reader(url: url)
        reader.read()
        readers[url] = reader
        used[url] = Date()
        if readers.count > keep, let oldest = used.min(by: { $0.value < $1.value })?.key {
            readers[oldest] = nil
            used[oldest] = nil
        }
        return reader
    }
}
