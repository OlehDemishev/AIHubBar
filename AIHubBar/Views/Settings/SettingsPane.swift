import SwiftUI

/// A page of Settings (SPEC-settings §2). The sidebar lists a few: the app's own areas, «Что показывать», one row for
/// «Сервисы AI» and «Остров у чёлки». A module's page and «Строка меню» open from «Что показывать» (`parent`).
enum SettingsPane: Hashable, Sendable, RawRepresentable {
    case general, modes, show, appearance, menuBar, shortcuts, account
    case module(ModuleKind)
    case service(ServiceTab)

    /// The app's own pages, in sidebar order; «Строка меню» is reached from «Что показывать».
    static let areas: [SettingsPane] = [.general, .account, .show, .appearance, .menuBar, .modes, .shortcuts]
    static let services: [SettingsPane] = ServiceTab.allCases.map(SettingsPane.service)

    /// How the page is stored (`StorageKey.settingsPage`): «general», «module.limits», «service.claude»…
    var rawValue: String {
        switch self {
        case .general: "general"
        case .modes: "modes"
        case .show: "show"
        case .appearance: "appearance"
        case .menuBar: "menuBar"
        case .shortcuts: "shortcuts"
        case .account: "account"
        case let .module(kind): "module." + kind.rawValue
        case let .service(service): "service." + service.rawValue
        }
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ".", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count) {
        // A hidden module's page (`Availability.macTools`) is not opened from a link or the last page saved.
        case ("module", 2): guard let kind = ModuleKind(rawValue: parts[1]), !kind.isWithdrawn else { return nil }; self = .module(kind)
        case ("service", 2): guard let service = ServiceTab(rawValue: parts[1]) else { return nil }; self = .service(service)
        // «Модули» and «Панель» became one page on 2026-11-10: links saved before open it.
        case ("modules", 1), ("panel", 1): self = .show
        default:
            guard let area = Self.areas.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = area
        }
    }

    /// The page this one opens from and goes back to; nil for a page with a row of its own in the sidebar.
    var parent: SettingsPane? {
        switch self {
        case .menuBar: .show
        case let .module(kind): kind == .notch ? nil : .show
        default: nil
        }
    }

    var title: String {
        switch self {
        case .general: String(localized: "Основные")
        case .modes: String(localized: "Профили")
        case .show: String(localized: "Что показывать")
        case .appearance: String(localized: "Внешний вид")
        case .menuBar: String(localized: "Строка меню")
        case .shortcuts: String(localized: "Клавиши")
        case .account: String(localized: "Аккаунт")
        case let .module(kind): kind.title
        case let .service(service): service.title
        }
    }

    var subtitle: String {
        switch self {
        case .general: String(localized: "Запуск, уведомления, Telegram и обновления")
        case .modes: String(localized: "Наборы проектов, модулей и команд")
        case .show: String(localized: "Блоки панели, строка меню и их порядок")
        case .appearance: String(localized: "Тема, фон и масштаб интерфейса")
        case .menuBar: String(localized: "Что показывать рядом со значком")
        case .shortcuts: String(localized: "Все сочетания клавиш в одном месте")
        case .account: String(localized: "Вход и ваши устройства")
        case let .module(kind): kind.summary
        case .service(.claude): String(localized: "Путь, свои промпты, CLAUDE.md и MCP")
        case .service(.codex): String(localized: "Агент, лимиты и ключ OpenAI")
        case .service(.gemini): String(localized: "Gemini CLI, Antigravity и ключ Google")
        case .service(.copilot), .service(.cursor): String(localized: "Агент и лимиты")
        case .service(.other): String(localized: "xAI, DeepSeek, Mistral, OpenRouter и расход по API")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .modes: "square.stack.3d.up"
        case .show: "rectangle.stack"
        case .appearance: "paintbrush"
        case .menuBar: "menubar.rectangle"
        case .shortcuts: "keyboard"
        case .account: "person.crop.circle"
        case let .module(kind): kind.symbol
        case let .service(service): service.icon
        }
    }

    /// The icon tile's colour, as in System Settings; modules by their section.
    var tint: Color {
        switch self {
        case .general, .modes, .show, .appearance, .menuBar, .shortcuts: .gray
        case .account: .blue
        case let .module(kind): kind.group.tint
        case .service(.claude): .attention
        case .service(.codex): .black
        case .service(.gemini): .indigo
        case .service(.copilot): .success
        case .service(.cursor): .brown
        case .service(.other): .gray
        }
    }

    /// Words the sidebar search finds the pane by, besides its title — names of settings already shown in it.
    var keywords: [String] {
        switch self {
        case .general:
            [String(localized: "Запускать при входе в систему"), String(localized: "Язык интерфейса"), String(localized: "Уведомления"),
             "Telegram", String(localized: "Экспорт настроек…"), String(localized: "Импорт…"), String(localized: "Версия"),
             String(localized: "Журнал"), String(localized: "Обновления"),
             String(localized: "Обратная связь"), String(localized: "Сообщить о проблеме…"), String(localized: "Предложить идею…"),
             String(localized: "Бета-версии")]
                + (MainWindowFeature.isOn ? [String(localized: "Значок в Dock"), String(localized: "Пульт")] : [])
        case .modes:
            [String(localized: "Проекты"), String(localized: "Общие команды")]
        case .show:
            (Availability.macTools ? [String(localized: "Только AI"), String(localized: "Только раскладка"), String(localized: "Утилиты Mac")]
                                   : [String(localized: "Только AI")])
                + [String(localized: "Порядок"), String(localized: "Блоки"), String(localized: "Модули"), String(localized: "Панель")]
        case let .module(kind):
            kind.keywords + NotificationKind.of(kind).map(\.title)
        case .appearance:
            [String(localized: "Тема"), String(localized: "Фон панели"), String(localized: "Масштаб интерфейса"),
             String(localized: "Ширина"), String(localized: "Плотность строк")]
        case .menuBar:
            MenuBarElement.Kind.allCases.filter { !$0.isWithdrawn }.map(\.title)
        case .account:
            ["Apple", "Google", String(localized: "Войти"), String(localized: "Ваши устройства")]
        case .shortcuts:
            [String(localized: "Сочетание клавиш"), String(localized: "Открывать поиск с клавиатуры"), String(localized: "Быстрый запрос")]
                + (MainWindowFeature.isOn ? [String(localized: "Открывать пульт")] : [])
        case let .service(service):
            service.agents.map(\.title) + service.providers.map(\.title) + service.hubSources.map(\.title)
                + (service == .claude ? [String(localized: "Путь к claude"), String(localized: "Свои промпты"),
                                         String(localized: "Другие аккаунты Claude")] : [])
        }
    }

    /// Whether the sidebar search `query` finds this pane.
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return ([title, subtitle] + keywords).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// A pane's icon: a white symbol on a coloured rounded tile, light catching its top edge (design D).
struct PaneIcon: View {
    let pane: SettingsPane
    var size: CGFloat = 20

    var body: some View {
        IconTile(symbol: pane.symbol, tint: pane.tint, size: size).litEdge(size: size)
    }
}

extension View {
    /// Light on the top edge of an icon tile of `size`, shade on its bottom one (design D).
    func litEdge(size: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.18)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
    }

    /// The ground of a row of a D sidebar: the chosen one on a quiet shade with light on its top edge — no system
    /// accent — the others lit under the pointer.
    func sidebarRowGround(isSelected: Bool, isHovered: Bool) -> some View {
        modifier(SidebarRowGround(isSelected: isSelected, isHovered: isHovered))
    }
}

private struct SidebarRowGround: ViewModifier {
    let isSelected: Bool
    let isHovered: Bool
    @Environment(\.panelTextScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 30 * scale, alignment: .leading)
            .background {
                if isSelected {
                    shape.fill(Design.Base.text.color.opacity(0.09))
                        // Light on the chosen row's top edge.
                        .overlay(shape.strokeBorder(LinearGradient(colors: [Design.Base.text.color.opacity(0.07), .clear], startPoint: .top, endPoint: .center)))
                } else if isHovered {
                    shape.fill(Design.Base.text.color.opacity(0.045))
                }
            }
            .contentShape(shape)
    }
}

/// A row of the Settings sidebar (design D): the chosen one on a quiet ground with its name in semibold, the others
/// lit under the pointer. Services carry a status dot — green when something of the service works here; a module
/// switched off is pale.
struct PaneRow: View {
    let pane: SettingsPane
    var isSetUp: Bool?
    var isOff = false
    /// Pale without being a module that is off: «Профили» while there is one profile.
    var isQuiet = false
    var isSelected = false
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                PaneIcon(pane: pane, size: 20)
                Text(pane.title)
                    .scaledFont(size: 13, weight: isSelected ? .semibold : .regular)
                    .foregroundStyle(Design.Base.text.color.opacity(isSelected ? 1 : 0.82))
                    .lineLimit(1)
                if case let .service(service) = pane, service.isBeta { BetaBadge() }
                if let isSetUp {
                    Spacer(minLength: 4)
                    Circle()
                        .fill(isSetUp ? Design.State.done.tint.color : Design.Base.secondary.color.opacity(0.35))
                        .frame(width: 7, height: 7)
                        .help(Self.status(isSetUp))
                }
            }
            .opacity(isOff || isQuiet ? 0.45 : 1)
            .sidebarRowGround(isSelected: isSelected, isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isOff ? String(localized: "выключен") : isSetUp.map(Self.status) ?? "")
    }

    static func status(_ isSetUp: Bool) -> String {
        isSetUp ? String(localized: "найден или настроен") : String(localized: "не найден и не настроен")
    }
}

/// The top of a pane: its title and what's in it; a module's main switch on the right (SPEC-settings §2, design D).
struct PaneHeader: View {
    let pane: SettingsPane
    var isOn: Binding<Bool>?
    /// Back to the page this one opened from.
    var back: (() -> Void)?

    var body: some View {
        // From the top and with room for two lines: the page below stays in place from one page to the next.
        HStack(alignment: .top, spacing: 14) {
            if let back, let parent = pane.parent {
                Button(action: back) {
                    Label(String(localized: "Назад: \(parent.title)"), systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                        .scaledFont(size: 14, weight: .semibold)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Design.Base.secondary.color.opacity(0.12)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(height: 46)
                .help(String(localized: "Назад: \(parent.title)"))
                .keyboardShortcut("[", modifiers: .command)
            }
            VStack(alignment: .leading, spacing: 4) {
                // Design D: a large title with tight tracking, what is on the page under it.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(pane.title).scaledFont(size: 26, weight: .semibold).tracking(-0.5)
                    if case let .module(kind) = pane, kind.isBeta || kind.hasBetaMark { BetaBadge() }
                }
                Text(pane.subtitle)
                    .scaledFont(size: 13)
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let isOn {
                Toggle(String(localized: "Включён"), isOn: isOn)
                    .toggleStyle(.switch)
                    .controlSize(.large)
                    .labelsHidden()
                    .frame(height: 46)
                    .help(isOn.wrappedValue ? String(localized: "Выключить модуль: перестанет работать, место в профилях сохранится") : String(localized: "Включить модуль"))
            }
        }
        .frame(minHeight: 56, alignment: .top)
    }
}

extension ModuleGroup {
    var tint: Color {
        switch self {
        case .ai: .purple
        case .work: .teal
        case .mac: .attention
        }
    }
}
