import Foundation

/// Whether agy may act without asking in a conversation, from its own settings and saved rules
/// (docs/specs/SPEC-session-window.md, «Security»): a paired device writes only into one that is `limited`. This Mac
/// may write into any.
///
/// Tried on agy 1.6.4 over `agy acp` in the mode `default`, 2026-12-26: a command and a file write are asked about,
/// trusted folders included; no question comes under `toolPermission` `always-proceed` or `proceed-in-sandbox`, under a
/// saved `allow` rule (`settings.json`'s `permissions`, the shared `config.json`'s `globalPermissionGrants`) or when a
/// `PreToolUse` hook answers `auto_approve`. The presets of the Antigravity app (`autoExecutionPolicy`,
/// `permissionPreset` in `config.json`) change nothing here. Whatever is not known is `unknown`, never `limited`.
enum AntigravityAccess: Equatable, Sendable {
    case limited
    /// A setting or a saved rule lets something run unasked.
    case free
    /// It can't be told: a file that doesn't read, a value not known, a hook, or a conversation a Terminal window has
    /// had (it may keep the «always allow» given there).
    case unknown

    /// `conversation` — one gone on with; a new one has no past. `folder` — where it works.
    static func read(home: AntigravityHome, conversation: String?, folder: String) -> AntigravityAccess {
        var found: [AntigravityAccess] = [settings(home), shared(home), projects(home), hooks(home, folder: folder)]
        if let conversation, FileManager.default.fileExists(atPath: home.presenceLock(conversation).path) { found.append(.unknown) }
        if found.contains(.free) { return .free }
        return found.contains(.unknown) ? .unknown : .limited
    }

    /// A JSON file as an object: nil when there is none, `.some(nil)` when it doesn't read as one.
    private static func object(_ url: URL) -> [String: Any]?? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return .some(nil) }
        if data.isEmpty { return nil }
        return .some((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
    }

    /// `antigravity-cli/settings.json`.
    private static func settings(_ home: AntigravityHome) -> AntigravityAccess {
        guard let file = object(home.cli.appending(path: "settings.json")) else { return .limited }
        guard let settings = file else { return .unknown }
        var found = AntigravityAccess.limited
        if let value = settings["toolPermission"] {
            switch value as? String {
            case "request-review", "strict": break
            case "always-proceed", "proceed-in-sandbox": return .free
            default: found = .unknown
            }
        }
        // Not seen to do anything here, and not tried with values of their own.
        if settings["permissionPreset"] != nil || settings["autoExecutionPolicy"] != nil { found = .unknown }
        if let permissions = settings["permissions"] {
            let said = rules(permissions)
            if said != .limited { return said }
        }
        return found
    }

    /// `config/config.json`: the rules shared with the Antigravity app.
    private static func shared(_ home: AntigravityHome) -> AntigravityAccess {
        guard let file = object(home.folder.appending(path: "config/config.json")) else { return .limited }
        guard let config = file else { return .unknown }
        guard let user = config["userSettings"] else { return .limited }
        guard let user = user as? [String: Any] else { return .unknown }
        guard let grants = user["globalPermissionGrants"] else { return .limited }
        return rules(grants)
    }

    /// `config/projects/*.json`: what was allowed for a project, and its own settings.
    private static func projects(_ home: AntigravityHome) -> AntigravityAccess {
        let directory = home.folder.appending(path: "config/projects")
        guard FileManager.default.fileExists(atPath: directory.path) else { return .limited }
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return .unknown }
        var found = AntigravityAccess.limited
        for url in files where url.pathExtension == "json" {
            guard let file = object(url) else { continue }
            guard let project = file else { found = .unknown; continue }
            if let settings = project["settings"], (settings as? [String: Any])?.isEmpty != true { found = .unknown }
            if let grants = project["permissionGrants"] {
                let said = rules(grants)
                if said == .free { return .free }
                if said == .unknown { found = .unknown }
            }
        }
        return found
    }

    /// `{allow, deny, ask}`, at times one level down under `permissionGrants`. Only a rule that allows more than reading
    /// matters; a key that isn't known makes it unknown.
    private static func rules(_ value: Any) -> AntigravityAccess {
        guard let rules = value as? [String: Any] else { return .unknown }
        var found = AntigravityAccess.limited
        for (key, value) in rules {
            switch key {
            case "allow":
                guard let list = value as? [String] else { found = .unknown; continue }
                if list.contains(where: { !$0.hasPrefix("read_file(") && !$0.hasPrefix("read_url(") }) { return .free }
            case "deny", "ask", "v2Migrated":
                break
            case "permissionGrants":
                let said = self.rules(value)
                if said == .free { return .free }
                if said == .unknown { found = .unknown }
            default:
                found = .unknown
            }
        }
        return found
    }

    /// A `PreToolUse` hook is a program that may answer «allow without asking»: what it will say can't be read, so any
    /// of them, the person's, a plugin's or the folder's own, leaves it unknown.
    private static func hooks(_ home: AntigravityHome, folder: String) -> AntigravityAccess {
        var files = [home.folder.appending(path: "config/hooks.json"), home.cli.appending(path: "hooks.json")]
        var plugins = [home.folder.appending(path: "config/plugins"), home.cli.appending(path: "plugins"),
                       home.cli.appending(path: "builtin/plugins")]
        // The folder and those above it: a workspace's own customisations.
        var place = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        while place.path != "/" {
            for name in [".agents", "_agents"] {
                files.append(place.appending(path: "\(name)/hooks.json"))
                plugins.append(place.appending(path: "\(name)/plugins"))
            }
            place = place.deletingLastPathComponent()
        }
        for directory in plugins {
            let installed = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            files += installed.map { $0.appending(path: "hooks.json") }
        }
        for url in files {
            guard let file = object(url) else { continue }
            guard let hooks = file else { return .unknown }
            if namesToolHook(hooks) { return .unknown }
        }
        return .limited
    }

    private static func namesToolHook(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            return object.contains { key, value in key == "PreToolUse" || namesToolHook(value) }
        }
        return (value as? [Any])?.contains(where: namesToolHook) ?? false
    }
}
