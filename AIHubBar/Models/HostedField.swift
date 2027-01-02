import Foundation

/// What the full field of a session AI Hub Bar runs offers (docs/specs/SPEC-session-window.md, stage 5), as the agent
/// itself lists it; Codex's and Antigravity's are read by `CodexAppServer` and `AntigravityACP`. Claude Code's: Checked live against Claude Code 2.1.358 on 2027-01-02: `control_request` `initialize`
/// answers `commands`, `models` and `current_permission_mode` and costs no message; `set_model`, `set_permission_mode`
/// and `apply_flag_settings` (`effortLevel`) change the session and no settings file; `get_settings` answers `applied`.
struct HostedField: Equatable, Sendable {
    struct Model: Equatable, Sendable, Identifiable {
        /// What `set_model` takes.
        let id: String
        /// The full name behind it: a session says only this one.
        let resolved: String?
        let title: String
        let about: String
        let efforts: [String]
    }

    struct Command: Equatable, Sendable, Identifiable {
        let id: String
        let about: String
        let hint: String
    }

    var models: [Model] = []
    var commands: [Command] = []
    var model: String?
    var effort: String?
    var mode: String?
    /// What a command starts with: «/», Codex's skills «$».
    var sign = "/"
    /// A linked computer's own words for a mode this app has none for.
    var modeNames: [String: String] = [:]

    /// The modes offered here. One that lets everything through is never turned on from AI Hub Bar.
    static let modes = ["default", "acceptEdits", "plan"]

    /// The chosen model among those listed.
    var current: Model? {
        models.first { $0.id == model } ?? models.first { $0.resolved != nil && $0.resolved == model && $0.id != "default" }
            ?? models.first { $0.resolved != nil && $0.resolved == model }
    }

    static func modeTitle(_ mode: String) -> String {
        switch mode {
        case "default", "manual": String(localized: "Спрашивать")
        case "acceptEdits": String(localized: "Правки без вопросов")
        case "plan": String(localized: "Только план")
        case "bypassPermissions": String(localized: "Всё без вопросов")
        // Codex that asks nothing and is refused what its sandbox forbids.
        case "never": String(localized: "Без вопросов, в песочнице")
        // Antigravity's own.
        case "auto": String(localized: "Решает сам")
        default: mode
        }
    }

    static func effortTitle(_ effort: String) -> String {
        switch effort {
        case "low": String(localized: "Низкое")
        case "medium": String(localized: "Среднее")
        case "high": String(localized: "Высокое")
        case "xhigh": String(localized: "Очень высокое")
        case "max": String(localized: "Наибольшее")
        default: effort
        }
    }

    /// What a line of Claude Code's says about the field.
    enum Change: Equatable, Sendable {
        case listed(models: [Model], commands: [Command], mode: String?)
        case model(String)
        case mode(String)
        case applied(model: String?, effort: String?)
        /// A `control_request` of ours was refused, with Claude Code's own words.
        case refused(request: String, why: String)
    }

    mutating func apply(_ change: Change) {
        switch change {
        case let .listed(models, commands, mode):
            (self.models, self.commands) = (models, commands)
            self.mode = mode ?? self.mode
        case .model(let model): self.model = model
        case .mode(let mode): self.mode = mode
        case let .applied(model, effort):
            self.model = model ?? self.model
            self.effort = effort
        case .refused: break
        }
    }

    /// The answer to one of our `control_request`s; nil — nothing of the field's.
    static func change(_ response: [String: Any]) -> Change? {
        let request = response["request_id"] as? String ?? ""
        if response["subtype"] as? String == "error" {
            return .refused(request: request, why: String((response["error"] as? String ?? "").prefix(300)))
        }
        guard let body = response["response"] as? [String: Any] else { return nil }
        if let list = body["models"] as? [[String: Any]] {
            let models = list.compactMap { item -> Model? in
                guard let id = item["value"] as? String else { return nil }
                return Model(id: id, resolved: item["resolvedModel"] as? String, title: item["displayName"] as? String ?? id,
                             about: item["description"] as? String ?? "", efforts: item["supportedEffortLevels"] as? [String] ?? [])
            }
            return .listed(models: models, commands: commands(body["commands"]), mode: body["current_permission_mode"] as? String)
        }
        if let applied = body["applied"] as? [String: Any] {
            return .applied(model: applied["model"] as? String, effort: applied["effort"] as? String)
        }
        if let model = body["model"] as? String { return .model(model) }
        if let mode = body["mode"] as? String { return .mode(mode) }
        return nil
    }

    private static func commands(_ value: Any?) -> [Command] {
        (value as? [[String: Any]] ?? []).compactMap { item in
            (item["name"] as? String).map {
                Command(id: $0, about: item["description"] as? String ?? "", hint: item["argumentHint"] as? String ?? "")
            }
        }
    }

    // MARK: The menus over the field

    /// What is being typed that a menu can finish.
    enum Typing: Equatable {
        /// «/» (Codex: «$») and the start of a command, alone in the field.
        case command(String)
        /// «@» and a part of a file's path, at the text's end.
        case file(String)
    }

    static func typing(_ text: String, sign: String = "/") -> Typing? {
        if text.hasPrefix(sign), !text.contains(where: \.isWhitespace) { return .command(String(text.dropFirst())) }
        guard let word = text.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last, word.first == "@" else { return nil }
        return .file(String(word.dropFirst()))
    }

    static let menuLimit = 8

    static func commands(_ list: [Command], for query: String) -> [Command] {
        guard !query.isEmpty else { return Array(list.prefix(menuLimit)) }
        let starts = list.filter { $0.id.range(of: query, options: [.caseInsensitive, .anchored]) != nil }
        let others = list.filter { command in
            command.id.range(of: query, options: .caseInsensitive) != nil && !starts.contains { $0.id == command.id }
        }
        return Array((starts + others).prefix(menuLimit))
    }

    /// A file whose name starts with what is typed, then one whose name has it, then one whose path does.
    static func files(_ paths: [String], for query: String) -> [String] {
        guard !query.isEmpty else { return Array(paths.prefix(menuLimit)) }
        var found: [(rank: Int, path: String)] = []
        for path in paths {
            let name = path[(path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex)...]
            if name.range(of: query, options: [.caseInsensitive, .anchored]) != nil { found.append((0, path)) }
            else if name.range(of: query, options: .caseInsensitive) != nil { found.append((1, path)) }
            else if path.range(of: query, options: .caseInsensitive) != nil { found.append((2, path)) }
        }
        return found.sorted { ($0.rank, $0.path.count, $0.path) < ($1.rank, $1.path.count, $1.path) }.prefix(menuLimit).map(\.path)
    }

    /// The text with the word being typed finished.
    static func finished(_ text: String, file path: String) -> String {
        guard case .file(let query)? = typing(text) else { return text }
        return String(text.dropLast(query.count + 1)) + mention(path) + " "
    }

    /// A file as Claude Code reads it out of a message.
    static func mention(_ path: String) -> String {
        path.contains(where: \.isWhitespace) ? "@\"\(path)\"" : "@\(path)"
    }

    /// A dropped file: by its path in the session's folder, or whole.
    static func mention(_ url: URL, folder: String) -> String {
        let path = url.standardizedFileURL.path, root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL.path + "/"
        return mention(path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path)
    }

    /// The project's files for «@»: git's own list (nothing it ignores), at most this many.
    static let filesLimit = 20_000

    static func files(in folder: String) async -> [String] {
        let list = (try? await GitService.run(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: folder, timeout: .seconds(20))) ?? ""
        return list.split(separator: "\0").prefix(filesLimit).map(String.init)
    }
}

/// A message written while Claude answers: AI Hub Bar holds it, so it can be changed or removed.
struct HostedQueued: Identifiable, Equatable, Sendable {
    let id = UUID()
    var text: String
    var pictures: [HostedPicture] = []
}
