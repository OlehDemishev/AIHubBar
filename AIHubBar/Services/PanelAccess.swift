import AppKit
import Carbon.HIToolbox

/// The global shortcut that opens the panel. A Carbon hot key: works in any app and needs no Accessibility permission.
enum PanelHotKey: String, CaseIterable, Sendable {
    case off, controlOptionC, controlOptionSpace, optionCommandK

    var title: String {
        switch self {
        case .off: String(localized: "Выключено")
        case .controlOptionC: "⌃⌥C"
        case .controlOptionSpace: String(localized: "⌃⌥Пробел")
        case .optionCommandK: "⌥⌘K"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .off: 0
        case .controlOptionC: UInt32(kVK_ANSI_C)
        case .controlOptionSpace: UInt32(kVK_Space)
        case .optionCommandK: UInt32(kVK_ANSI_K)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .off: 0
        case .controlOptionC, .controlOptionSpace: UInt32(controlKey | optionKey)
        case .optionCommandK: UInt32(optionKey | cmdKey)
        }
    }
}

/// The global shortcut that opens the panel itself (`PanelOpener`).
enum OpenPanelHotKey: String, CaseIterable, Sendable {
    case off, controlOptionB, controlOptionM, optionCommandB

    var title: String {
        switch self {
        case .off: String(localized: "Выключено")
        case .controlOptionB: "⌃⌥B"
        case .controlOptionM: "⌃⌥M"
        case .optionCommandB: "⌥⌘B"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .off: 0
        case .controlOptionB, .optionCommandB: UInt32(kVK_ANSI_B)
        case .controlOptionM: UInt32(kVK_ANSI_M)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .off: 0
        case .controlOptionB, .controlOptionM: UInt32(controlKey | optionKey)
        case .optionCommandB: UInt32(optionKey | cmdKey)
        }
    }
}

/// The global shortcut that opens the main window, «пульт» (1.0). Off by default: it is a new key in every app.
enum MainWindowHotKey: String, CaseIterable, Sendable {
    case off, controlOptionO, optionCommandO

    var title: String {
        switch self {
        case .off: String(localized: "Выключено")
        case .controlOptionO: "⌃⌥O"
        case .optionCommandO: "⌥⌘O"
        }
    }

    var keyCode: UInt32 { self == .off ? 0 : UInt32(kVK_ANSI_O) }

    var modifiers: UInt32 {
        switch self {
        case .off: 0
        case .controlOptionO: UInt32(controlKey | optionKey)
        case .optionCommandO: UInt32(optionKey | cmdKey)
        }
    }
}

/// Opens the panel by clicking the app's own menu bar item. `MenuBarExtra` has no call for it, and `performClick` and
/// the item's action do nothing (tried 2026-10-30): only a real click does, and posting one needs the Accessibility
/// permission. Without it the search window opens instead. The pointer goes back to where it was.
@MainActor
enum PanelOpener {
    static func toggle() {
        if !clickItem() { QuickSearch.show() }
    }

    /// «Открой панель»: an open panel stays open — a second ask must not close it.
    @MainActor static func open() {
        if !StatusItemTooltip.panelIsOpen { toggle() }
    }

    /// Esc in the panel. `MenuBarExtra` has no call for this either: `close()` on its window leaves the item out of
    /// step, so the next click does nothing, and giving up key or active state or sending the item an event from
    /// inside the app changes nothing (tried 2026-11-07). Without the permission Esc stays without effect.
    @discardableResult
    static func close() -> Bool {
        clickItem()
    }

    /// Runs `then` once the open panel has stepped aside — at once when it is not open or cannot be closed (no
    /// Accessibility permission: it stays, as with Esc). For a window opened from the panel, Settings first: #898
    /// closed the panel after the window had opened and was taken back (#902), because the panel was all that hid
    /// the window behind the app in front (`AppActivation`).
    static func closeThen(isOpen: @escaping @MainActor () -> Bool = { StatusItemTooltip.panelIsOpen },
                          close: @MainActor () -> Bool = { PanelOpener.close() },
                          _ then: @escaping @MainActor () -> Void) {
        guard isOpen(), close() else { return then() }
        waitForClose(isOpen: isOpen, since: .now, then: then)
    }

    /// The panel's `onDisappear` clears `panelIsOpen`; a click that missed the item still runs `then` after a moment.
    private static func waitForClose(isOpen: @escaping @MainActor () -> Bool, since start: Date,
                                     then: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            MainActor.assumeIsolated {
                if isOpen(), Date.now.timeIntervalSince(start) < 0.6 {
                    waitForClose(isOpen: isOpen, since: start, then: then)
                } else {
                    then()
                }
            }
        }
    }

    @discardableResult
    private static func clickItem() -> Bool {
        guard AXIsProcessTrusted(), let point = itemCentre, let primary = NSScreen.screens.first else { return false }
        let target = CGPoint(x: point.x, y: primary.frame.height - point.y)
        let back = NSEvent.mouseLocation
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        CGWarpMouseCursorPosition(CGPoint(x: back.x, y: primary.frame.height - back.y))
        return true
    }

    /// The window of the app's other menu bar item (the layout indicator), which is not the panel's.
    static var otherItemWindow: () -> NSWindow? = { nil }

    /// The panel's status item in the menu bar, in AppKit screen coordinates: Lumen hangs beside it (SPEC-companion-life §4.Г).
    static var itemFrame: CGRect? {
        let items = NSApp.windows.filter { $0.className.contains("NSStatusBarWindow") && $0.frame.width > 0 }
        return panelItem(among: items, other: otherItemWindow())?.frame
    }

    /// The middle of the panel's status item, in AppKit screen coordinates.
    private static var itemCentre: CGPoint? {
        let items = NSApp.windows.filter { $0.className.contains("NSStatusBarWindow") && $0.frame.width > 0 }
        return panelItem(among: items, other: otherItemWindow()).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
    }

    static func panelItem<Item: AnyObject>(among items: [Item], other: Item?) -> Item? {
        items.first { $0 !== other }
    }

    /// Where the key would click, for the log: a wrong item shows here without clicking anything.
    static func logItem() {
        AppLog.info("Panel item: \(itemCentre.map { "x \(Int($0.x))" } ?? "not found"), layout item: \(otherItemWindow().map { "x \(Int($0.frame.midX))" } ?? "none")")
    }
}

@MainActor
enum GlobalHotKey {
    private static var reference: EventHotKeyRef?
    private static var islandReferences: [EventHotKeyRef] = []
    private static var handler: EventHandlerRef?
    static var action: (() -> Void)?
    /// ⌃⌥Y / ⌃⌥N for the permission request in the notch island (SPEC-notch §4): true = allow.
    static var islandAction: ((Bool) -> Void)?
    private static var quickPromptReference: EventHotKeyRef?
    /// «Быстрый запрос» (SPEC-quick-prompt): opens its window.
    static var quickPromptAction: (() -> Void)?

    private static let signature: OSType = 0x4350_5554
    private enum ID: UInt32 { case panel = 1, allow, deny, quickPrompt, openPanel, mainWindow, talk }
    private static var openPanelReference: EventHotKeyRef?
    private static var mainWindowReference: EventHotKeyRef?
    /// The main window's key: opens it.
    static var mainWindowAction: (() -> Void)?
    private static var talkReference: EventHotKeyRef?
    /// The key held to talk to Lumen (SPEC-companion §5.1): true when pressed, false when let go.
    static var talkAction: ((Bool) -> Void)?

    static func register(_ key: PanelHotKey) {
        if let reference {
            UnregisterEventHotKey(reference)
            self.reference = nil
        }
        guard key != .off else { return }
        installHandler()
        if let new = add(key.keyCode, key.modifiers, .panel) {
            reference = new
            AppLog.info("Hot key \(key.rawValue) registered")
        } else {
            AppLog.error("Hot key \(key.rawValue) not registered (another app may use it)")
        }
    }

    /// The key that opens the panel; `.off` unregisters it.
    static func registerOpenPanel(_ key: OpenPanelHotKey) {
        if let openPanelReference {
            UnregisterEventHotKey(openPanelReference)
            self.openPanelReference = nil
        }
        guard key != .off else { return }
        installHandler()
        openPanelReference = add(key.keyCode, key.modifiers, .openPanel)
        AppLog.info(openPanelReference != nil ? "Panel hot key \(key.rawValue) registered" : "Panel hot key \(key.rawValue) not registered (another app may use it)")
    }

    /// The key that opens the main window; `.off` unregisters it.
    static func registerMainWindow(_ key: MainWindowHotKey) {
        if let mainWindowReference {
            UnregisterEventHotKey(mainWindowReference)
            self.mainWindowReference = nil
        }
        guard key != .off else { return }
        installHandler()
        mainWindowReference = add(key.keyCode, key.modifiers, .mainWindow)
        AppLog.info(mainWindowReference != nil ? "Main window hot key \(key.rawValue) registered" : "Main window hot key \(key.rawValue) not registered (another app may use it)")
    }

    /// ⌃⌥Y and ⌃⌥N while the person has them on; off unregisters both.
    static func registerIsland(_ on: Bool) {
        for reference in islandReferences { UnregisterEventHotKey(reference) }
        islandReferences = []
        guard on else { return }
        installHandler()
        let modifiers = UInt32(controlKey | optionKey)
        islandReferences = [add(UInt32(kVK_ANSI_Y), modifiers, .allow), add(UInt32(kVK_ANSI_N), modifiers, .deny)].compactMap { $0 }
        AppLog.info(islandReferences.count == 2 ? "Island hot keys ⌃⌥Y / ⌃⌥N registered" : "Island hot keys not registered (another app may use them)")
    }

    /// «Быстрый запрос»'s key while its module is on; `.off` unregisters it.
    static func registerQuickPrompt(_ key: QuickPromptHotKey) {
        if let quickPromptReference {
            UnregisterEventHotKey(quickPromptReference)
            self.quickPromptReference = nil
        }
        guard key != .off else { return }
        installHandler()
        quickPromptReference = add(key.keyCode, key.modifiers, .quickPrompt)
        AppLog.info(quickPromptReference != nil ? "Quick prompt hot key \(key.rawValue) registered" : "Quick prompt hot key \(key.rawValue) not registered (another app may use it)")
    }

    /// The companion's talk key; nil unregisters it. False when another app (or the panel's own key) holds it.
    @discardableResult
    static func registerTalk(_ key: CompanionTalkKey?) -> Bool {
        if let talkReference {
            UnregisterEventHotKey(talkReference)
            self.talkReference = nil
        }
        guard let key else { return true }
        installHandler()
        talkReference = add(key.keyCode, key.modifiers, .talk)
        AppLog.info(talkReference != nil ? "Companion talk key \(key.rawValue) registered" : "Companion talk key \(key.rawValue) not registered (another app may use it)")
        return talkReference != nil
    }

    private static func add(_ keyCode: UInt32, _ modifiers: UInt32, _ id: ID) -> EventHotKeyRef? {
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: signature, id: id.rawValue),
                                         GetApplicationEventTarget(), 0, &reference)
        if status == noErr { combos[id.rawValue] = KeyCombo(keyCode: keyCode, modifiers: modifiers) }
        return status == noErr ? reference : nil
    }

    // MARK: Quick command shortcuts (SPEC-profiles §4.3)

    private static var commandReferences: [EventHotKeyRef] = []
    /// Hot key id → quick command id; the ids start far above `ID` so the fixed keys never collide.
    private static var commandIDs: [UInt32: String] = [:]
    private static let firstCommandID: UInt32 = 1000
    /// The keys registered under each id, for the recorder below.
    private static var combos: [UInt32: KeyCombo] = [:]
    static var commandAction: ((String) -> Void)?
    /// While a shortcut is being recorded, a registered key goes here instead of running: Carbon takes registered
    /// keys before the recorder can see them.
    static var recorder: ((KeyCombo) -> Void)?

    /// Replaces the quick command shortcuts with these; returns the command ids that didn't register (taken).
    @discardableResult
    static func registerCommands(_ keys: [(command: String, combo: KeyCombo)]) -> Set<String> {
        for reference in commandReferences { UnregisterEventHotKey(reference) }
        commandReferences = []
        for id in commandIDs.keys { combos[id] = nil }
        commandIDs = [:]
        guard !keys.isEmpty else { return [] }
        installHandler()
        var failed: Set<String> = []
        for (index, key) in keys.enumerated() {
            let id = firstCommandID + UInt32(index)
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(key.combo.keyCode, key.combo.modifiers, EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference {
                commandReferences.append(reference)
                commandIDs[id] = key.command
                combos[id] = key.combo
            } else {
                failed.insert(key.command)
            }
        }
        AppLog.info("Quick command hot keys: \(commandReferences.count) registered, \(failed.count) not")
        return failed
    }

    /// A quick command's key, or any key while recording; false leaves the press to the fixed keys.
    private static func handleCommand(_ id: UInt32) -> Bool {
        if let recorder, let combo = combos[id] {
            recorder(combo)
            return true
        }
        guard let command = commandIDs[id] else { return false }
        commandAction?(command)
        return true
    }

    private static func installHandler() {
        guard handler == nil else { return }
        // Released too, for the talk key that is held; every other key acts on the press only.
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let id = hotKey.id
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // While a shortcut is being recorded, the talk key goes to the recorder like any other.
                    if ID(rawValue: id) == .talk, GlobalHotKey.recorder == nil {
                        GlobalHotKey.talkAction?(pressed)
                        return
                    }
                    guard pressed else { return }
                    if GlobalHotKey.handleCommand(id) { return }
                    switch ID(rawValue: id) {
                    case .allow: GlobalHotKey.islandAction?(true)
                    case .deny: GlobalHotKey.islandAction?(false)
                    case .quickPrompt: GlobalHotKey.quickPromptAction?()
                    case .openPanel: PanelOpener.toggle()
                    case .mainWindow: GlobalHotKey.mainWindowAction?()
                    default: GlobalHotKey.action?()
                    }
                }
            }
            return noErr
        }, specs.count, &specs, nil, &handler)
    }
}

/// The hot key and the Shortcuts action open a small search window in the middle of the screen, and the panel's own
/// key falls back to it without the Accessibility permission (`PanelOpener`).
@MainActor
enum QuickSearch {
    static var open: (() -> Void)?

    static func show() {
        AppLog.info("Quick search opened")
        NSApp.activate()
        open?()
    }
}
