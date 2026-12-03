import Foundation

/// The names before 1.0, «ClaudePult» (DECISIONS.md, 2026-12-02 «The ClaudePult names go before 1.0»). The app
/// carries its own data over from them once, and keeps reading what may still arrive under them: a session started
/// with the old hook, an older AI Hub Bar on another computer, an exported `*.claudepult` file, the lid-sleep rule a
/// person allowed before.
enum LegacyNames {
    /// `~/Library/Application Support/ClaudePult` and `~/Library/Logs/ClaudePult`.
    static let folder = "ClaudePult"
    static let keychainService = "ClaudePult API key"
    static let sudoersFile = "/etc/sudoers.d/claudepult"
    /// In the commands of hooks installed before: `…/hooks/claudepult-hook.py`.
    static let hookMarker = "claudepult-hook"
    static let fileExtension = "claudepult"
    static let notesFolder = "~/Documents/ClaudePult Notes"
    /// Set in the new preferences once the old ones were looked at, so they are copied only once.
    static let carriedOverKey = "legacyNamesCarriedOver"

    /// `aihubbar-settings` was `claudepult-settings`; the same for modes and templates.
    static func format(_ name: String) -> String { name.replacingOccurrences(of: "aihubbar-", with: "claudepult-") }

    /// `com.demishev.aihubbar` → `com.demishev.claudepult`, `….debug` → `….debug`.
    static func bundleID(for id: String) -> String? {
        let prefix = "com.demishev.aihubbar"
        guard id.hasPrefix(prefix) else { return nil }
        return "com.demishev.claudepult" + id.dropFirst(prefix.count)
    }

    /// Whether a hook command is ours under either name.
    static func isOurHook(_ command: String) -> Bool {
        command.contains(HookInstaller.marker) || command.contains(hookMarker)
    }

    /// Once, before anything reads settings or files: the old preferences copied into the new domain (keys it has
    /// already keep their values), the folders moved to their new names with a link left at the old place, so
    /// sessions, hooks and an older copy that still write there land in the same folder.
    /// Returns what was done, for the log.
    @discardableResult
    static func carryOver(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                          defaults: UserDefaults = .standard,
                          bundleID: String? = Bundle.main.bundleIdentifier) -> [String] {
        var done: [String] = []
        if let bundleID, !defaults.bool(forKey: carriedOverKey) {
            let current = defaults.persistentDomain(forName: bundleID) ?? [:]
            if let old = Self.bundleID(for: bundleID), let values = defaults.persistentDomain(forName: old), !values.isEmpty {
                var copied = 0
                for (key, value) in values where current[key] == nil {
                    defaults.set(value, forKey: key)
                    copied += 1
                }
                done.append("\(copied) settings from \(old)")
            }
            // The notes folder kept its old default name on disk; its path is written down instead of moving the person's files.
            let notes = home.appending(path: "Documents/ClaudePult Notes", directoryHint: .isDirectory)
            if defaults.string(forKey: "notesFolder") == nil, current["notesFolder"] == nil,
               FileManager.default.fileExists(atPath: notes.path) {
                defaults.set(notesFolder, forKey: "notesFolder")
                done.append("notes folder kept at \(notesFolder)")
            }
            defaults.set(true, forKey: carriedOverKey)
        }
        for parent in ["Library/Application Support", "Library/Logs"] {
            let base = home.appending(path: parent, directoryHint: .isDirectory)
            if let moved = move(base.appending(path: folder, directoryHint: .isDirectory),
                                to: base.appending(path: "AI Hub Bar", directoryHint: .isDirectory)) {
                done.append(moved)
            }
        }
        return done
    }

    /// A real old folder and no new one: renamed, and a link to the new one left at the old path. A real old folder
    /// beside a new one (a newer build wrote there before this first launch): what the new one lacks is moved into
    /// it, the rest of the old one stays as `ClaudePult.old`, and the link takes the old path all the same. Only the
    /// link, or neither, is left alone.
    private static func move(_ old: URL, to new: URL) -> String? {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: old.path),
              attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
        var result = "\(old.lastPathComponent) → \(new.path)"
        do {
            if manager.fileExists(atPath: new.path) {
                let moved = try merge(old, into: new)
                result = "\(moved) items of \(old.lastPathComponent) joined into \(new.path)"
                if (try manager.contentsOfDirectory(atPath: old.path)).isEmpty {
                    try manager.removeItem(at: old)
                } else {
                    var aside = old.deletingLastPathComponent().appending(path: old.lastPathComponent + ".old", directoryHint: .isDirectory)
                    var counter = 2
                    while manager.fileExists(atPath: aside.path) {
                        aside = old.deletingLastPathComponent().appending(path: "\(old.lastPathComponent).old-\(counter)", directoryHint: .isDirectory)
                        counter += 1
                    }
                    try manager.moveItem(at: old, to: aside)
                    result += ", the rest kept in \(aside.lastPathComponent)"
                }
            } else {
                try manager.moveItem(at: old, to: new)
            }
        } catch {
            return "\(old.path) not moved: \(error.localizedDescription)"
        }
        try? manager.createSymbolicLink(at: old, withDestinationURL: new)
        return result
    }

    /// Moves what `new` has no item for, folder by folder; an item both have stays where it is. Returns how many moved.
    private static func merge(_ old: URL, into new: URL) throws -> Int {
        let manager = FileManager.default
        var moved = 0
        for name in try manager.contentsOfDirectory(atPath: old.path) {
            let from = old.appending(path: name), to = new.appending(path: name)
            var isFolder: ObjCBool = false, targetIsFolder: ObjCBool = false
            guard manager.fileExists(atPath: to.path, isDirectory: &targetIsFolder) else {
                try manager.moveItem(at: from, to: to)
                moved += 1
                continue
            }
            let isLink = (try? manager.attributesOfItem(atPath: from.path))?[.type] as? FileAttributeType == .typeSymbolicLink
            if !isLink, manager.fileExists(atPath: from.path, isDirectory: &isFolder), isFolder.boolValue, targetIsFolder.boolValue {
                moved += try merge(from, into: to)
                if (try manager.contentsOfDirectory(atPath: from.path)).isEmpty { try manager.removeItem(at: from) }
            }
        }
        return moved
    }
}
