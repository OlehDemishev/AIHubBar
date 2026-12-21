import Foundation
import Testing
@testable import AIHubBar

/// What is not AI is hidden for everyone (`Availability.macTools`): the Mac's general utilities «Ресурсы Mac», «Не
/// спать», «Быстрые переключатели», «Раскладка», «История буфера», «Заметки» (Oleh, 2026-12-17), then «Быстрые
/// команды» and the menu bar's «Диск» (2026-12-21). Their data stays; one line brings them back; of «Не спать» only
/// `whileClaudeWorks` (a switch in «Сессии») and `whileSeen` live on.
@MainActor
struct MacToolsTests {
    static let tools: [ModuleKind] = [.resources, .keepAwake, .toggles, .layout, .clipboard, .notes]
    /// Every hidden module: the utilities and «Быстрые команды».
    static let hidden: [ModuleKind] = tools + [.quickCommands]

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
        #expect(Set(ModuleDefinition.all.filter(\.isMacTool).map(\.kind)) == Set(Self.hidden))
        for kind in ModuleKind.allCases {
            #expect(kind.isWithdrawn(macTools: false) == Self.hidden.contains(kind), "\(kind)")
            #expect(!kind.isWithdrawn(macTools: true), "\(kind)")
        }
        // The menu bar: a hidden module's elements, and «Диск», which belongs to no module.
        for kind in MenuBarElement.Kind.allCases {
            let hidden = kind == .disk || kind.module.map(Self.hidden.contains) == true
            #expect(kind.isWithdrawn(macTools: false) == hidden && !kind.isWithdrawn(macTools: true), "\(kind)")
        }
        #expect(MenuBarElement.Kind.withdrawn.contains(.disk) == !Availability.macTools)
    }

    @Test func hiddenModulesAreOffForBetaTestersToo() throws {
        let (modes, settings, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        for beta in [false, true] {
            settings.betaUpdates = beta
            for kind in Self.hidden {
                #expect(!modes.isOn(kind) && modes.isSilenced(kind) && modes.isWithdrawn(kind), "\(kind), beta \(beta)")
                #expect(!ModuleSwitch.isOffered(kind, settings: settings, modes: modes) && !ModuleSwitch.canSwitch(kind, modes: modes))
            }
            #expect(modes.isOn(.limits) && modes.isOn(.sessions))
        }
        #expect(SettingsPane(rawValue: "module.resources") == nil && SettingsPane(rawValue: "module.quickCommands") == nil)
        #expect(SettingsPane(rawValue: "module.limits") != nil)
        #expect(!SettingsPane.menuBar.keywords.contains(MenuBarElement.Kind.disk.title), "«Диск» is not searched for")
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
        #expect(modes.panelModules == [.limits, .sessions], "limits and sessions come back on top")
        modes.setOn(.limits, false)
        #expect(modes.panelModules == [.sessions], "switched off stays off")
    }

    @Test func aQuickCommandsProfileStillOpensAPanel() throws {
        let (modes, _, dir) = try store(#"{"id": "m1", "name": "Кнопки", "calendar": "off", "showProjects": false, "modules": [{"kind": "limits", "shown": false}, {"kind": "sessions", "shown": false}, {"kind": "quickCommands", "shown": true, "commands": ["a"]}]}"#)
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        #expect(modes.panelModules == [.limits, .sessions], "nothing but a hidden module: limits and sessions")
        #expect(modes.current?.module(.quickCommands)?.commands == ["a"], "its own choice is kept")
        modes.showsMacTools = true
        #expect(modes.panelModules == [.quickCommands], "the line flipped: as it was")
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
        #expect(draft.extraModules.isEmpty, "an old link to the template takes nothing hidden")
        draft.choose(utilities, macTools: true)
        #expect(draft.extraModules == [.resources, .keepAwake, .quickCommands, .toggles])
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

    @Test func claudeAndTheSeenRuleHoldTheMacWhileHidden() {
        let name = "aihubbar-mactools-awake-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.keepAwakeRules.keepDisplayOn = true
        settings.keepAwakeRules.whileOnPower = true
        settings.keepAwakeRules.whileExternalDisplay = true
        let controller = KeepAwakeController(settings: settings, defaults: defaults)
        controller.isWithdrawn = { true }
        controller.isActive = { true }
        var working = false
        var seen = (paired: false, connected: false, tasks: false)
        controller.claudeWorking = { working }
        controller.seen = { seen }

        controller.holdManually(for: nil)
        #expect(controller.reason == nil && controller.manualUntil != nil, "a manual hold is kept but does not act; power and display neither")
        working = true
        controller.evaluate()
        #expect(controller.reason == nil, "«пока работает Claude» is off")
        settings.awakeWhileClaudeWorks = true
        controller.evaluate()
        #expect(controller.reason == .claude && !controller.holdsDisplay, "the system only, never the display")
        working = false

        // `whileSeen` («Компьютеры») holds as with the module off: a paired computer connected, or tasks running.
        seen = (paired: true, connected: true, tasks: false)
        controller.evaluate()
        #expect(controller.reason == .device && !controller.holdsDisplay)
        seen = (paired: true, connected: false, tasks: true)
        controller.evaluate()
        #expect(controller.reason == .tasks)
        seen = (paired: false, connected: true, tasks: true)
        controller.evaluate()
        #expect(controller.reason == nil, "nothing paired: nobody needs to reach it")
        seen = (paired: true, connected: true, tasks: true)
        settings.keepAwakeRules.whileSeen = false
        controller.evaluate()
        #expect(controller.reason == nil, "its switch off")
        controller.stopManual()

        // The line flipped: the module's own rules again.
        controller.isWithdrawn = { false }
        controller.holdManually(for: nil)
        #expect(controller.reason == .manual(until: nil) && controller.holdsDisplay)
        controller.stopManual()
    }

    @Test func theHiddenReasonsInOrder() {
        #expect(KeepAwakeRules.withdrawnReason(ruleOn: true, claudeWorking: true, seen: .device) == .claude)
        #expect(KeepAwakeRules.withdrawnReason(ruleOn: false, claudeWorking: true, seen: .tasks) == .tasks)
        #expect(KeepAwakeRules.withdrawnReason(ruleOn: true, claudeWorking: false, seen: nil) == nil)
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

    // MARK: The services

    @Test func hiddenServicesNeverStart() async throws {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "aihubbar-mactools-monitor-\(UUID().uuidString)")!)
        let monitor = SystemMonitor(settings: settings)
        monitor.isWithdrawn = { true }
        monitor.isActive = { true }
        monitor.start()
        monitor.isPanelOpen = true // the panel opening is a second way in
        #expect(!monitor.isRunning)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(monitor.snapshot == nil, "nothing sampled")
        monitor.isPanelOpen = false

        let clipboard = ClipboardHistory(settings: settings)
        clipboard.isWithdrawn = { true }
        clipboard.isActive = { true }
        clipboard.start()
        let layout = LayoutSwitcher(settings: settings)
        layout.isWithdrawn = { true }
        layout.isActive = { true }
        layout.start()
        #expect(!clipboard.isRunning && !layout.isRunning, "no polling, no event tap")
        monitor.isWithdrawn = { false }
        monitor.isActive = { false }
        monitor.start()
        #expect(monitor.isRunning, "shown again: it starts")
    }

    // MARK: The menu bar

    @Test func reorderingKeepsHiddenElements() {
        var config = MenuBarConfig.make(.limits)
        config.set(.cpu) { $0.enabled = true }
        config.set(.keepAwake) { $0.enabled = true }
        config.addDivider(.bar, after: .cpu)
        config.addDivider(.bar, after: .session)
        let before = config
        let hidden: Set<MenuBarElement.Kind> = [.cpu, .memory, .keepAwake]
        let chips = config.arranged(hiding: hidden)
        #expect(!chips.contains(.element(.cpu)) && !chips.contains(.element(.keepAwake)))
        #expect(!chips.contains { if case let .divider(d) = $0 { d.after == .cpu } else { false } }, "its divider hides with it")

        // Swap the first two chips, as «Правее» does.
        var order = chips
        order.swapAt(0, 1)
        config.arrange(order)
        let enabled = config.elements.filter(\.enabled).map(\.kind)
        #expect(Set(enabled) == Set(before.elements.filter(\.enabled).map(\.kind)), "nothing lost")
        #expect(enabled.count == Set(enabled).count, "nothing twice")
        #expect(config.elements.count == MenuBarElement.Kind.allCases.count)
        for kind in hidden {
            #expect(config.elements.firstIndex { $0.kind == kind } == before.elements.firstIndex { $0.kind == kind }, "\(kind) in place")
        }
        #expect(config.dividers.contains { $0.after == .cpu } && config.dividers.count == 2)
        #expect(config.arranged(hiding: hidden) == order, "the chips as arranged")
        #expect(config.arranged().contains(.element(.cpu)) && config.arranged().contains(.element(.keepAwake)), "the flag flipped: back")

        // A ready-made set leaves them as they were.
        config.takeElements(of: .minimum, keeping: hidden)
        #expect(config.element(.cpu).enabled && config.element(.keepAwake).enabled && !config.element(.memory).enabled)
        config.takeElements(of: .minimum)
        #expect(!config.element(.cpu).enabled)
    }

    @Test func previewsDrawNoHiddenElements() {
        var config = MenuBarConfig.make(.everything)
        config.set(.cpu) { $0.enabled = true }
        #expect(config.drawn.element(.cpu).enabled == Availability.macTools)
        #expect(config.drawn.element(.keepAwake).enabled == (Availability.macTools && config.element(.keepAwake).enabled))
        #expect(config.drawn.element(.disk).enabled == Availability.macTools, "«Диск» as well")
        #expect(config.element(.cpu).enabled && config.element(.disk).enabled, "only drawn so")
        let menuBarItem = config.hiding([.disk])
        #expect(!menuBarItem.element(.disk).enabled && menuBarItem.element(.session).enabled == config.element(.session).enabled)
        var data = MenuBarData.sample
        data.diskFreeBytes = 1_000_000_000
        #expect(!MenuBarComposer.accessibilityText(menuBarItem, data).contains("свободно"), "nor in the tooltip")
    }

    @Test func aHiddenElementsDividerIsNotDrawn() {
        var config = MenuBarConfig.make(.minimum)
        config.set(.disk) { $0.enabled = true }
        config.set(.mode) { $0.enabled = true; $0.showName = true }
        config.addDivider(.chevron, after: .disk)
        config.addDivider(.slash, after: .icon)
        var switchedOff = config
        switchedOff.set(.disk) { $0.enabled = false }
        #expect(MenuBarComposer.strip(switchedOff, .sample).contains(.divider(.chevron)), "an element merely off still draws its divider")
        let drawn = config.hiding([.disk, .cpu])
        let pieces = MenuBarComposer.strip(drawn, .sample)
        #expect(!pieces.contains(.divider(.chevron)), "the divider after «Диск» goes with it")
        #expect(drawn.dividers.map(\.style) == [.slash], "the others stay")
        #expect(config.dividers.count == 2, "the saved config keeps it")
    }

    @Test func theDiskElementKeepsItsPlace() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        var config = MenuBarConfig.make(.limits)
        config.set(.disk) { $0.enabled = true; $0.diskBelowGB = 7 }
        config.addDivider(.bar, after: .disk)
        let before = config
        let hidden = modes.withdrawnElements
        #expect(hidden.contains(.disk) && hidden.contains(.cpu) && !hidden.contains(.session) && !hidden.contains(.icon))
        let chips = config.arranged(hiding: hidden)
        #expect(!chips.contains(.element(.disk)))
        #expect(!chips.contains { if case let .divider(d) = $0 { d.after == .disk } else { false } }, "its divider hides with it")

        // Reordered: «Диск» stays where it was, switched on, with its threshold and divider.
        var order = chips
        order.swapAt(0, 1)
        config.arrange(order)
        #expect(config.elements.firstIndex { $0.kind == .disk } == before.elements.firstIndex { $0.kind == .disk })
        #expect(config.element(.disk).enabled && config.element(.disk).diskBelowGB == 7)
        #expect(config.dividers.contains { $0.after == .disk })

        // A ready-made set leaves it as it was; the saved config round-trips.
        config.takeElements(of: .minimum, keeping: hidden)
        #expect(config.element(.disk).enabled && config.element(.disk).diskBelowGB == 7)
        let decoded = try JSONDecoder().decode(MenuBarConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.element(.disk) == config.element(.disk))

        modes.showsMacTools = true
        #expect(modes.withdrawnElements.isEmpty, "the line flipped: back")
        #expect(config.arranged(hiding: modes.withdrawnElements).contains(.element(.disk)))
    }

    @Test func settingsSayWhatThePanelShows() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        modes.showsMacTools = false
        let shown = try #require(modes.current).moduleList.filter(\.shown).map(\.kind)
        #expect(modes.panelModules(shown: shown) == modes.panelModules)
        #expect(modes.panelModules(shown: shown) == [.limits, .sessions], "not «Панель пуста»")
    }

    // MARK: Quick commands

    @Test func hiddenQuickCommandsRegisterNoHotKeys() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "aihubbar-mactools-keys-\(UUID().uuidString)")!)
        settings.quickCommands = [QuickCommand(id: "a", title: "A", kind: .script, value: "true",
                                               hotKey: KeyCombo(keyCode: 40, modifiers: UInt32(0x1000 | 0x0800)))]
        var registered: [[String]] = []
        let hotKeys = CommandHotKeys(settings: settings, isInstalled: { true }) { keys in
            registered.append(keys.map(\.command))
            return []
        }
        #expect(!hotKeys.isWithdrawn() == Availability.macTools, "hidden by default, whoever made it")
        hotKeys.isWithdrawn = { true }
        hotKeys.refresh()
        #expect(registered.last == [] && hotKeys.registered.isEmpty && hotKeys.problems.isEmpty, "installed and on, yet no key")
        hotKeys.isWithdrawn = { false }
        hotKeys.refresh()
        #expect(registered.last == ["a"] && settings.quickCommands.first?.hotKey != nil, "the line flipped: its key is back")
    }

    @Test func searchFindsNoHiddenQuickCommands() throws {
        let (modes, _, dir) = try store()
        defer { try? FileManager.default.removeItem(at: dir) }
        let commands = [QuickCommand(id: "q", title: "Загрузки", kind: .open, value: "~/Downloads")]
        modes.showsMacTools = false
        let hidden = PanelSearch.quickCommands(commands, modes: modes)
        #expect(hidden.isEmpty)
        #expect(PanelSearch.results("загр", sessions: [], projects: [], quickCommands: hidden).isEmpty)
        modes.showsMacTools = true
        #expect(PanelSearch.quickCommands(commands, modes: modes).map(\.id) == ["q"])
    }

    @Test func anOldShortcutRunsNoQuickCommand() {
        #expect(RunQuickCommandIntent.isDiscoverable == Availability.macTools)
        #expect(RunQuickCommandIntent.refusal(withdrawn: true) == "Модуль «Быстрые команды» выключен")
        #expect(RunQuickCommandIntent.refusal(withdrawn: false) == nil)
    }

    @Test func commandResultsKeepAPage() {
        // Results of a profile's commands («Готово: …») are AI's: their frequency is set in «Проекты» too.
        #expect(NotificationKind.of(.projects) == [.pullRequests, .commands])
        #expect(NotificationKind.commands.module == nil, "nobody's: «Проекты» switched off doesn't silence them")
        #expect(ModuleKind.allCases.contains { !$0.isWithdrawn(macTools: false) && NotificationKind.of($0).contains(.commands) })
        #expect(NotificationKind.commands.title.contains("быстрые") == Availability.macTools)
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
