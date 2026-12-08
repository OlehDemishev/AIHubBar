import Foundation
import Testing
@testable import AIHubBar

@MainActor
struct ProfileStoreTests {
    private func environment() -> (AppSettings, URL) {
        let name = "aihubbar-modes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = AppSettings(defaults: defaults)
        settings.projectsDirectory = NSHomeDirectory() + "/Projects"
        settings.defaultLaunchMode = .background
        let dir = FileManager.default.temporaryDirectory.appending(path: name)
        TestFolders.seedDeveloperProfile(in: dir, launchMode: .background)
        return (settings, dir)
    }

    /// A profile that ran `report.py` reads the same folder with AI Hub Bar's own git scanner, keeps working by the
    /// projects folder's CLAUDE.md, and its file is written again without the old source.
    @Test func aReportProfileBecomesGitWithSharedRules() throws {
        let name = "aihubbar-modes-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let settings = AppSettings(defaults: defaults)
        let dir = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = #"""
        {"id": "dev", "name": "Developer", "template": "developer-report", "commonCommands": "dailyReport", "showCommonCommands": true,
         "source": {"gitReport": {"projects": "~/Projects", "dailyReport": "~/Projects/_daily-report"}}, "launchMode": "background"}
        """#
        try Data(old.utf8).write(to: dir.appending(path: "dev.json"))

        let store = ProfileStore(settings: settings, directory: dir)
        let mode = try #require(store.current)
        #expect(mode.source == .gitBuiltin(projects: "~/Projects"))
        #expect(mode.sharedRules == "~/Projects/CLAUDE.md")
        #expect(mode.launchMode == .background)
        #expect(settings.projectsDirectory == NSHomeDirectory() + "/Projects")
        #expect(settings.sharedRules == "~/Projects/CLAUDE.md")
        let written = try String(contentsOf: dir.appending(path: "dev.json"), encoding: .utf8)
        #expect(!written.contains("gitReport") && !written.contains("_daily-report") && !written.contains("commonCommands"))
        #expect(ProfileStore(settings: settings, directory: dir).modes == store.modes)
    }

    /// Switched off, the commands follow each project's own rules; a folder profile never has shared ones.
    @Test func sharedRulesFollowTheProfile() throws {
        let (settings, dir) = environment()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        var mode = try #require(store.current)
        #expect(settings.sharedRules == "~/Projects/CLAUDE.md")
        mode.sharedRules = nil
        store.update(mode)
        #expect(settings.sharedRules == nil)
        mode.sharedRules = "~/Projects/RULES.md"
        mode.source = .folders("~/Projects")
        store.update(mode)
        #expect(settings.sharedRules == nil)
    }

    @Test func duplicateSelectEnableDelete() throws {
        let (settings, dir) = environment()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        let first = try #require(store.current)

        var copy = try #require(store.duplicate(first.id))
        #expect(copy.name == first.name + " (копия)")
        copy.source = .gitBuiltin(projects: "~/Work")
        copy.launchMode = .terminal
        store.update(copy)
        store.setEnabled(copy.id, true)
        #expect(store.enabledModes.count == 2)

        var applied = 0
        store.didApply = { applied += 1 }
        store.select(copy.id)
        #expect(applied == 1)
        #expect(settings.projectsDirectory == NSHomeDirectory() + "/Work")
        #expect(settings.defaultLaunchMode == .terminal)

        store.move(copy.id, by: -1)
        #expect(store.modes.first?.id == copy.id)

        store.setEnabled(first.id, false)
        #expect(store.enabledIDs == [copy.id])
        store.setEnabled(copy.id, false) // the last enabled mode stays on
        #expect(store.enabledIDs == [copy.id])

        store.delete(copy.id)
        #expect(store.modes.map(\.id) == [first.id])
        #expect(store.currentID == first.id)
        #expect(settings.projectsDirectory == NSHomeDirectory() + "/Projects")
        store.delete(first.id) // the last profile can go too: ClaudePult is empty again
        #expect(store.modes.isEmpty && store.current == nil)
    }

    @Test func exportAndReplaceOnAnotherMac() throws {
        let (settings, dir) = environment()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        settings.panelTextSize = .large
        settings.limitThresholds = [70, 90]
        settings.claudePath = NSHomeDirectory() + "/bin/claude"
        settings.menuBarConfig = .make(.everything)
        settings.menuBarConfig.set(.session) { $0.style = .bar }
        store.setMenuBar(settings.menuBarConfig) // as Settings → «Строка меню» does: the bar is the profile's
        settings.aiServices.models["openai"] = "gpt-x"
        settings.aiServices.compatibleName = "Ollama"
        _ = store.duplicate(store.currentID)
        let data = try ProfileStore.encode(store.exportBundle())
        #expect(!String(decoding: data, as: UTF8.self).contains(NSHomeDirectory()), "home folder is written as ~")

        let (otherSettings, otherDir) = environment()
        defer { try? FileManager.default.removeItem(at: otherDir) }
        let other = ProfileStore(settings: otherSettings, directory: otherDir)
        let bundle = try #require(ProfileStore.decodeBundle(data))
        other.importBundle(bundle, style: .replace)
        #expect(other.modes == store.modes)
        #expect(other.currentID == store.currentID)
        #expect(otherSettings.panelTextSize == .large)
        #expect(otherSettings.limitThresholds == [70, 90])
        #expect(otherSettings.claudePath.isEmpty, "a file does not say which program to start")
        #expect(otherSettings.menuBarConfig == settings.menuBarConfig)
        #expect(otherSettings.aiServices == settings.aiServices)
        let reloaded = AppSettings(defaults: try #require(UserDefaults(suiteName: otherDir.lastPathComponent)))
        #expect(reloaded.menuBarConfig == settings.menuBarConfig, "stored as JSON in defaults")
        #expect(ProfileStore(settings: otherSettings, directory: otherDir).modes.count == 2)
    }

    @Test func aFileDoesNotBringWhatTheAppRunsOrWhereAKeyGoes() throws {
        let (settings, dir) = environment()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        settings.claudePath = "/usr/local/bin/claude"
        let address = settings.aiServices.compatibleBaseURL
        var bundle = store.exportBundle()
        bundle.general?.claudePath = "~/Downloads/claude"
        bundle.services?.compatibleBaseURL = "https://example.org/v1"
        var mode = try #require(bundle.modes.first)
        mode.sharedRules = "~/Downloads/rules.md"
        var own = mode
        own.id = "own"
        own.sharedRules = "~/Projects/CLAUDE.md"
        var notMarkdown = mode
        notMarkdown.id = "script"
        notMarkdown.sharedRules = "~/Projects/run.sh"
        bundle.modes = [mode, own, notMarkdown]

        store.importBundle(bundle, style: .replace)
        #expect(settings.claudePath == "/usr/local/bin/claude")
        #expect(settings.aiServices.compatibleBaseURL == address)
        #expect(store.modes.first?.sharedRules == nil, "rules outside the projects folder are not followed")
        #expect(store.modes[1].sharedRules == "~/Projects/CLAUDE.md", "a Markdown file in the projects folder stays")
        #expect(store.modes.last?.sharedRules == nil)

        var single = bundle
        single.format = SettingsBundle.modeFormat
        single.modes = [mode]
        store.importBundle(single, style: .add)
        #expect(store.modes.last?.sharedRules == nil)
    }

    @Test func oldExportsWithoutBuilderConfigMigrate() throws {
        let (settings, dir) = environment()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        var bundle = store.exportBundle()
        bundle.appearance?.menuBarConfig = nil
        bundle.appearance?.menuBar = "ring"
        bundle.modes = bundle.modes.map { var mode = $0; mode.menuBar = nil; mode.modules = nil; return mode } // as before profiles
        store.importBundle(bundle, style: .replace)
        #expect(settings.menuBarConfig == .migrated(from: .ring))
        #expect(store.exportBundle().appearance?.menuBar == "ring")
    }

    @Test func addImportedModesWithFreshIdsAndNames() throws {
        let (settings, dir) = environment()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(settings: settings, directory: dir)
        let mode = try #require(store.current)
        let bundle = try #require(store.exportMode(mode.id))
        #expect(bundle.format == SettingsBundle.modeFormat)
        #expect(bundle.general == nil)

        store.importBundle(bundle, style: .add)
        #expect(store.modes.count == 2)
        #expect(Set(store.modes.map(\.id)).count == 2)
        #expect(store.modes.last?.name == mode.name + " 2")
        #expect(store.currentID == mode.id)
    }

    @Test func aFileCannotNameAProfileOutsideTheFolder() throws {
        let json = #"""
        {"format": "aihubbar-settings", "version": 3, "exportedAt": "2026-10-30T00:00:00Z",
         "general": {"backgroundTimeLimitMinutes": 0, "telegramForBackground": false, "limitThresholds": [80], "limitAlertsToTelegram": false},
         "modes": [{"id": "../../evil", "name": "A"}, {"id": "ok-1", "name": "B"}, {"id": "ok-1", "name": "C"}],
         "enabled": ["../../evil", "ok-1"], "current": "../../evil"}
        """#
        let bundle = try #require(ProfileStore.decodeBundle(Data(json.utf8)))
        let ids = bundle.modes.map(\.id)
        #expect(ids.allSatisfy { $0.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil })
        #expect(Set(ids).count == 3, "a repeated id gets its own file too")
        #expect(ids[1] == "ok-1")
        #expect(bundle.current == ids[0] && bundle.enabled == [ids[0], "ok-1"], "the renamed profile stays current and on")
        #expect(bundle.general?.backgroundTimeLimitMinutes == 10)
    }

    @Test func rejectsForeignFilesAndToleratesUnknownBlocks() throws {
        #expect(ProfileStore.decodeBundle(Data(#"{"format": "other", "version": 1, "exportedAt": "2026-10-30T00:00:00Z", "modes": []}"#.utf8)) == nil)
        #expect(ProfileStore.decodeBundle(Data("garbage".utf8)) == nil)
        let json = #"""
        {"format": "aihubbar-mode", "version": 3, "exportedAt": "2026-10-30T00:00:00Z",
         "modes": [{"id": "x", "name": "Видео", "source": {"hologram": {}}, "calendar": "quantum", "futureBlock": 42}]}
        """#
        let bundle = try #require(ProfileStore.decodeBundle(Data(json.utf8)))
        let mode = try #require(bundle.modes.first)
        #expect(mode.name == "Видео")
        #expect(mode.source == .none)
        #expect(mode.calendar == .off)
        #expect(mode.showProjects)
    }

    @Test func missingFolders() {
        let mode = Profile(name: "X", source: .gitBuiltin(projects: "~/no-such-folder-\(UUID().uuidString)"))
        #expect(ProfileStore.missingFolders(mode).count == 1)
        #expect(PathText.tilde(NSHomeDirectory() + "/Projects") == "~/Projects")
        #expect(PathText.expand("~/Projects") == NSHomeDirectory() + "/Projects")
    }
}
