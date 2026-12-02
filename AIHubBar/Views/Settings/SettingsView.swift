import AppKit
import SwiftUI

/// Settings window like System Settings (SPEC-settings §2), drawn in design D (2026-11-30): a sidebar with search —
/// the app's areas and «Сервисы AI», one row per AI with whether it is set up; the chosen page on the right under its
/// large title, on D's ground. One window size for every page.
struct SettingsView: View {
    static let size = CGSize(width: 940, height: 700)
    /// The window can grow; below this the module tiles and the menu bar editor get cramped.
    static let minSize = CGSize(width: 820, height: 560)

    @Environment(AppSettings.self) private var settings
    @Environment(AIServiceStore.self) private var services
    @Environment(HubLimitsStore.self) private var hub
    @Environment(ProfileStore.self) private var modes
    @AppStorage(StorageKey.settingsPage) private var pane: SettingsPane = .general
    @State private var query = ""

    init() {
        SettingsRoute.migrate()
        SettingsSidebar.forgetCollapsed()
    }

    var body: some View {
        // The sidebar is the only way between pages and the window has no button to bring it back: always shown.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding(get: { selected }, set: { if let new = $0 { select(new) } })) {
                if query.isEmpty {
                    ForEach(sidebar, id: \.self) { pane in
                        PaneRow(pane: pane, isOff: !isOn(pane), isQuiet: pane == .modes && modes.modes.count < 2)
                    }
                    // Design D: every AI on a row of its own, with whether it is set up.
                    Section("Сервисы AI") {
                        ForEach(SettingsPane.services, id: \.self) { pane in
                            PaneRow(pane: pane, isSetUp: isSetUp(pane))
                        }
                    }
                } else {
                    ForEach(SettingsPane.areas.filter { $0.matches(query) }, id: \.self) { pane in
                        PaneRow(pane: pane)
                    }
                    let modules = foundModules
                    if !modules.isEmpty {
                        Section("Модули") {
                            ForEach(modules, id: \.self) { pane in
                                PaneRow(pane: pane, isOff: !isOn(pane))
                            }
                        }
                    }
                    let services = SettingsPane.services.filter { $0.matches(query) }
                    if !services.isEmpty {
                        Section("Сервисы AI") {
                            ForEach(services, id: \.self) { pane in
                                PaneRow(pane: pane, isSetUp: isSetUp(pane))
                            }
                        }
                    }
                    if nothingFound {
                        Text("Ничего не найдено")
                            .foregroundStyle(Design.Base.secondary.color)
                            .selectionDisabled()
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: Text("Поиск"))
            // The column width alone is not kept on macOS 27: the sidebar came up 144 pt wide and cut the names to
            // «Внешний…», «Строка ме…». The content's own minimum holds it.
            .frame(minWidth: 230)
            .navigationSplitViewColumnWidth(min: 230, ideal: 230, max: 320)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                PaneHeader(pane: pane, isOn: mainSwitch, back: pane.parent.map { parent in { select(parent) } })
                    .padding(.horizontal, 32)
                    .padding(.top, 22)
                    .padding(.bottom, 6)
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollContentBackground(.hidden)
                    .scaledFont(size: 13.5)
                    .labelStyle(SettingsRowLabelStyle())
            }
            .navigationTitle(pane.title)
            .sectionBackground()
        }
        .modifier(NoWindowToolbar())
        // The Settings scene makes a fixed-size window; this one may grow (SPEC-settings §2).
        .background(WindowReader { window in
            if let window { ResizableSettingsWindow.keep(window, minSize: Self.minSize, size: Self.size) }
        })
        .frame(minWidth: Self.minSize.width, idealWidth: Self.size.width, maxWidth: .infinity,
               minHeight: Self.minSize.height, idealHeight: Self.size.height, maxHeight: .infinity)
        .task { if services.agents.isEmpty { await services.scan() } }
        .preferredColorScheme(settings.panelTheme.colorScheme)
        .debugSnapshot("settings")
    }

    /// The sidebar without a search: the app's areas, then «Сервисы AI» one by one. The modules' pages and
    /// «Строка меню» open from «Что показывать».
    private var sidebar: [SettingsPane] {
        var rows: [SettingsPane] = [.general]
        if MobileFeature.isOn { rows.append(.account) }
        rows += [.show, .appearance]
        if isAvailable(.notch) { rows.append(.module(.notch)) }
        return rows + [.modes, .shortcuts]
    }

    /// The row the page on screen belongs to.
    private var selected: SettingsPane { query.isEmpty ? pane.parent ?? pane : pane }

    private var foundModules: [SettingsPane] {
        ModuleDefinition.all.map(\.kind).filter(isAvailable).map(SettingsPane.module).filter { $0.matches(query) }
    }

    private var nothingFound: Bool {
        !(SettingsPane.areas + foundModules + SettingsPane.services).contains { $0.matches(query) }
    }

    @ViewBuilder private var page: some View {
        switch pane {
        case .general: GeneralSettings()
        case .modes: ProfilesSettings()
        case .show: ShowSettings { select($0) }
        case .appearance: AppearanceSettings()
        case .menuBar: MenuBarSettings()
        case .shortcuts: ShortcutsSettings()
        case .account: AccountSettings()
        case let .module(kind): ModulePage(kind: kind).id(kind)
        case let .service(service): ServicePage(service: service).id(service)
        }
    }

    /// A module in beta testing needs beta builds, and «Отчёты» only exist on a Mac with `_daily-report`.
    private func isAvailable(_ kind: ModuleKind) -> Bool {
        ModuleSwitch.isOffered(kind, settings: settings, modes: modes)
    }

    private func isOn(_ pane: SettingsPane) -> Bool {
        guard case let .module(kind) = pane else { return true }
        return modes.isOn(kind)
    }

    private var mainSwitch: Binding<Bool>? {
        guard case let .module(kind) = pane, ModuleSwitch.canSwitch(kind, modes: modes) else { return nil }
        return Binding(get: { modes.isOn(kind) }, set: { modes.setOn(kind, $0) })
    }

    private func select(_ new: SettingsPane) {
        pane = new
    }

    private func isSetUp(_ pane: SettingsPane) -> Bool? {
        guard case let .service(service) = pane else { return nil }
        return service.isSetUp(agents: Set(services.agents.keys), keys: services.hasKey, limits: hub.available.union(hub.savedKeys))
    }
}

/// The Settings sidebar dragged shut stayed shut: macOS remembers the split, and the toggle button is removed from
/// this window. Oleh's 0.10.1 opened with «Основные» alone and no way to any other page (2026-11-10).
enum SettingsSidebar {
    static let framesKey = "NSSplitView Subview Frames com_apple_SwiftUI_Settings_window, SidebarNavigationSplitView"

    /// Drops the remembered split when it says the sidebar is collapsed, before the window is made.
    static func forgetCollapsed(_ defaults: UserDefaults = .standard) {
        guard let frames = defaults.stringArray(forKey: framesKey), isCollapsed(frames) else { return }
        defaults.removeObject(forKey: framesKey)
    }

    /// AppKit writes a pane as «x, y, width, height, hidden, collapsed»; the sidebar is the first one.
    static func isCollapsed(_ frames: [String]) -> Bool {
        guard let sidebar = frames.first else { return false }
        let parts = sidebar.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.suffix(2).contains("YES")
    }
}
