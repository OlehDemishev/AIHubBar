import SwiftUI

@main
struct AIHubBarApp: App {
    @State private var app: AppContainer
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // Writing to a child that has already exited (`codex app-server` on an old CLI, `security -i`) must fail with
        // an error, not end the app with SIGPIPE and no crash report.
        signal(SIGPIPE, SIG_IGN)
        // First, before settings, the log or the MCP server read anything: data under the old «ClaudePult» names.
        if !TestHost.isActive {
            for line in LegacyNames.carryOver() { AppLog.info("Carried over from ClaudePult: \(line)") }
        }
        LanguageFallback.apply()
        RightToLeftLayout.apply()
        _ = InterfaceLanguage.running
        if let code = CommandLineTool.run(CommandLine.arguments) {
            AppLog.flush()
            exit(code)
        }
        // The demo copy outside its own home folder would show and change the person's real data.
        if DemoMode.isMisconfigured {
            FileHandle.standardError.write(Data("The demo copy starts only through scripts/demo.sh.\n".utf8))
            exit(1)
        }
        _app = State(initialValue: AppContainer())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanelView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
        } label: {
            MenuBarLabel(state: MenuBarState(config: (app.notchIsland.takesMenuBarSummary ? app.modes.menuBar.iconOnly : app.modes.menuBar)
                                                .without(app.modes.silencedModules),
                                             data: app.menuBarData))
                .appEnvironment(app)
        }
        .menuBarExtraStyle(.window)

        // `.handlesExternalEvents(matching: [])` on every window: otherwise SwiftUI opens the first one (this search)
        // for each `aihubbar://` link or `*.aihubbar` file, which `AppDelegate` handles itself.
        Window("Поиск", id: WindowID.search.rawValue) {
            QuickSearchWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Новая задача", id: WindowID.quickPrompt.rawValue) {
            QuickPromptWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("quick-prompt")
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window(String(localized: "Claude Code: инструкции и MCP"), id: WindowID.claudeConfig.rawValue) {
            ClaudeConfigWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 900, height: 620)

        // A click on the limits widget: the panel's limits block on its own, since the panel can't be opened from code.
        Window("Лимиты", id: WindowID.limits.rawValue) {
            LimitsView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .panelSection()
                .padding(.vertical, 10)
                .frame(width: 420)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)

        Window("Журнал фоновой задачи", id: WindowID.runLog.rawValue) {
            RunLogView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 640, height: 520)

        Window("Журнал задачи на другом компьютере", id: WindowID.remoteRunLog.rawValue) {
            RemoteRunLogView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 640, height: 520)

        Window("Claude и Codex: сравнение", id: WindowID.pairCompare.rawValue) {
            PairCompareWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("pair-compare")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 820, height: 520)

        Window("Привязать устройство", id: WindowID.pairRequest.rawValue) {
            PhonePairingSheet(passive: true)
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        Window("Версии", id: WindowID.versions.rawValue) {
            VersionsWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("versions")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 900, height: 600)

        Window("Помощник", id: WindowID.assistant.rawValue) {
            AssistantView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        Window("Календарь", id: WindowID.calendar.rawValue) {
            CalendarWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 1000, height: 660)

        Window("Сравнение", id: WindowID.compare.rawValue) {
            CompareView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 980, height: 640)

        Window("История расхода", id: WindowID.usageHistory.rawValue) {
            UsageHistoryWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("usage-history")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 720, height: 680)

        Window("Экономика AI", id: WindowID.economics.rawValue) {
            EconomicsWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("economics")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 900, height: 640)

        Window(Text(verbatim: "AI Hub Bar"), id: WindowID.main.rawValue) {
            MainWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("main")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 1180, height: 760)

        Window("Компьютеры", id: WindowID.computers.rawValue) {
            ComputersWindow()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("computers")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 720, height: 620)

        Window("Очистка сборок", id: WindowID.cleanupOutput.rawValue) {
            CleanupOutputView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("cleanup")
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 720, height: 480)

        Window("Остров у чёлки", id: WindowID.notchSetup.rawValue) {
            NotchSetupView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("notch-setup")
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Справка", id: WindowID.help.rawValue) {
            HelpView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
                .designWindow()
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
                .debugSnapshot("help")
        }
        .defaultSize(width: 960, height: 720)
        .handlesExternalEvents(matching: [])

        #if DEBUG
        // The panel's content in a plain window (`--app-command debug-panel`): unlike the menu bar panel it opens
        // without a click, does not take the keyboard, can be moved aside and is seen by `screencapture -l`.
        Window(Text(verbatim: "Panel debug"), id: WindowID.debugPanel.rawValue) {
            ScrollView { MenuPanelView().appEnvironment(app) }
                .preferredColorScheme(app.settings.panelTheme.colorScheme)
        }
        .defaultSize(width: 460, height: 900)
        .handlesExternalEvents(matching: [])
        #endif

        Settings {
            SettingsView()
                .appEnvironment(app)
                .interfaceScale(app.settings.panelTextSize.scale)
        }
        .windowResizability(.contentMinSize)
    }
}

/// The app as the unit tests' host: same code, its own empty settings and profiles folder.
enum TestHost {
    static let isActive = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static var defaults: UserDefaults {
        let name = "com.demishev.aihubbar.test-host"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static var modesDirectory: URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "AIHubBar-test-host-\(ProcessInfo.processInfo.processIdentifier)/modes")
        try? FileManager.default.removeItem(at: url)
        return url
    }
}

/// Opens `*.aihubbar` (and older `*.claudepult`) files double-clicked in Finder (SPEC-modes §12) and the widgets' `aihubbar://` links, and lets
/// go of the lid hold on quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var openFile: ((URL) -> Void)?
    @MainActor static var openLink: ((URL) -> Void)?
    @MainActor static var willTerminate: (() -> Void)?
    /// A click on the Dock icon, or AI Hub Bar opened again from Finder, Spotlight or Launchpad while it runs: the main
    /// window.
    @MainActor static var reopen: (() -> Void)?
    /// The macOS Service «Прочитать вслух с AI Hub Bar»: the selected text, for Lumen to read; false — it cannot now.
    @MainActor static var readAloud: ((String) -> Bool)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    @MainActor @objc func readAloud(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = pasteboard.string(forType: .string), Self.readAloud?(text) == true else {
            error.pointee = String(localized: "Включите модуль «Компаньон», чтобы читать вслух.") as NSString
            return
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { Self.reopen?() }
        return true
    }

    /// Before the app quits: may ask first (sessions AI Hub Bar runs).
    @MainActor static var shouldTerminate: (() -> NSApplication.TerminateReply)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Self.shouldTerminate?() ?? .terminateNow }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.willTerminate?() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls {
                if url.scheme?.lowercased() == WidgetLink.scheme {
                    Self.openLink?(url)
                } else if ["aihubbar", LegacyNames.fileExtension].contains(url.pathExtension) {
                    Self.openFile?(url)
                }
            }
        }
    }
}
