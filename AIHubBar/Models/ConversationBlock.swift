import Foundation

/// A conversation as it is drawn (docs/specs/SPEC-session-window.md, «Part 2», stage 3): what was said, and between that
/// the agent's steps — each a tool call with its output, similar ones in a row as one.
enum ConversationBlock: Identifiable, Equatable, Sendable {
    /// The person's, the agent's or another session's words, or a note of what happened. `opens`: its margin says who
    /// (the text before it was somebody else's, or long ago).
    case said(SessionTranscript.Entry, opens: Bool)
    case steps(Steps)

    struct Step: Identifiable, Equatable, Sendable {
        /// The call; nil — an output whose call is not in what was read.
        var call: SessionTranscript.Entry?
        var output: SessionTranscript.Entry?
        var id: Int { call?.id ?? output?.id ?? -1 }
        var failed: Bool { output?.kind == .error }
        /// What it changed: an edit's result says so, Codex's patch is in the call itself.
        var diffs: [StepDiff] { (call?.diffs ?? []) + (output?.diffs ?? []) }
    }

    /// What similar steps are: several in a row fold into one line.
    enum Group: Equatable, Sendable {
        case read, edit, search, command, web
        case tool(String)

        init(_ tool: String) {
            self = switch tool {
            case "Read", "NotebookRead", "read_file", "view_file": .read
            case "Edit", "Write", "MultiEdit", "NotebookEdit", "apply_patch": .edit
            case "Grep", "Glob", "LS", "grep_search": .search
            case "Bash", "BashOutput", "shell", "exec_command", "run_command", "local_shell": .command
            case "WebFetch", "WebSearch", "web_search": .web
            default: .tool(tool)
            }
        }

        func title(_ count: Int) -> String {
            switch self {
            case .read: String(localized: "Прочитано файлов: \(count)")
            case .edit: String(localized: "Правок в файлах: \(count)")
            case .search: String(localized: "Поисков: \(count)")
            case .command: String(localized: "Команд: \(count)")
            case .web: String(localized: "Запросов в интернет: \(count)")
            case .tool(let name): "\(name) × \(count)"
            }
        }
    }

    struct Steps: Equatable, Sendable {
        let group: Group
        var steps: [Step]
        var failures: Int { steps.count(where: \.failed) }
        var added: Int { steps.flatMap(\.diffs).reduce(0) { $0 + $1.added } }
        var removed: Int { steps.flatMap(\.diffs).reduce(0) { $0 + $1.removed } }
    }

    /// The first entry's: it stays while a row of steps grows.
    var id: Int {
        switch self {
        case .said(let entry, _): entry.id
        case .steps(let steps): steps.steps.first?.id ?? -1
        }
    }

    /// After this long the margin says the time again under the same name.
    static let silence: TimeInterval = 15 * 60

    static func blocks(_ entries: [SessionTranscript.Entry]) -> [ConversationBlock] {
        var blocks: [ConversationBlock] = []
        // A call's entry → where its step is.
        var places: [Int: (block: Int, step: Int)] = [:]
        // Calls with no output yet, oldest first: for an agent whose outputs don't say whose they are.
        var open: [Int] = []
        var speaker: String?
        var spokeAt: Date?

        func add(_ step: Step, _ group: Group) {
            if case .steps(var last)? = blocks.last, last.group == group {
                last.steps.append(step)
                blocks[blocks.count - 1] = .steps(last)
                places[step.id] = (blocks.count - 1, last.steps.count - 1)
            } else {
                blocks.append(.steps(Steps(group: group, steps: [step])))
                places[step.id] = (blocks.count - 1, 0)
            }
        }

        for entry in entries {
            switch entry.kind {
            case .user, .assistant, .note:
                let who = entry.kind == .note && entry.via != .session ? nil : "\(entry.kind.rawValue)|\(entry.via?.rawValue ?? "")|\(entry.name ?? "")"
                let late = if let at = entry.at, let spokeAt { at.timeIntervalSince(spokeAt) > silence } else { false }
                blocks.append(.said(entry, opens: who != nil && (who != speaker || late || entry.kind == .user)))
                if let who {
                    if who != speaker || late { spokeAt = entry.at }
                    speaker = who
                }
            case .tool:
                add(Step(call: entry), Group(entry.tool ?? ""))
                open.append(entry.id)
            case .result, .error:
                let call = entry.of ?? open.first
                guard let call, let place = places[call], case .steps(var steps) = blocks[place.block],
                      steps.steps[place.step].output == nil else {
                    add(Step(output: entry), .tool(""))
                    continue
                }
                steps.steps[place.step].output = entry
                blocks[place.block] = .steps(steps)
                open.removeAll { $0 == call }
            }
        }
        return blocks
    }

    // MARK: Search (⌘F)

    /// A place where the searched words are: the block, and for a folded step which one.
    struct Match: Equatable, Sendable {
        let block: Int
        var step: Int?
    }

    /// Everywhere the words are, top to bottom, folded output too: one match a text, however often it says them.
    static func matches(_ words: String, in blocks: [ConversationBlock]) -> [Match] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        func has(_ text: String?) -> Bool { text?.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        return blocks.flatMap { block -> [Match] in
            switch block {
            case .said(let entry, _): has(entry.text) ? [Match(block: block.id)] : []
            case .steps(let steps):
                steps.steps.filter { has($0.call?.tool) || has($0.call?.text) || has($0.output?.text) }.map { Match(block: block.id, step: $0.id) }
            }
        }
    }
}
