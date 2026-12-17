import Foundation
import Testing
@testable import AIHubBar

/// The Mac's general utilities are hidden for everyone (`Availability.macTools`, Oleh 2026-12-17): «Ресурсы Mac»,
/// «Не спать», «Быстрые переключатели», «Раскладка», «История буфера», «Заметки». Their data stays; one line brings
/// them back; only «Не спать» `whileClaudeWorks` lives on, as a switch in «Сессии».
@MainActor
struct MacToolsTests {
    static let tools: [ModuleKind] = [.resources, .keepAwake, .toggles, .layout, .clipboard, .notes]

    private func store(_ profile: String = Self.utilitiesProfile) throws -> (ProfileStore, AppSettings, URL) {
        let name = "aihubbar-mactools-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = AppSettings(defaults: defaults)
        let dir = FileManager.default.temporaryDirectory.appending(path: name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(profile.utf8).write(to: dir.appending(path: "m1.json"))
        let installed = (Self.tools + [.quickCommands]).map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        try Data(#"{"order": ["m1"], "enabled": ["m1"], "current": "m1", "installed": [\#(installed)], "off": ["notes"]}"#.utf8)
            .write(to: dir.appending(path: "state.json"))
        return (ProfileStore(settings: settings, directory: dir), settings, dir)
    }

    /// A profile made from the «Утилиты Mac» template: limits and sessions hidden, the Mac's tools shown.
    static let utilitiesProfile = #"""
    {"id": "m1", "name": "Утилиты", "calendar": "off", "showProjects": false, "modules": [
      {"kind": "limits", "shown": false}, {"kind": "sessions", "shown": false},
      {"kind": "resources", "shown": true, "metrics": ["cpu"]}, {"kind": "keepAwake", "shown": true},
      {"kind": "quickCommands", "shown": true}, {"kind": "toggles", "shown": true}, {"kind": "notes", "shown": true}]}
    """#

    // MARK: The gate

    @Test func theGateIgnoresBetas() {
        let beta = Availability.Beta()
        for on in [false, true] {
            beta.isOn = on
            #expect(Availability.macTools == Availability.Released.macTools, "beta \(on)")
        }
        #expect(!Availability.Released.macTools, "hidden in this build")
        #expect(Set(ModuleDefinition.all.filter(\.isMacTool).map(\.kind)) == Set(Self.tools))
        for kind in ModuleKind.allCases {
            #expect(kind.isWithdrawn(macTools: false) == Self.tools.contains(kind), "\(kind)")
            #expect(!kind.isWithdrawn(macTools: true), "\(kind)")
        }
    }

    @Test func hiddenModulesAreOffForBetaTestersToo() throws {
        let (modes, settings, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        for beta in [false, true] {
            settings.betaUpdates = beta
            for kind in Self.tools {
                #expect(!modes.isOn(kind) && modes.isSilenced(kind) && modes.isWithdrawn(kind), "\(kind), beta \(beta)")
                #expect(!ModuleSwitch.isOffered(kind, settings: settings, modes: modes) && !ModuleSwitch.canSwitch(kind, modes: modes))
            }
            #expect(modes.isOn(.quickCommands) && modes.isOn(.limits) && modes.isOn(.sessions))
        }
        #expect(SettingsPane(rawValue: "module.resources") == nil && SettingsPane(rawValue: "module.quickCommands") != nil)
    }

    @Test func aNotInstalledToolIsSilencedToo() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        modes.uninstall(.clipboard)
        #expect(modes.isSilenced(.clipboard), "its notifications and menu bar data drop")
        modes.showsMacTools = true
        #expect(!modes.isSilenced(.clipboard), "not installed: as before")
    }

    // MARK: Saved data

    @Test func theProfileKeepsItsHiddenModules() throws {
        let (modes, settings, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        let before = try #require(modes.current?.modules)
        // A change to the profile while the tools are hidden: they keep their places and their own choices.
        var changed = try #require(modes.current)
        changed.name = "Утилиты 2"
        modes.update(changed)
        #expect(modes.current?.modules == before)

        // Saved, read back, exported and imported: nothing dropped.
        let reloaded = ProfileStore(settings: settings, directory: dir)
        reloaded.showsMacTools = false
        #expect(reloaded.current?.modules == before)
        #expect(Set(reloaded.installedModules).isSuperset(of: Self.tools + [.quickCommands]))
        #expect(reloaded.switchedOff == [.notes])
        let bundle = try #require(ProfileStore.decodeBundle(ProfileStore.encode(reloaded.exportBundle())))
        #expect(bundle.modes.first?.modules == before)
        #expect(Set(bundle.installed ?? []).isSuperset(of: (Self.tools + [.quickCommands]).map(\.rawValue)) && bundle.off == ["notes"])
        let (target, _, targetDir) = try store(#"{"id": "m1", "name": "Пусто", "calendar": "off"}"#)
        defer { try? FileManager.default.removeItem(at: targetDir) }
        target.showsMacTools = false
        target.importBundle(bundle, style: .replace)
        #expect(target.current?.modules == before && target.switchedOff == [.notes])

        // The line flipped: everything as it was.
        target.showsMacTools = true
        #expect(target.isOn(.resources) && target.isOn(.keepAwake) && target.isOn(.toggles) && !target.isOn(.notes))
        #expect(target.panelModules == [.resources, .keepAwake, .quickCommands, .toggles])
    }

    @Test func aUtilitiesProfileStillOpensAPanel() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        #expect(modes.panelModules == [.limits, .sessions, .quickCommands], "limits and sessions come back on top")
        modes.setOn(.limits, false)
        #expect(modes.panelModules == [.sessions, .quickCommands], "switched off stays off")
    }

    @Test func anOrdinaryProfileIsLeftAsItIs() throws {
        let (modes, _, dir) = try store(#"{"id": "m1", "name": "Видео", "source": {"folders": {"_0": "~/Videos"}}, "calendar": "dates"}"#)
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        #expect(modes.panelModules == [.limits, .sessions, .upcoming, .projects])
    }

    // MARK: Templates and the assistant

    @Test func theUtilitiesTemplateIsNotOffered() throws {
        let utilities = try #require(ProfileTemplate.loadAll(language: .ru).first { $0.id == "utilities" })
        #expect(!utilities.isOffered(macTools: false) && utilities.isOffered(macTools: true))
        #expect(ProfileTemplate.loadAll(language: .ru).filter { $0.id != "utilities" }.allSatisfy { $0.isOffered(macTools: false) })
        var draft = AssistantDraft(firstLaunch: false, menuBar: .make(.limits), reminderHours: [24])
        draft.choose(utilities, macTools: false)
        #expect(draft.extraModules == [.quickCommands], "an old link to the template takes nothing hidden")
        let developer = try #require(ProfileTemplate.loadAll(language: .ru).first { $0.id == "developer" })
        draft.choose(developer, macTools: false)
        #expect(!draft.extraModules.contains(.keepAwake))
        draft.choose(developer, macTools: true)
        #expect(draft.extraModules.contains(.keepAwake))
    }

    // MARK: «Не спать»: the one rule left

    @Test func theRuleSurvivesOnlyWhereItWorked() {
        var rules = KeepAwakeRules()
        rules.whileClaudeWorks = true
        #expect(KeepAwakeRules.survivingRule(installed: true, switchedOff: false, rules: rules))
        #expect(!KeepAwakeRules.survivingRule(installed: false, switchedOff: false, rules: rules), "never installed")
        #expect(!KeepAwakeRules.survivingRule(installed: true, switchedOff: true, rules: rules), "switched off")
        rules.whileClaudeWorks = false
        #expect(!KeepAwakeRules.survivingRule(installed: true, switchedOff: false, rules: rules), "rule off")
    }

    @Test func theMigrationRunsOnce() throws {
        let (modes, settings, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        settings.keepAwakeRules.whileClaudeWorks = true
        KeepAwakeController.settleSurvivingRule(settings: settings, modes: modes)
        #expect(settings.awakeWhileClaudeWorks == true)
        settings.awakeWhileClaudeWorks = false
        KeepAwakeController.settleSurvivingRule(settings: settings, modes: modes)
        #expect(settings.awakeWhileClaudeWorks == false, "the person's own choice is kept")
        #expect(settings.keepAwakeRules.whileClaudeWorks, "the module's own rule is left as it was")

        let (fresh, freshSettings, freshDir) = try store()
        defer { try? FileManager.default.removeItem(at: freshDir) }
        fresh.uninstall(.keepAwake)
        freshSettings.keepAwakeRules.whileClaudeWorks = true
        fresh.showsMacTools = true
        KeepAwakeController.settleSurvivingRule(settings: freshSettings, modes: fresh)
        #expect(freshSettings.awakeWhileClaudeWorks == nil, "nothing to settle while the module shows")
        fresh.showsMacTools = false
        KeepAwakeController.settleSurvivingRule(settings: freshSettings, modes: fresh)
        #expect(freshSettings.awakeWhileClaudeWorks == false, "not installed: off")
    }

    @Test func onlyClaudeHoldsTheMacWhileHidden() {
        let name = "aihubbar-mactools-awake-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.keepAwakeRules.keepDisplayOn = true
        settings.keepAwakeRules.whileSeen = true
        let controller = KeepAwakeController(settings: settings, defaults: defaults)
        controller.isWithdrawn = { true }
        controller.isActive = { true }
        var working = false
        controller.claudeWorking = { working }
        controller.seen = { (paired: true, connected: true, tasks: true) }

        controller.holdManually(for: nil)
        #expect(controller.reason == nil && controller.manualUntil != nil, "a manual hold is kept but does not act")
        working = true
        controller.evaluate()
        #expect(controller.reason == nil, "the rule is off")
        settings.awakeWhileClaudeWorks = true
        controller.evaluate()
        #expect(controller.reason == .claude && !controller.holdsDisplay, "the system only, never the display")
        working = false
        controller.evaluate()
        #expect(controller.reason == nil)
        controller.stopManual()

        // The line flipped: the module's own rules again.
        controller.isWithdrawn = { false }
        controller.holdManually(for: nil)
        #expect(controller.reason == .manual(until: nil) && controller.holdsDisplay)
        controller.stopManual()
    }

    @Test func sleepTurnedOffByUsGoesBackOn() {
        // While hidden the lid is never held (`holding: false`), so sleep that AI Hub Bar turned off comes back on,
        // also at the first launch; sleep someone else turned off is left alone.
        let want = LidSleep.wanted(holding: false, lidRule: true, installed: true, onPower: true, battery: 100)
        #expect(!want)
        #expect(LidSleep.step(want: want, sleepDisabled: true, ours: true) == .enableSleep)
        #expect(LidSleep.step(want: want, sleepDisabled: true, ours: false) == .none)
        #expect(LidSleep.step(want: want, sleepDisabled: false, ours: true) == .none)
    }

    @Test func phonesAreToldNothingWhileHidden() {
        #expect(KeepAwakeRules.told(withdrawn: true, reason: .claude) == nil)
        #expect(KeepAwakeRules.told(withdrawn: false, reason: .claude) == true)
        #expect(KeepAwakeRules.told(withdrawn: false, reason: nil) == false)
    }

    // MARK: Lumen

    @Test func lumenIsNotOfferedTheMacsSwitches() {
        let tiles: [QuickToggle] = [.darkMode, .telegram, .notchIsland]
        #expect(CompanionAction.Switch.offered(tiles: tiles, macTools: false) == [.telegram, .island])
        #expect(CompanionAction.Switch.offered(tiles: [], macTools: false).isEmpty)
        #expect(CompanionAction.Switch.offered(tiles: tiles, macTools: true) == [.darkMode, .lockScreen, .displayOff, .telegram, .island])

        var known = CompanionAction.Known(projects: ["ClaudePult"], profiles: [], tasks: [], sessions: [], computers: [])
        known.switches = CompanionAction.Switch.offered(tiles: tiles, macTools: false)
        known.keepsAwake = false
        for (kind, target) in [("switch", "dark_mode on"), ("switch", "lock_screen"), ("switch", "display_off")] {
            #expect(CompanionAction.resolve(kind: kind, target: target, task: nil, known: known) == .failure(.noSwitch), "\(target)")
        }
        #expect(CompanionAction.resolve(kind: "keep_awake", target: "60", task: nil, known: known) == .failure(.unknown))
        #expect(CompanionAction.resolve(kind: "keep_awake", target: "off", task: nil, known: known) == .failure(.unknown))
        #expect(CompanionAction.resolve(kind: "switch", target: "telegram off", task: nil, known: known) == .success(.setSwitch(.telegram, on: false)))

        let prompt = CompanionTalk.prompt(question: "q", history: [], work: "w", name: "Люмен", language: "Russian", nonce: "N1", acts: known)
        let text = prompt.system + prompt.user
        for word in ["dark_mode", "lock_screen", "display_off", "keep_awake"] {
            #expect(!text.contains(word), "\(word)")
        }
        #expect(text.contains("telegram on") && text.contains("island on"))
    }

    @Test func lumensHelpSkipsHiddenTopics() {
        #expect(!HelpTopic.shown.contains(.layout) && !HelpTopic.shown.contains(.utilities))
        #expect(HelpTopic.shown.contains(.start) && HelpTopic.shown.contains(.companion))
        #expect(!NotchEventKind.offered.contains(.resources))
    }
}
