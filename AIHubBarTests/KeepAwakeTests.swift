import Foundation
import Testing
@testable import AIHubBar

/// SPEC-profiles stage 5: «Не спать».
struct KeepAwakeTests {
    typealias Situation = KeepAwakeRules.Situation

    @Test func rulesInOrder() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var rules = KeepAwakeRules()
        #expect(rules.whileClaudeWorks && !rules.whileOnPower && !rules.keepDisplayOn, "only «пока работает Claude» is on by default")
        #expect(rules.reason(manualUntil: nil, situation: Situation(), now: now) == nil)
        #expect(rules.reason(manualUntil: nil, situation: Situation(claudeWorking: true), now: now) == .claude)
        #expect(rules.reason(manualUntil: nil, situation: Situation(onPower: true, externalDisplay: true), now: now) == nil, "rules that are off")

        rules.whileOnPower = true
        rules.whileExternalDisplay = true
        rules.whileApps = [.init(bundleID: "com.apple.FinalCut", name: "Final Cut Pro")]
        #expect(rules.reason(manualUntil: nil, situation: Situation(onPower: true), now: now) == .power)
        #expect(rules.reason(manualUntil: nil, situation: Situation(externalDisplay: true), now: now) == .display)
        #expect(rules.reason(manualUntil: nil, situation: Situation(runningApps: ["com.apple.FinalCut"]), now: now) == .app("Final Cut Pro"))

        // A manual hold comes first; a timed one ends by itself.
        #expect(rules.reason(manualUntil: .some(nil), situation: Situation(claudeWorking: true), now: now) == .manual(until: nil))
        let until = now.addingTimeInterval(60)
        #expect(rules.reason(manualUntil: .some(until), situation: Situation(), now: now) == .manual(until: until))
        #expect(rules.reason(manualUntil: .some(until), situation: Situation(), now: until.addingTimeInterval(1)) == nil)
    }

    @Test func oldSettingsDecode() throws {
        let rules = try JSONDecoder().decode(KeepAwakeRules.self, from: Data(#"{"whileOnPower": true, "future": 1}"#.utf8))
        #expect(rules.whileOnPower && rules.whileClaudeWorks && rules.whileApps.isEmpty)
        #expect(rules.whileSeen, "a Mac others see stays awake for them by default, also after an update")
    }

    /// A Mac phones or other computers see (SPEC-computers-relay stage 2): awake while one is connected or tasks run;
    /// nothing for a Mac nobody is paired with.
    @Test @MainActor func aMacOthersSeeStaysAwakeForThem() {
        var rules = KeepAwakeRules()
        rules.whileClaudeWorks = false
        #expect(rules.reason(manualUntil: nil, situation: Situation(deviceConnected: true, tasksRunning: true)) == nil, "nobody is paired")
        #expect(rules.reason(manualUntil: nil, situation: Situation(seen: true)) == nil, "paired, but nothing connected or running")
        #expect(rules.reason(manualUntil: nil, situation: Situation(seen: true, deviceConnected: true)) == .device)
        #expect(rules.reason(manualUntil: nil, situation: Situation(seen: true, tasksRunning: true)) == .tasks)
        // The one rule that holds with the module off.
        #expect(rules.seenReason(Situation(seen: true, deviceConnected: true)) == .device)
        rules.whileSeen = false
        #expect(rules.reason(manualUntil: nil, situation: Situation(seen: true, deviceConnected: true, tasksRunning: true)) == nil)
        #expect(rules.seenReason(Situation(seen: true, deviceConnected: true)) == nil)
        // «Пока работает Claude» names the reason first when both hold.
        rules = KeepAwakeRules()
        #expect(rules.reason(manualUntil: nil, situation: Situation(claudeWorking: true, seen: true, deviceConnected: true)) == .claude)
        #expect(KeepAwakeText.status(.device) != KeepAwakeText.status(.tasks))
    }

    @Test @MainActor func statusText() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(KeepAwakeText.status(.manual(until: now.addingTimeInterval(47 * 60 + 10)), now: now).contains("47"))
        #expect(KeepAwakeText.status(.app("Xcode")).contains("Xcode"))
    }

    @Test func menuBarCup() {
        var config = MenuBarConfig.make(.minimum)
        config.set(.icon) { $0.enabled = false }
        config.set(.keepAwake) { $0.enabled = true }
        var data = MenuBarData()
        #expect(MenuBarComposer.groups(config, data) == [[.symbol("sparkle")]], "nothing while the switch is off")
        data.keepingAwake = true
        #expect(MenuBarComposer.groups(config, data) == [[.symbol("sparkle")]], "a rule alone doesn't light it")
        data.keepAwakeSwitchedOn = true
        #expect(MenuBarComposer.groups(config, data) == [[.tintedSymbol("cup.and.saucer.fill", .warning)]])
        config.colored = false
        #expect(MenuBarComposer.groups(config, data) == [[.tintedSymbol("cup.and.saucer.fill", .label)]], "the fill alone tells it then")
    }

    @Test func developersGetItByDefault() throws {
        var draft = AssistantDraft(firstLaunch: false, menuBar: .make(.limits), reminderHours: [24])
        let developer = try #require(ProfileTemplate.loadAll(language: .ru).first { $0.id == "developer" })
        draft.choose(developer, macTools: true)
        #expect(draft.hasModule(.keepAwake))
        draft.choose(nil)
        #expect(!draft.hasModule(.keepAwake), "other templates leave it to the person")
    }
}

@MainActor
struct KeepAwakeControllerTests {
    @Test func nothingWithoutTheModule() {
        let name = "aihubbar-keepawake-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = KeepAwakeController(settings: AppSettings(defaults: defaults), defaults: defaults)
        controller.claudeWorking = { true }
        controller.holdManually(for: nil)
        #expect(controller.reason == nil && controller.manualUntil == nil, "not installed: nothing is held")
    }

    @Test func theDisplayIsHeldOnlyWithItsSwitch() {
        let name = "aihubbar-keepawake-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        let controller = KeepAwakeController(settings: settings, defaults: defaults)
        controller.isActive = { true }
        controller.holdManually(for: nil)
        #expect(controller.reason == .manual(until: nil) && !controller.holdsDisplay, "the system alone by default")
        controller.setKeepDisplayOn(true)
        #expect(settings.keepAwakeRules.keepDisplayOn && controller.holdsDisplay, "taken at once, not at the next look")
        controller.setKeepDisplayOn(false)
        #expect(!controller.holdsDisplay)
        controller.setKeepDisplayOn(true)
        controller.stopManual()
        #expect(controller.reason == nil && !controller.holdsDisplay, "nothing holds: the display goes off as usual")
    }
}

struct LidSleepTests {
    @Test func ruleAllowsOnlyPmsetDisablesleep() {
        #expect(LidSleep.rule(user: "oleh") == "oleh ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n")
        #expect(LidSleep.rule(user: "") == nil)
        #expect(LidSleep.rule(user: "a b") == nil)
        #expect(LidSleep.rule(user: "x ALL=(ALL) ALL") == nil)
        #expect(LidSleep.rule(user: "olé") == nil)
    }

    @Test func wantedOnlyWhileHoldingWithPermission() {
        #expect(LidSleep.wanted(holding: true, lidRule: true, installed: true, onPower: false, battery: 80))
        #expect(!LidSleep.wanted(holding: false, lidRule: true, installed: true, onPower: true, battery: 80))
        #expect(!LidSleep.wanted(holding: true, lidRule: false, installed: true, onPower: true, battery: 80))
        #expect(!LidSleep.wanted(holding: true, lidRule: true, installed: false, onPower: true, battery: 80))
        // Low battery lets go, unless charging.
        #expect(!LidSleep.wanted(holding: true, lidRule: true, installed: true, onPower: false, battery: 19))
        #expect(LidSleep.wanted(holding: true, lidRule: true, installed: true, onPower: true, battery: 5))
        #expect(LidSleep.wanted(holding: true, lidRule: true, installed: true, onPower: true, battery: nil))
        // A Mac without a lid never needs it.
        #expect(!LidSleep.wanted(holding: true, lidRule: true, installed: true, onPower: true, battery: nil, hasLid: false))
    }

    @Test func undoesOnlyItsOwnChange() {
        #expect(LidSleep.step(want: true, sleepDisabled: false, ours: false) == .disableSleep)
        #expect(LidSleep.step(want: true, sleepDisabled: true, ours: false) == .none)
        #expect(LidSleep.step(want: false, sleepDisabled: true, ours: true) == .enableSleep)
        // Turned off by another app (or by hand): left alone.
        #expect(LidSleep.step(want: false, sleepDisabled: true, ours: false) == .none)
        #expect(LidSleep.step(want: false, sleepDisabled: false, ours: true) == .none)
    }

    @Test func readsPmset() {
        #expect(LidSleep.sleepDisabled(in: "System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n sleep 1"))
        #expect(!LidSleep.sleepDisabled(in: "System-wide power settings:\n SleepDisabled\t\t0\n"))
        #expect(!LidSleep.sleepDisabled(in: " sleep                1 (sleep prevented by powerd)"))
    }

    @Test func oldRulesHaveNoLid() throws {
        let rules = try JSONDecoder().decode(KeepAwakeRules.self, from: Data(#"{"whileOnPower":true}"#.utf8))
        #expect(!rules.lidClosed)
        var lid = KeepAwakeRules()
        lid.lidClosed = true
        #expect(try JSONDecoder().decode(KeepAwakeRules.self, from: JSONEncoder().encode(lid)).lidClosed)
    }

    @Test func theManualHoldSurvivesARestart() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(KeepAwakeManualHold.stored(nil) == nil)
        #expect(KeepAwakeManualHold.stored(.some(nil)) == -1)
        #expect(KeepAwakeManualHold.stored(.some(now)) == 1_000_000)
        #expect(KeepAwakeManualHold.manual(nil, now: now) == nil)
        #expect(KeepAwakeManualHold.manual(-1, now: now) == .some(nil), "«до выключения» stays until switched off")
        #expect(KeepAwakeManualHold.manual(1_000_600, now: now) == .some(now.addingTimeInterval(600)))
        #expect(KeepAwakeManualHold.manual(999_000, now: now) == nil, "a hold that ran out while the app was closed is gone")

        let name = "keep-awake-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        KeepAwakeManualHold.save(.some(nil), to: defaults)
        #expect(KeepAwakeManualHold.load(from: defaults, now: now) == .some(nil))
        KeepAwakeManualHold.save(nil, to: defaults)
        #expect(defaults.object(forKey: KeepAwakeManualHold.key) == nil)
    }
}
