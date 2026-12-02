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

    @Test func twoRealFoldersAreLeftAlone() throws {
        let box = try Sandbox()
        defer { box.clean() }
        _ = try box.folder("Library/Application Support/ClaudePult")
        _ = try box.folder("Library/Application Support/AI Hub Bar")
        LegacyNames.carryOver(home: box.home, defaults: box.defaults, bundleID: box.newID)
        let old = box.home.appending(path: "Library/Application Support/ClaudePult").path
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: old)) == nil)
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
        let name = "aihubbar-legacy-modes-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = ProfileStore(settings: AppSettings(defaults: defaults), directory: directory)
        var bundle = try #require(ProfileStore.decodeBundle(ProfileStore.encode(store.exportBundle())))
        bundle.format = LegacyNames.format(SettingsBundle.settingsFormat)
        let old = try #require(ProfileStore.decodeBundle(ProfileStore.encode(bundle)))
        #expect(old.format == SettingsBundle.settingsFormat)
    }
}
