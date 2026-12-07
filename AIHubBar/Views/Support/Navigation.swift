import AppKit
import SwiftUI

// Where things open (docs/specs/SPEC-refactor.md §5): window ids, the Settings page route, and the keys of small UI states.

/// The app's windows. The raw values are the scene ids, also used by `--app-command`, notification targets and
/// widget links — they stay as they are.
enum WindowID: String, CaseIterable, Sendable {
    case search, limits, assistant, calendar, compare, help
    case claudeConfig = "claude-config"
    case runLog = "run-log"
    case remoteRunLog = "remote-run-log"
    case cleanupOutput = "cleanup-output"
    case notchSetup = "notch-setup"
    case quickPrompt = "quick-prompt"
    case usageHistory = "usage-history"
    case pairCompare = "pair-compare"
    case versions
    case economics
    case computers
    /// «Привязать?» for a device of the person's account that knocked (`MobileAccount`).
    case pairRequest = "pair-request"
    /// The 1.0 main window («Пульт», `MainWindow`).
    case main
    #if DEBUG
    /// Debug builds only: the panel's content in a plain window, for checks that must not open the menu bar panel.
    case debugPanel = "debug-panel"
    #endif
    /// Not a scene: the Settings window, opened with `openSettings`.
    case settings
}

extension OpenWindowAction {
    @MainActor func callAsFunction(_ id: WindowID) { callAsFunction(id: id.rawValue) }
}

extension DismissWindowAction {
    @MainActor func callAsFunction(_ id: WindowID) { callAsFunction(id: id.rawValue) }
}

/// A session's conversation the main window opens next: asked from outside it — a notification, the notch, the
/// panel — for a session AI Hub Bar runs, which has no terminal window to bring forward.
@MainActor
@Observable
final class MainRoute {
    static let shared = MainRoute()
    var conversation: String?
}

/// Keys of small UI states kept in UserDefaults — open pages, folded blocks. Settings proper live in `AppSettings`.
enum StorageKey {
    /// What the person keeps waving away at the companion (`CompanionHabits`, JSON).
    static let companionHabits = "companionHabits"
    /// When the person was last seen at the Mac (seconds since 1970): the absence across a restart.
    static let companionLastSeen = "companionLastSeen"
    static let companionReminders = "companionReminders"
    /// The Settings page that opens next (`SettingsPane.rawValue`).
    static let settingsPage = "settingsPage"
    /// Panel blocks folded by a click on their title (`PanelBlock` raw values).
    static let collapsedBlocks = "collapsedBlocks"
    /// The profile «Панель» edits; cleared on every start, so it is the current one unless chosen.
    static let panelProfile = "settingsPanelProfile"
    /// The panel's «Ещё» row is open: every block of the profile is in sight.
    static let panelMoreExpanded = "panelMoreExpanded"
    /// The `WhatsNew.version` whose card was closed.
    static let whatsNewSeen = "whatsNewSeen"
    /// Skills: descriptions in another language go to the person's model as soon as they are shown.
    static let skillsAutoTranslate = "skillsAutoTranslate"
    static let helpTopic = "helpTopic"
    static let claudeConfigTab = "claudeConfigTab"
    static let calendarScope = "calendarScope"
    static let calendarCurrentModeOnly = "calendarCurrentModeOnly"
    static let limitsBreakdownExpanded = "limitsBreakdownExpanded"
    static let recentSessionsExpanded = "recentSessionsExpanded"
}

/// Which Settings page opens next. One key holds the whole page; the three keys it replaced are read once
/// (`migrate`) so links saved before keep working.
enum SettingsRoute {
    static func open(_ pane: SettingsPane, defaults: UserDefaults = .standard) {
        defaults.set(pane.rawValue, forKey: StorageKey.settingsPage)
    }

    static func open(module: ModuleKind, defaults: UserDefaults = .standard) { open(.module(module), defaults: defaults) }
    static func open(service: ServiceTab, defaults: UserDefaults = .standard) { open(.service(service), defaults: defaults) }

    /// Pages stored before 2026-11-03 as `settingsTab` + `servicesTab` / `settingsModule` (and the older «claude» tab).
    static func migrate(_ defaults: UserDefaults = .standard) {
        let keys = ["settingsTab", "servicesTab", "settingsModule"]
        defer { keys.forEach(defaults.removeObject(forKey:)) }
        guard defaults.string(forKey: StorageKey.settingsPage) == nil, let tab = defaults.string(forKey: "settingsTab") else { return }
        let service = defaults.string(forKey: "servicesTab").flatMap(ServiceTab.init(rawValue:)) ?? .claude
        let module = defaults.string(forKey: "settingsModule").flatMap(ModuleKind.init(rawValue:)) ?? .limits
        let pane: SettingsPane? = switch tab {
        case "services": .service(service)
        case "claude": .service(.claude)
        case "module": .module(module)
        default: SettingsPane(rawValue: tab)
        }
        if let pane { open(pane, defaults: defaults) }
    }
}

extension EnvironmentValues {
    /// Opens Settings, on a page if given — the one way views do it.
    var openSettingsPage: OpenSettingsPage { OpenSettingsPage(openSettings: openSettings) }
}

struct OpenSettingsPage {
    let openSettings: OpenSettingsAction

    @MainActor func callAsFunction(_ pane: SettingsPane? = nil) {
        if let pane { SettingsRoute.open(pane) }
        NSApp.activate()
        openSettings()
    }
}
