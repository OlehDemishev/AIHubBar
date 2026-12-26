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

    /// Who put a person's message in, when not the person at the session.
    enum Via: String, Sendable {
        /// AI Hub Bar, into a session open elsewhere (`SessionInbox`, `CodexQueue`).
        case hub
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
        var id: Int { n }
    }

    /// One part of a record, before it is numbered and split.
    struct Part: Equatable, Sendable {
        var kind: Kind
        var text: String
        var tool: String?
        var via: Via?
    }

    /// The wire's limit for one line's text.
    static let maxText = 8000

    /// Every line of a whole file's text (for tests and one-off reads; a live session uses `Reader`).
    static func lines(fromJSONL text: String) -> [Line] {
        var lines: [Line] = []
        for record in text.split(separator: "\n") { append(record: record, to: &lines) }
        return lines
    }

    static func append(record: Substring, to lines: inout [Line]) {
        guard record.first == "{",
              let object = (try? JSONSerialization.jsonObject(with: Data(record.utf8))) as? [String: Any] else { return }
        let at = ((object["timestamp"] ?? object["created_at"]) as? String).flatMap(date)
        for part in parts(object) {
            var chunks = chunked(part.text)
            if chunks.isEmpty { chunks = [""] }
            for (index, chunk) in chunks.enumerated() {
                lines.append(Line(n: lines.count, kind: part.kind, at: at, text: chunk, tool: part.tool, cont: index > 0, via: part.via))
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
        // Except what AI Hub Bar sent in: Claude Code files it as another process's message.
        if let part = hubMessage(record) { return [part] }
        if record["isMeta"] as? Bool == true { return [] }
        let message = record["message"] as? [String: Any]
        switch record["type"] as? String {
        case "user":
            if let text = message?["content"] as? String { return userText(text).map { [$0] } ?? [] }
            return (message?["content"] as? [[String: Any]] ?? []).compactMap { block in
                switch block["type"] as? String {
                case "text": return (block["text"] as? String).flatMap(userText)
                case "tool_result":
                    let text = resultText(block["content"])
                    return Part(kind: block["is_error"] as? Bool == true ? .error : .result, text: text)
                case "image": return Part(kind: .user, text: String(localized: "[изображение]"))
                default: return nil
                }
            }
        case "assistant":
            return (message?["content"] as? [[String: Any]] ?? []).compactMap { block in
                switch block["type"] as? String {
                case "text":
                    let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? nil : Part(kind: .assistant, text: text)
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    return Part(kind: .tool, text: toolInput(block["input"] as? [String: Any] ?? [:]), tool: name)
                default: return nil // thinking is not shown
                }
            }
        case "system":
            return record["subtype"] as? String == "compact_boundary" ? [Part(kind: .note, text: String(localized: "Контекст сжат"))] : []
        default:
            return []
        }
    }

    /// A message AI Hub Bar sent into the open session (`SessionInbox`): read while idle it is a `user` record with the
    /// text wrapped in Claude Code's words about it; read mid-answer, a `queued_command` attachment with the bare text.
    /// Another process's messages stay hidden.
    private static func hubMessage(_ record: [String: Any]) -> Part? {
        func isPeer(_ holder: [String: Any]) -> Bool { (holder["origin"] as? [String: Any])?["kind"] as? String == "peer" }
        var text: String
        switch record["type"] as? String {
        case "user":
            guard isPeer(record), let content = (record["message"] as? [String: Any])?["content"] as? String else { return nil }
            text = content
            let head = "Another Claude session sent a message:\n"
            if text.hasPrefix(head) {
                text.removeFirst(head.count)
                // From the end: the person's own words can be the same.
                if let tail = text.range(of: "\n\nThis came from another Claude session", options: .backwards) {
                    text = String(text[..<tail.lowerBound])
                }
            }
        case "attachment":
            guard let attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command",
                  isPeer(attachment), let prompt = attachment["prompt"] as? String else { return nil }
            text = prompt
        default:
            return nil
        }
        guard text.hasPrefix(SessionInbox.prefix) else { return nil }
        let rest = text.dropFirst(SessionInbox.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : Part(kind: .user, text: rest, via: .hub)
    }

    /// The person's text, or what a slash command stands for; nil for text Claude Code adds around commands.
    private static func userText(_ raw: String) -> Part? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("<command-name>") {
            let name = between(text, "<command-name>", "</command-name>") ?? ""
            let args = between(text, "<command-args>", "</command-args>") ?? ""
            return Part(kind: .note, text: [name, args].filter { !$0.isEmpty }.joined(separator: " "))
        }
        if text.hasPrefix("<local-command-stdout>") {
            let output = between(text, "<local-command-stdout>", "</local-command-stdout>") ?? ""
            return output.isEmpty ? nil : Part(kind: .result, text: output)
        }
        if text.hasPrefix("<local-command-caveat>") || text.hasPrefix("<system-reminder>") { return nil }
        return Part(kind: .user, text: text)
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
            let text = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            switch payload["role"] as? String {
            case "assistant": return [Part(kind: .assistant, text: text)]
            case "user":
                // Codex puts its environment and the project's instructions in the conversation as the person's text.
                let added = ["<environment_context>", "<user_instructions>", "<permissions", "# AGENTS.md"]
                if added.contains(where: text.hasPrefix) { return [] }
                // Sent through `codex queue` into the open session (`CodexQueue`).
                if text.hasPrefix(SessionInbox.prefix) {
                    let rest = text.dropFirst(SessionInbox.prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty { return [Part(kind: .user, text: rest, via: .hub)] }
                }
                return [Part(kind: .user, text: text)]
            default: return [] // developer: Codex's own instructions
            }
        case "function_call", "local_shell_call":
            let name = payload["name"] as? String ?? "shell"
            let arguments = (payload["arguments"] as? String).flatMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            } ?? (payload["action"] as? [String: Any]) ?? [:]
            return [Part(kind: .tool, text: toolInput(arguments), tool: name)]
        case "custom_tool_call":
            let input = payload["input"] as? String ?? ""
            // apply_patch's input is the whole patch: its first file line says what it is about.
            let line = input.split(separator: "\n").first { $0.hasPrefix("*** ") && !$0.hasPrefix("*** Begin") }
            return [Part(kind: .tool, text: line.map(String.init) ?? input, tool: payload["name"] as? String ?? "tool")]
        case "function_call_output", "custom_tool_call_output":
            // A string (sometimes JSON with `output` inside), an object with `output`, or since 0.17x a list of text parts.
            let output = payload["output"]
            let parts = (output as? [[String: Any]])?.compactMap { $0["text"] as? String }
            let text = (output as? String).map(codexOutput) ?? ((output as? [String: Any])?["output"] as? String)
                ?? parts?.joined().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return [Part(kind: .result, text: text)]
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
            let text = between(content, "<USER_REQUEST>", "</USER_REQUEST>") ?? content
            return text.isEmpty ? [] : [Part(kind: .user, text: text)]
        case "PLANNER_RESPONSE":
            // Its thinking is not shown.
            var parts = content.isEmpty ? [] : [Part(kind: .assistant, text: content)]
            for call in record["tool_calls"] as? [[String: Any]] ?? [] {
                let name = call["name"] as? String ?? "tool"
                parts.append(Part(kind: .tool, text: antigravityInput(call["args"] as? [String: Any] ?? [:]), tool: name))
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
                offset = 0
                seen = 0
            }
            guard size > seen else { return false }
            var lines = self.lines
            self.lines = [] // so that adding to it doesn't copy it
            let before = lines.count
            let end = WholeLines.read(url, from: offset) { whole in
                var start = whole.startIndex
                while let newline = whole[start...].firstIndex(of: 0x0A) {
                    SessionTranscript.append(record: Substring(String(decoding: whole[start..<newline], as: UTF8.self)), to: &lines)
                    start = newline + 1
                }
            }
            self.lines = lines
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
    }

    static func entries(_ lines: some Sequence<Line>) -> [Entry] {
        var entries: [Entry] = []
        for line in lines {
            if line.cont, !entries.isEmpty, entries[entries.count - 1].kind == line.kind {
                entries[entries.count - 1].text += line.text
            } else {
                entries.append(Entry(id: line.n, kind: line.kind, at: line.at, text: line.text, tool: line.tool, via: line.via))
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

    /// The file's texts, or nil when it has no lines past the `known` ones counted last time.
    func entries(of url: URL, known: Int) -> (count: Int, entries: [SessionTranscript.Entry])? {
        let reader = read(url)
        guard reader.lines.count != known else { return nil }
        return (reader.lines.count, SessionTranscript.entries(reader.lines))
    }

    /// The file's lines as they are now, and how far it was read (`log_rev`).
    func lines(of url: URL) -> (lines: [SessionTranscript.Line], rev: Int64) {
        let reader = read(url)
        return (reader.lines, reader.rev)
    }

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
