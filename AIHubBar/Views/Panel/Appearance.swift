import AppKit
import SwiftUI

/// «Масштаб интерфейса»: the panel, the main window, «Новая задача» and Settings. macOS ignores `dynamicTypeSize` for
/// text styles (checked), so text scales through `scaledFont` and the `panelTextScale` environment value, and the
/// design kit's sizes and spacing with it — no bitmap zoom.
enum PanelTextSize: String, CaseIterable, Sendable {
    case small, normal, large, extraLarge

    var title: String {
        "\(Int((scale * 100).rounded())) %"
    }

    var scale: CGFloat {
        switch self {
        case .small: 0.9
        case .normal: 1
        case .large: 1.15
        case .extraLarge: 1.3
        }
    }
}

/// Panel width; text scaling widens it proportionally on top.
enum PanelWidth: String, CaseIterable, Sendable {
    case narrow, normal, wide

    var title: String {
        switch self {
        case .narrow: String(localized: "Узкая")
        case .normal: String(localized: "Обычная")
        case .wide: String(localized: "Широкая")
        }
    }

    var points: CGFloat {
        switch self {
        case .narrow: 380
        case .normal: 420
        case .wide: 500
        }
    }
}

/// How limits are drawn in the panel: a big number over a bar, or rings as in the menu bar and the island.
enum LimitsStyle: String, CaseIterable, Sendable {
    case bars, rings

    var title: String {
        switch self {
        case .bars: String(localized: "Полосы")
        case .rings: String(localized: "Кольца")
        }
    }
}

/// Spacing of rows in the panel.
enum PanelDensity: String, CaseIterable, Sendable {
    case compact, normal, spacious

    var title: String {
        switch self {
        case .compact: String(localized: "Плотно")
        case .normal: String(localized: "Обычно")
        case .spacious: String(localized: "Просторно")
        }
    }

    /// Multiplier for vertical row padding.
    var spacing: CGFloat {
        switch self {
        case .compact: 0.5
        case .normal: 1
        case .spacious: 1.5
        }
    }
}

/// Light / dark / follow the system, for the panel and AI Hub Bar's windows.
enum PanelTheme: String, CaseIterable, Sendable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: String(localized: "Как в системе")
        case .light: String(localized: "Светлая")
        case .dark: String(localized: "Тёмная")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// `preferredColorScheme` doesn't reach the `MenuBarExtra` window (the panel stayed light with «Тёмная»),
    /// so the panel sets its window's appearance as well.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Background of the menu bar panel: the system's menu material, or Liquid Glass like Control Center
/// (macOS 26+, `PanelGlass`).
enum PanelBackground: String, CaseIterable, Sendable {
    case standard, glass

    var title: String {
        switch self {
        case .standard: String(localized: "Обычный")
        case .glass: String(localized: "Стекло")
        }
    }
}

/// Blocks of the panel that can be hidden.
enum PanelBlock: String, CaseIterable, Identifiable, Sendable {
    case limits, sessions, calendar, projects, commands, resources, keepAwake, quickCommands, toggles, clipboard, notes, skills

    /// The module a block from before profiles stands for — for reading old settings and files.
    var module: ModuleKind? {
        switch self {
        case .limits: .limits
        case .sessions: .sessions
        case .calendar: .upcoming
        case .projects: .projects
        case .commands: .reports
        case .resources, .keepAwake, .quickCommands, .toggles, .clipboard, .notes, .skills: nil
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .limits: String(localized: "Лимиты")
        case .sessions: String(localized: "Сессии")
        case .calendar: String(localized: "Ближайшее (календарь)")
        case .projects: String(localized: "Проекты")
        case .commands: String(localized: "Команды")
        case .resources: String(localized: "Ресурсы Mac")
        case .keepAwake: String(localized: "Не спать")
        case .quickCommands: String(localized: "Быстрые команды")
        case .toggles: String(localized: "Быстрые переключатели")
        case .clipboard: String(localized: "История буфера")
        case .notes: String(localized: "Заметки")
        case .skills: String(localized: "Скиллы")
        }
    }
}

extension PanelBlock {
    /// Folded blocks, kept in `collapsedBlocks` as «limits,projects».
    static func collapsed(in raw: String) -> Set<PanelBlock> {
        Set(raw.split(separator: ",").compactMap { PanelBlock(rawValue: String($0)) })
    }

    static func toggling(_ block: PanelBlock, in raw: String) -> String {
        var set = collapsed(in: raw)
        if set.contains(block) { set.remove(block) } else { set.insert(block) }
        return allCases.filter(set.contains).map(\.rawValue).joined(separator: ",")
    }
}

/// A panel block's title that folds the block — the panel gets tall on a laptop screen. A click toggles it,
/// and the choice is kept between openings.
struct BlockTitle: View {
    @Environment(\.panelCalm) private var panelCalm
    let block: PanelBlock
    let title: LocalizedStringKey
    /// A block with nothing under its title has no arrow to fold it.
    var foldable = true
    @AppStorage(StorageKey.collapsedBlocks) private var collapsedRaw = ""
    @Environment(\.panelTextScale) private var scale
    @Environment(\.panelGlass) private var glass
    @State private var isHovered = false

    var body: some View {
        let collapsed = PanelBlock.collapsed(in: collapsedRaw).contains(block)
        Button {
            withAnimation(panelCalm ? nil : .snappy(duration: 0.2)) { collapsedRaw = PanelBlock.toggling(block, in: collapsedRaw) }
        } label: {
            // Design D: a small grey title over the rows; the fold arrow after it, shown on hover and while folded.
            HStack(spacing: 4) {
                Text(title)
                    .scaledFont(size: 11.5, weight: .semibold)
                Image(systemName: "chevron.right")
                    .scaledFont(size: 8.5, weight: .bold)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .flipsForRightToLeftLayoutDirection(true)
                    .opacity(foldable && (collapsed || isHovered) ? 1 : 0)
            }
            // Tall enough for whatever stands beside a title: folded blocks come out the same height.
            .frame(minHeight: max(20, 16 * scale))
            // Grey disappears on glass over a bright window: there the title stays near the text's colour.
            .foregroundStyle(glass ? Color.primary.opacity(0.75) : Design.Base.secondary.color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!foldable)
        .onHover { isHovered = $0 }
        .help(collapsed ? String(localized: "Развернуть") : String(localized: "Свернуть"))
    }
}

/// A notice in the panel (no notifications, no profile, «Что нового»…) sits on a soft rounded card.
/// With the glass background it becomes a glass tile, like Control Center's.
/// The blocks themselves lie flat on the panel under their titles (design D, 2026-12-01): `panelSection()`.
private struct PanelCard: ViewModifier {
    var flat = false
    @Environment(\.panelGlass) private var glass

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if glass, #available(macOS 26.0, *) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                // A tint of the window colour keeps text readable over whatever is behind the panel.
                .glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.45)), in: shape)
                .padding(.horizontal, 8)
        } else if flat {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        } else {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(Color.primary.opacity(0.055)))
                .padding(.horizontal, 8)
        }
    }
}

/// The panel's cards inside one `GlassEffectContainer` when they are glass, so the tiles render together.
private struct PanelGlassGroup: ViewModifier {
    @Environment(\.panelGlass) private var glass

    func body(content: Content) -> some View {
        if glass, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 4) { content }
        } else {
            content
        }
    }
}

extension View {
    func panelCard() -> some View { modifier(PanelCard()) }
    /// A block of the panel: flat under its title, a glass tile on glass.
    func panelSection() -> some View { modifier(PanelCard(flat: true)) }
    func panelGlassGroup() -> some View { modifier(PanelGlassGroup()) }
}

extension EnvironmentValues {
    @Entry var panelTextScale: CGFloat = 1
    @Entry var panelDensity: CGFloat = 1
    /// The panel draws glass instead of the system background — cards turn into glass tiles.
    @Entry var panelGlass = false
    /// False while the panel is closed: its views stay alive then, and an animation that repeats (the pulse of a
    /// working session) would keep drawing frames nobody sees.
    @Entry var panelIsShown = true
    /// «Уменьшение движения» or the panel's own «анимации» switch off: blocks fold and open at once.
    @Entry var panelCalm = false
}

/// macOS sizes of the system text styles, in points.
enum ScaledFont {
    static func baseSize(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline, .body: 13
        case .callout: 12
        case .subheadline: 11
        // macOS draws these at 10 pt; the 1.0 mock-ups' smallest text is 11–12 px, and 10 read as too small.
        case .footnote, .caption, .caption2: 11
        @unknown default: 13
        }
    }

    static func font(_ style: Font.TextStyle, scale: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        let defaultWeight: Font.Weight = style == .headline ? .bold : .regular
        return .system(size: (baseSize(style) * scale).rounded(), weight: weight ?? defaultWeight, design: design ?? .default)
    }
}

private struct ScaledFontModifier: ViewModifier {
    @Environment(\.panelTextScale) private var scale
    let style: Font.TextStyle?
    let size: CGFloat?
    let weight: Font.Weight?
    let design: Font.Design?

    func body(content: Content) -> some View {
        if let size {
            content.font(.system(size: (size * scale).rounded(), weight: weight ?? .regular, design: design ?? .default))
        } else {
            content.font(ScaledFont.font(style ?? .body, scale: scale, weight: weight, design: design))
        }
    }
}

extension View {
    /// A system text style scaled by the panel's text size setting.
    func scaledFont(_ style: Font.TextStyle, weight: Font.Weight? = nil, design: Font.Design? = nil) -> some View {
        modifier(ScaledFontModifier(style: style, size: nil, weight: weight, design: design))
    }

    /// A fixed point size scaled by «Масштаб интерфейса».
    func scaledFont(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> some View {
        modifier(ScaledFontModifier(style: nil, size: size, weight: weight, design: design))
    }

    /// Vertical padding scaled by the density setting.
    func densityPadding(_ base: CGFloat) -> some View {
        modifier(DensityPadding(base: base))
    }
}

private struct DensityPadding: ViewModifier {
    @Environment(\.panelDensity) private var density
    let base: CGFloat

    func body(content: Content) -> some View {
        content.padding(.vertical, (base * density).rounded())
    }
}

extension View {
    /// A window of the app at «Масштаб интерфейса»: its fonts, its plain text and its controls.
    func interfaceScale(_ scale: CGFloat) -> some View {
        environment(\.panelTextScale, scale)
            .font(ScaledFont.font(.body, scale: scale))
            .controlSize(scale >= 1.15 ? .large : scale < 1 ? .small : .regular)
    }
}
