import Foundation
import Testing
@testable import AIHubBar

/// The first launch after the «ClaudePult» names went (DECISIONS.md 2026-12-02): settings, folders, hooks and
/// exported files from before carry over.
@MainActor
struct LegacyNamesTests {
    private struct Sandbox {
        let home: URL
        let newID: String
        let oldID: String
        let defaults: UserDefaults

        init() throws {
            home = FileManager.default.temporaryDirectory.appending(path: "aihubbar-legacy-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let tag = UUID().uuidString
            newID = "com.demishev.aihubbar.legacy-test-\(tag)"
            oldID = "com.demishev.claudepult.legacy-test-\(tag)"
            defaults = try #require(UserDefaults(suiteName: newID))
        }

        func folder(_ path: String) throws -> URL {
            let url = home.appending(path: path, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func clean() {
            defaults.removePersistentDomain(forName: newID)
            defaults.removePersistentDomain(forName: oldID)
            try? FileManager.default.removeItem(at: home)
        }
    }

    @Test func oldBundleIDs() {
        #expect(LegacyNames.bundleID(for: "com.demishev.aihubbar") == "com.demishev.claudepult")
        #expect(LegacyNames.bundleID(for: "com.demishev.aihubbar.debug") == "com.demishev.claudepult.debug")
        #expect(LegacyNames.bundleID(for: "com.example.other") == nil)
        #expect(LegacyNames.format(SettingsBundle.settingsFormat) == "claudepult-settings")
        #expect(LegacyNames.isOurHook("'/x/ClaudePult/hooks/claudepult-hook.py' --projects-dir '/P'"))
        #expect(LegacyNames.isOurHook("'/x/AI Hub Bar/hooks/aihubbar-hook.py'"))
        #expect(!LegacyNames.isOurHook("/usr/local/bin/my-guard"))
    }

    @Test func settingsAreCopiedOnceWithoutOverwriting() throws {
        let box = try Sandbox()
        defer { box.clean() }
        box.defaults.setPersistentDomain(["panelTheme": "dark", "projectsDirectory": "/Old", "SUEnableAutomaticChecks": true], forName: box.oldID)
        box.defaults.set("/New", forKey: "projectsDirectory")

        let done = LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        #expect(done.contains { $0.hasPrefix("2 settings from") })
        #expect(box.defaults.string(forKey: "panelTheme") == "dark")
        #expect(box.defaults.string(forKey: "projectsDirectory") == "/New", "a value the new app already has stays")
        #expect(box.defaults.bool(forKey: "SUEnableAutomaticChecks"))

        box.defaults.removeObject(forKey: "panelTheme")
        LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        #expect(box.defaults.string(forKey: "panelTheme") == nil, "only the first launch copies")
    }

    @Test func foldersMoveAndLeaveALinkBehind() throws {
        let box = try Sandbox()
        defer { box.clean() }
        let old = try box.folder("Library/Application Support/ClaudePult/sessions")
        try Data("{}".utf8).write(to: old.appending(path: "s1.json"))
        _ = try box.folder("Library/Logs/ClaudePult")

        let done = LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        #expect(done.filter { $0.contains("→") }.count == 2)
        let new = box.home.appending(path: "Library/Application Support/AI Hub Bar")
        #expect(FileManager.default.fileExists(atPath: new.appending(path: "sessions/s1.json").path))
        let link = box.home.appending(path: "Library/Application Support/ClaudePult").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == new.path)
        // What the old hook still writes there lands in the new folder.
        try Data("{}".utf8).write(to: URL(fileURLWithPath: link).appending(path: "sessions/s2.json"))
        #expect(FileManager.default.fileExists(atPath: new.appending(path: "sessions/s2.json").path))
        #expect(FileManager.default.fileExists(atPath: box.home.appending(path: "Library/Logs/AI Hub Bar").path))

        #expect(LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID).isEmpty, "nothing twice")
    }

    /// A newer build wrote into the new folder before the first launch (a test run did on 2026-12-02: the hook and
    /// three sessions): the person's profiles must not stay behind in the old one.
    @Test func anOldFolderIsJoinedIntoANewOneThatExists() throws {
        let box = try Sandbox()
        defer { box.clean() }
        let manager = FileManager.default
        let old = try box.folder("Library/Application Support/ClaudePult")
        let new = try box.folder("Library/Application Support/AI Hub Bar")
        try Data("profile".utf8).write(to: try box.folder("Library/Application Support/ClaudePult/modes").appending(path: "work.json"))
        try Data("old".utf8).write(to: try box.folder("Library/Application Support/ClaudePult/sessions").appending(path: "a.json"))
        try Data("old".utf8).write(to: try box.folder("Library/Application Support/ClaudePult/sessions").appending(path: "both.json"))
        try Data("new".utf8).write(to: try box.folder("Library/Application Support/AI Hub Bar/sessions").appending(path: "b.json"))
        try Data("new".utf8).write(to: try box.folder("Library/Application Support/AI Hub Bar/sessions").appending(path: "both.json"))

        let done = LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        #expect(done.contains { $0.hasPrefix("2 items of ClaudePult joined") })
        #expect(manager.fileExists(atPath: new.appending(path: "modes/work.json").path))
        #expect(manager.fileExists(atPath: new.appending(path: "sessions/a.json").path))
        #expect(manager.fileExists(atPath: new.appending(path: "sessions/b.json").path))
        #expect(try String(contentsOf: new.appending(path: "sessions/both.json"), encoding: .utf8) == "new", "the new folder's own file stays")
        #expect(try manager.destinationOfSymbolicLink(atPath: old.path) == new.path)
        let aside = box.home.appending(path: "Library/Application Support/ClaudePult.old/sessions/both.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "old", "nothing of the old folder is deleted")

        #expect(LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID).isEmpty, "nothing twice")
    }

    @Test func anEmptyOldFolderBesideANewOneBecomesTheLink() throws {
        let box = try Sandbox()
        defer { box.clean() }
        let old = try box.folder("Library/Application Support/ClaudePult")
        let new = try box.folder("Library/Application Support/AI Hub Bar")
        LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: old.path) == new.path)
        #expect(!FileManager.default.fileExists(atPath: old.path + ".old"))
    }

    @Test func theOldNotesFolderIsKeptWhereItIs() throws {
        let box = try Sandbox()
        defer { box.clean() }
        _ = try box.folder("Documents/ClaudePult Notes")
        LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        #expect(box.defaults.string(forKey: "notesFolder") == LegacyNames.notesFolder)
    }

    @Test func hooksUnderTheOldNameAreFoundAndReplaced() {
        let old = "'/x/ClaudePult/hooks/claudepult-hook.py' --projects-dir '/P'"
        let new = "'/x/AI Hub Bar/hooks/aihubbar-hook.py' --projects-dir '/P'"
        let before = HookInstaller.merged(["theme": "dark"], command: old)
        #expect(HookInstaller.hasLegacyEntries(before))
        #expect(HookInstaller.status(of: before, expectedCommand: new) == .outdated, "found as ours, not as foreign")

        let after = HookInstaller.merged(before, command: new)
        #expect(!HookInstaller.hasLegacyEntries(after))
        #expect(HookInstaller.status(of: after, expectedCommand: new) == .installed, "the old entries replaced, not doubled")
        #expect(NSDictionary(dictionary: HookInstaller.removed(before)).isEqual(to: ["theme": "dark"]))
    }

    @Test func aFileExportedBeforeStillImports() throws {
        // The sample profile in the repository, as an older AI Hub Bar wrote it.
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/modes/oleh-developer.aihubbar")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json["format"] as? String == SettingsBundle.settingsFormat)
        json["format"] = LegacyNames.format(SettingsBundle.settingsFormat)
        let old = try #require(ProfileStore.decodeBundle(JSONSerialization.data(withJSONObject: json)))
        #expect(old.format == SettingsBundle.settingsFormat)
        #expect(!old.modes.isEmpty)
    }
}
