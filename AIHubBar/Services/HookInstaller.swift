import Foundation

enum HookInstallError: LocalizedError {
    /// The file shown as `~/…`, and why it couldn't be read.
    case unreadableSettings(String, String)

    var errorDescription: String? {
        switch self {
        case let .unreadableSettings(file, detail):
            String(localized: "Не удалось прочитать \(file) (\(detail)). Файл не изменён.")
        }
    }
}

enum HookStatus: Equatable, Sendable {
    case notInstalled
    case installed
    /// Some events are missing or point to an old command — «Обновить hooks» fixes it.
    case outdated

    var title: String {
        switch self {
        case .notInstalled: String(localized: "выключено")
        case .installed: String(localized: "включено")
        case .outdated: String(localized: "нужно обновить")
        }
    }
}

/// Installs the AI Hub Bar hook into the user-level Claude Code settings (docs/specs/SPEC.md §2.3):
/// merges into the existing file, backs it up first, idempotent, and removable.
struct HookInstaller {
    /// Events the hook listens to (code.claude.com/docs/en/hooks). PermissionRequest fires as soon as Claude asks;
    /// Notification `permission_prompt` only after ~6 s without typing. PostToolUse marks a session running again
    /// after a permission was granted. Only PostToolUse gets a matcher ("*"); the hook filters the rest itself.
    static let events = [
        "SessionStart", "UserPromptSubmit", "PermissionRequest", "Notification",
        "PostToolUse", "Stop", "StopFailure", "SessionEnd",
    ]
    /// Recognises our entries regardless of path or arguments.
    static let marker = "aihubbar-hook"
    static let timeoutSeconds = 5

    /// PermissionRequest waits for an answer from AI Hub Bar (`ApprovalFiles.waitSeconds`); the rest are instant.
    static func timeout(for event: String) -> Int {
        event == "PermissionRequest" ? ApprovalFiles.waitSeconds + 10 : timeoutSeconds
    }

    var settingsURL: URL
    var scriptURL: URL
    var projectsDirectory: String

    static func live(projectsDirectory: String) -> HookInstaller {
        HookInstaller(
            settingsURL: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/settings.json"),
            scriptURL: SessionFiles.hookScriptURL,
            projectsDirectory: projectsDirectory
        )
    }

    /// Shell command stored in settings.json; paths are single-quoted because Application Support has a space.
    var command: String {
        "\(Self.singleQuote(scriptURL.path)) --projects-dir \(Self.singleQuote(projectsDirectory))"
    }

    // MARK: - Status

    private var file: HookJSONFile { HookJSONFile(url: settingsURL, shownAs: "~/.claude/settings.json") }

    func status() -> HookStatus {
        guard let settings = try? file.read() else { return .notInstalled }
        let status = Self.status(of: settings, expectedCommand: command)
        return status == .installed && !scriptIsCurrent ? .outdated : status
    }

    /// While our entries are in settings.json, keeps the script this version of AI Hub Bar ships: an app update
    /// then needs no «Обновить hooks». Only AI Hub Bar's own script file is written. Returns whether it was.
    @discardableResult
    func updateScriptIfNeeded() throws -> Bool {
        guard !scriptIsCurrent, let settings = try? file.read(),
              Self.status(of: settings, expectedCommand: command, checkTimeouts: false) == .installed else { return false }
        try HookScript.write(to: scriptURL)
        return true
    }

    private var scriptIsCurrent: Bool { HookScript.isCurrent(at: scriptURL) }

    /// Entries installed before 1.0 run `…/ClaudePult/hooks/claudepult-hook.py`; they are rewritten to this version's
    /// command once, with a backup as for any install. Returns whether they were.
    @discardableResult
    func moveOffLegacyName() throws -> Bool {
        guard let settings = try? file.read(), Self.hasLegacyEntries(settings) else { return false }
        try install()
        return true
    }

    /// Any of our entries still under the old name.
    static func hasLegacyEntries(_ settings: [String: Any]) -> Bool {
        (settings["hooks"] as? [String: Any] ?? [:]).values.contains { value in
            ourCommands(in: value).contains { $0.contains(LegacyNames.hookMarker) }
        }
    }

    /// `checkTimeouts: false` — only whether our command is there for every event (enough to keep the script current).
    /// `events` and `timeout` are Claude's unless given (Codex's hooks.json has the same shape, `CodexHooks`).
    static func status(of settings: [String: Any], expectedCommand: String, checkTimeouts: Bool = true,
                       events: [String] = events, timeout: (String) -> Int = timeout(for:)) -> HookStatus {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        var found = 0, current = 0
        for event in events {
            let commands = ourCommands(in: hooks[event])
            if !commands.isEmpty { found += 1 }
            if commands == [expectedCommand], !checkTimeouts || ourTimeouts(in: hooks[event]) == [timeout(event)] { current += 1 }
        }
        if found == 0 { return .notInstalled }
        return current == events.count ? .installed : .outdated
    }

    // MARK: - Install / remove

    /// Writes the hook script, backs up settings.json and merges our entries into it.
    /// Returns the backup URL (nil when there was no settings file yet).
    @discardableResult
    func install() throws -> URL? {
        try HookScript.write(to: scriptURL)
        let current = try file.read()
        let settings = Self.merged(current ?? [:], command: command)
        if let current, NSDictionary(dictionary: current).isEqual(to: settings) { return nil }
        let backup = try file.backup()
        try file.write(settings)
        AppLog.info("Hooks installed into \(settingsURL.path)" + (backup.map { ", backup \($0.lastPathComponent)" } ?? ""))
        ActionJournal.record(.hooksChanged, title: settingsURL.path, result: .on)
        return backup
    }

    @discardableResult
    func uninstall() throws -> URL? {
        guard let current = try file.read() else { return nil }
        let settings = Self.removed(current)
        if NSDictionary(dictionary: current).isEqual(to: settings) {
            try? FileManager.default.removeItem(at: scriptURL)
            return nil
        }
        let backup = try file.backup()
        try file.write(settings)
        try? FileManager.default.removeItem(at: scriptURL)
        AppLog.info("Hooks removed from \(settingsURL.path)" + (backup.map { ", backup \($0.lastPathComponent)" } ?? ""))
        ActionJournal.record(.hooksChanged, title: settingsURL.path, result: .off)
        return backup
    }

    /// Pure merge: drops previous AI Hub Bar entries, then appends one group per event. Other hooks stay untouched.
    static func merged(_ settings: [String: Any], command: String,
                       events: [String] = events, timeout: (String) -> Int = timeout(for:)) -> [String: Any] {
        var settings = removed(settings)
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in events {
            var groups = hooks[event] as? [Any] ?? []
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": command, "timeout": timeout(event)]],
            ]
            if event == "PostToolUse" { group["matcher"] = "*" }
            groups.append(group)
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        return settings
    }

    /// Pure removal of AI Hub Bar entries; empty groups, events and the `hooks` key itself are dropped.
    static func removed(_ settings: [String: Any]) -> [String: Any] {
        var settings = settings
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            let kept: [Any] = groups.compactMap { item in
                guard var group = item as? [String: Any], let entries = group["hooks"] as? [Any] else { return item }
                let remaining = entries.filter { !isOurs($0) }
                if remaining.count == entries.count { return item }
                if remaining.isEmpty { return nil }
                group["hooks"] = remaining
                return group
            }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return settings
    }

    private static func isOurs(_ entry: Any) -> Bool {
        ((entry as? [String: Any])?["command"] as? String).map(LegacyNames.isOurHook) == true
    }

    private static func ourCommands(in value: Any?) -> [String] {
        (value as? [Any] ?? []).flatMap { group -> [String] in
            ((group as? [String: Any])?["hooks"] as? [Any] ?? []).compactMap { entry in
                guard isOurs(entry) else { return nil }
                return (entry as? [String: Any])?["command"] as? String
            }
        }
    }

    private static func ourTimeouts(in value: Any?) -> [Int] {
        (value as? [Any] ?? []).flatMap { group -> [Int] in
            ((group as? [String: Any])?["hooks"] as? [Any] ?? []).compactMap { entry in
                guard isOurs(entry) else { return nil }
                return (entry as? [String: Any])?["timeout"] as? Int
            }
        }
    }

    static func singleQuote(_ text: String) -> String { SSHCommand.quote(text) }
}

/// A JSON settings file of an agent that AI Hub Bar merges its hooks into (`~/.claude/settings.json`,
/// `~/.codex/hooks.json`): read strictly, backed up before each change, written in a stable style.
struct HookJSONFile {
    var url: URL
    /// `~/.claude/settings.json`: how the error names it.
    var shownAs: String

    /// Nil when there is no file; an empty file is an empty object; anything else unreadable throws.
    func read() throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw HookInstallError.unreadableSettings(shownAs, String(localized: "корень не объект JSON"))
            }
            return object
        } catch let error as HookInstallError {
            throw error
        } catch {
            throw HookInstallError.unreadableSettings(shownAs, error.localizedDescription)
        }
    }

    /// A copy next to the file, `<name>.aihubbar-backup-<time>`; nil when there is no file yet.
    func backup() throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Local time, never overwriting an earlier backup (two changes within a second get -2, -3, …).
        let stamp = Date.now.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)
        ))
        let folder = url.deletingLastPathComponent()
        let name = "\(url.lastPathComponent).aihubbar-backup-\(stamp)"
        var backup = folder.appending(path: name)
        var counter = 2
        while FileManager.default.fileExists(atPath: backup.path) {
            backup = folder.appending(path: "\(name)-\(counter)")
            counter += 1
        }
        try FileManager.default.copyItem(at: url, to: backup)
        return backup
    }

    func write(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Through a symlink (settings kept in a dotfiles repository): an atomic write to the link would replace it.
        try (data + Data("\n".utf8)).write(to: url.resolvingSymlinksInPath(), options: .atomic)
    }
}
