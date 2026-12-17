import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation

/// «Не спать» rules (SPEC-profiles §4.2): any rule that holds keeps the Mac awake. Stored in UserDefaults.
struct KeepAwakeRules: Codable, Equatable, Sendable {
    struct App: Codable, Equatable, Hashable, Sendable {
        var bundleID: String
        var name: String
    }

    /// While a Claude Code session or a background run is working.
    var whileClaudeWorks = true
    /// On a Mac that phones or other computers see (SPEC-computers-relay stage 2): while one of them is connected or
    /// background tasks run — asleep, it can't be reached from anywhere (Wake on LAN doesn't cross the relay). Holds
    /// even with the «Не спать» module off, and while the module is hidden (`Availability.macTools`; Oleh, 2026-12-17).
    var whileSeen = true
    var whileOnPower = false
    var whileExternalDisplay = false
    var whileApps: [App] = []
    /// Keep the display on too, not only the system.
    var keepDisplayOn = false
    /// Also with the lid closed (`LidSleep`; needs the administrator's permission once).
    var lidClosed = false

    enum CodingKeys: String, CodingKey { case whileClaudeWorks, whileSeen, whileOnPower, whileExternalDisplay, whileApps, keepDisplayOn, lidClosed }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        whileClaudeWorks = (try? c.decodeIfPresent(Bool.self, forKey: .whileClaudeWorks)) ?? true
        whileSeen = (try? c.decodeIfPresent(Bool.self, forKey: .whileSeen)) ?? true
        whileOnPower = (try? c.decodeIfPresent(Bool.self, forKey: .whileOnPower)) ?? false
        whileExternalDisplay = (try? c.decodeIfPresent(Bool.self, forKey: .whileExternalDisplay)) ?? false
        whileApps = (try? c.decodeIfPresent([App].self, forKey: .whileApps)) ?? []
        keepDisplayOn = (try? c.decodeIfPresent(Bool.self, forKey: .keepDisplayOn)) ?? false
        lidClosed = (try? c.decodeIfPresent(Bool.self, forKey: .lidClosed)) ?? false
    }

    /// What is around right now, as the rules see it.
    struct Situation: Equatable, Sendable {
        var claudeWorking = false
        /// Phones or other computers are paired with this Mac.
        var seen = false
        /// One of them is connected right now.
        var deviceConnected = false
        var tasksRunning = false
        var onPower = false
        var externalDisplay = false
        var runningApps: Set<String> = []
    }

    /// Why the Mac is held awake, or nil. A manual hold comes first; then the rules in the order they're listed.
    enum Reason: Equatable, Sendable {
        case manual(until: Date?)
        case claude
        case device
        case tasks
        case power
        case display
        case app(String)
    }

    func reason(manualUntil: Date??, situation: Situation, now: Date = .now) -> Reason? {
        if let manual = manualUntil, manual.map({ $0 > now }) ?? true { return .manual(until: manual) }
        if whileClaudeWorks, situation.claudeWorking { return .claude }
        if let seen = seenReason(situation) { return seen }
        if whileOnPower, situation.onPower { return .power }
        if whileExternalDisplay, situation.externalDisplay { return .display }
        if let app = whileApps.first(where: { situation.runningApps.contains($0.bundleID) }) { return .app(app.name) }
        return nil
    }

    /// The rule for a Mac that others see, alone: the one that holds with the module off.
    func seenReason(_ situation: Situation) -> Reason? {
        guard whileSeen, situation.seen else { return nil }
        if situation.deviceConnected { return .device }
        if situation.tasksRunning { return .tasks }
        return nil
    }

    /// «Не спать» hidden (`Availability.macTools`): «пока работает Claude» lives on as a switch in «Сессии агентов».
    /// At the first launch with it hidden it is on only for whoever it held awake before: the module installed, not
    /// switched off, the rule on. Nobody's Mac starts staying awake by surprise.
    static func survivingRule(installed: Bool, switchedOff: Bool, rules: KeepAwakeRules) -> Bool {
        installed && !switchedOff && rules.whileClaudeWorks
    }

    /// The two rules that hold while the module is hidden: «пока работает Claude» (`ruleOn`, its switch in
    /// «Сессии агентов») and the one for a Mac others see (`seen`, `seenReason`), as with the module off.
    static func withdrawnReason(ruleOn: Bool, claudeWorking: Bool, seen: Reason?) -> Reason? {
        ruleOn && claudeWorking ? .claude : seen
    }
}

/// The manual hold as it is kept in the defaults: −1 — until switched off, a time — until then.
enum KeepAwakeManualHold {
    static let key = "keepAwakeManualHold"

    static func stored(_ manual: Date??) -> Double? {
        guard let manual else { return nil }
        return manual.map(\.timeIntervalSince1970) ?? -1
    }

    /// A hold whose time has passed while the app was closed is gone.
    static func manual(_ stored: Double?, now: Date = .now) -> Date?? {
        guard let stored else { return nil }
        if stored < 0 { return .some(nil) }
        let until = Date(timeIntervalSince1970: stored)
        return until > now ? .some(until) : nil
    }

    static func save(_ manual: Date??, to defaults: UserDefaults) {
        if let value = stored(manual) { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    static func load(from defaults: UserDefaults, now: Date = .now) -> Date?? {
        manual(defaults.object(forKey: key) as? Double, now: now)
    }
}

/// Holds the Mac awake through a power assertion while a rule says so. Nothing in System Settings changes; when no
/// rule holds, the assertion is released and the Mac sleeps as usual. Only while «Не спать» is installed.
@MainActor
@Observable
final class KeepAwakeController {
    private(set) var reason: KeepAwakeRules.Reason?
    /// A manual hold: `.some(nil)` = until switched off, `.some(date)` = until then, nil = none.
    private(set) var manualUntil: Date?? {
        // Kept across restarts: an update or a relaunch used to switch «Не спать» off without a word.
        didSet { KeepAwakeManualHold.save(manualUntil, to: defaults) }
    }
    /// Set by the app: whether «Не спать» is installed, and whether Claude is working right now.
    var isActive: () -> Bool = { false }
    /// Set by the app: «Не спать» is hidden for everyone (`Availability.macTools`). Then only two rules hold the Mac:
    /// «пока работает Claude», switched in «Сессии агентов» (`AppSettings.awakeWhileClaudeWorks`), and `whileSeen`; the
    /// manual hold and the other rules keep their stored values and do nothing.
    var isWithdrawn: () -> Bool = { false }
    var claudeWorking: () -> Bool = { false }
    /// Set by the app: whether phones or other computers are paired, one is connected now, background tasks run.
    var seen: () -> (paired: Bool, connected: Bool, tasks: Bool) = { (false, false, false) }
    /// Sleep is off with the lid closed while a rule holds (`LidSleep`).
    private(set) var lidHeld = false
    private(set) var lidInstalled = LidSleep.isInstalled
    private var lidBusy = false

    private let settings: AppSettings
    private let defaults: UserDefaults
    private var systemAssertion: IOPMAssertionID?
    private var displayAssertion: IOPMAssertionID?
    private var loop: Task<Void, Never>?

    init(settings: AppSettings, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.defaults = defaults
        manualUntil = KeepAwakeManualHold.load(from: defaults)
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            // The sessions are read at launch; the first look waits for them.
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                guard let self else { return }
                evaluate()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// «на 15 мин», «на 1 ч», «до выключения» (nil).
    func holdManually(for duration: TimeInterval?) {
        manualUntil = .some(duration.map { Date.now.addingTimeInterval($0) })
        evaluate()
    }

    func stopManual() {
        manualUntil = nil
        evaluate()
    }

    /// «Не гасить и экран» from the panel: taken or released at once, not at the next look.
    func setKeepDisplayOn(_ on: Bool) {
        settings.keepAwakeRules.keepDisplayOn = on
        evaluate()
    }

    /// Whether the display is held on right now, not only the system.
    var holdsDisplay: Bool { displayAssertion != nil }

    func evaluate() {
        let seen = seen()
        if isWithdrawn() {
            let seenReason = settings.keepAwakeRules.seenReason(.init(seen: seen.paired, deviceConnected: seen.connected, tasksRunning: seen.tasks))
            apply(KeepAwakeRules.withdrawnReason(ruleOn: settings.awakeWhileClaudeWorks ?? false, claudeWorking: claudeWorking(),
                                                 seen: seenReason),
                  keepDisplayOn: false)
            releaseLid()
            return
        }
        guard isActive() else {
            manualUntil = nil
            // A Mac others reach stays reachable with the module off, through this one rule.
            apply(settings.keepAwakeRules.seenReason(.init(seen: seen.paired, deviceConnected: seen.connected, tasksRunning: seen.tasks)))
            updateLid(holding: false, onPower: true)
            return
        }
        if let manual = manualUntil, let until = manual, until <= .now { manualUntil = nil }
        let situation = KeepAwakeRules.Situation(
            claudeWorking: claudeWorking(),
            seen: seen.paired,
            deviceConnected: seen.connected,
            tasksRunning: seen.tasks,
            onPower: Self.onPower(),
            externalDisplay: Self.externalDisplay(),
            runningApps: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        )
        apply(settings.keepAwakeRules.reason(manualUntil: manualUntil, situation: situation))
        updateLid(holding: reason != nil, onPower: situation.onPower)
    }

    /// While «Не спать» is hidden the lid is never held. Sleep that AI Hub Bar turned off goes back on (at the first
    /// launch too); otherwise nothing is read — no battery, no permission file — every 15 s.
    private func releaseLid() {
        lidHeld = false
        guard LidSleep.ours else { return }
        updateLid(holding: false, onPower: true)
    }

    /// Whether the lid permission is there, read again: for «Сессии агентов», where it can be removed.
    func refreshLidInstalled() {
        lidInstalled = LidSleep.isInstalled
    }

    /// Runs `pmset` only while the lid hold is wanted or was set by AI Hub Bar; otherwise nothing to do.
    private func updateLid(holding: Bool, onPower: Bool) {
        lidInstalled = LidSleep.isInstalled
        let want = LidSleep.wanted(holding: holding, lidRule: settings.keepAwakeRules.lidClosed, installed: lidInstalled,
                                   onPower: onPower, battery: SystemSampler.battery()?.percent, hasLid: LidSleep.hasLid)
        guard want || LidSleep.ours else {
            lidHeld = false
            return
        }
        guard !lidBusy else { return }
        lidBusy = true
        Task {
            defer { lidBusy = false }
            var disabled = await LidSleep.systemSleepDisabled()
            switch LidSleep.step(want: want, sleepDisabled: disabled, ours: LidSleep.ours) {
            case .disableSleep:
                if await LidSleep.setSleepDisabled(true) {
                    LidSleep.ours = true
                    disabled = true
                    AppLog.info("Keep awake: sleep off with the lid closed")
                }
            case .enableSleep:
                if await LidSleep.setSleepDisabled(false) {
                    LidSleep.ours = false
                    disabled = false
                    AppLog.info("Keep awake: sleep back on with the lid closed")
                }
            case .none:
                // Someone else turned sleep back on: nothing of ours is left to undo.
                if !disabled { LidSleep.ours = false }
            }
            lidHeld = want && disabled
        }
    }

    func installLidPermission() async -> LidSleep.AdminResult {
        let result = await LidSleep.install()
        lidInstalled = LidSleep.isInstalled
        evaluate()
        return result
    }

    /// Sleep goes back on first (while the rule still allows it), then the rule is removed.
    func removeLidPermission() async -> LidSleep.AdminResult {
        if LidSleep.ours, await LidSleep.setSleepDisabled(false) { LidSleep.ours = false }
        lidHeld = false
        let result = await LidSleep.uninstall()
        lidInstalled = LidSleep.isInstalled
        return result
    }

    /// «Не спать» hidden: «пока работает Claude» is decided once, at the first launch with it hidden.
    static func settleSurvivingRule(settings: AppSettings, modes: ProfileStore) {
        guard modes.isWithdrawn(.keepAwake), settings.awakeWhileClaudeWorks == nil else { return }
        settings.awakeWhileClaudeWorks = KeepAwakeRules.survivingRule(installed: modes.installedModules.contains(.keepAwake),
                                                                      switchedOff: modes.switchedOff.contains(.keepAwake),
                                                                      rules: settings.keepAwakeRules)
    }

    /// On quit: sleep back on if AI Hub Bar turned it off.
    func releaseOnQuit() {
        if LidSleep.ours { LidSleep.enableSleepNow() }
    }

    private func apply(_ newReason: KeepAwakeRules.Reason?) {
        apply(newReason, keepDisplayOn: settings.keepAwakeRules.keepDisplayOn)
    }

    private func apply(_ newReason: KeepAwakeRules.Reason?, keepDisplayOn: Bool) {
        if newReason != reason {
            AppLog.action("Keep awake: " + (newReason.map { "\($0)" } ?? "off"), says: (newReason == nil ? String(localized: "«Не спать» выключено") : String(localized: "«Не спать» включено")), by: .app)
        }
        reason = newReason
        // Shown by `pmset -g assertions`, which leaves non-ASCII names empty: a fixed technical name.
        let name = "AI Hub Bar keep awake" as CFString
        if newReason != nil {
            if systemAssertion == nil {
                var id = IOPMAssertionID(0)
                if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &id) == kIOReturnSuccess {
                    systemAssertion = id
                }
            }
            if keepDisplayOn, displayAssertion == nil {
                var id = IOPMAssertionID(0)
                if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &id) == kIOReturnSuccess {
                    displayAssertion = id
                }
            } else if !keepDisplayOn, let id = displayAssertion {
                IOPMAssertionRelease(id)
                displayAssertion = nil
            }
        } else {
            if let id = systemAssertion { IOPMAssertionRelease(id) }
            if let id = displayAssertion { IOPMAssertionRelease(id) }
            systemAssertion = nil
            displayAssertion = nil
        }
    }

    static func onPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return type == kIOPMACPowerKey
    }

    /// A display that is not the Mac's own screen (on a Mac without one, every display counts).
    static func externalDisplay() -> Bool {
        NSScreen.screens.contains { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) == 0
        }
    }
}

/// Main actor: «держу» names phones only while the phone app is available (`Availability.phoneApp`).
@MainActor
enum KeepAwakeText {
    static func status(_ reason: KeepAwakeRules.Reason?, now: Date = .now) -> String {
        switch reason {
        case nil: String(localized: "Mac засыпает как обычно")
        case .manual(until: nil)?: String(localized: "держу до выключения")
        case let .manual(until: date?)?: String(localized: "держу ещё \(max(1, Int(date.timeIntervalSince(now) / 60))) мин")
        case .claude?: String(localized: "держу: работает Claude")
        case .device?: Availability.phoneApp ? String(localized: "держу: подключён телефон или другой компьютер")
                                             : String(localized: "держу: подключён другой компьютер")
        case .tasks?: String(localized: "держу: идут фоновые задачи")
        case .power?: String(localized: "держу: подключено питание")
        case .display?: String(localized: "держу: подключён монитор")
        case let .app(name)?: String(localized: "держу: запущено «\(name)»")
        }
    }
}
