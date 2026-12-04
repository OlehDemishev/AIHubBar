import AppKit
import SwiftUI

// The parts every section of the main window is built from in variant D (the mock-ups chosen 2026-11-30): a search
// bar on top, a dense list of rows with icon tiles, the chosen item on the right, an action bar at the bottom with
// its keys. Colours come from `Design` (docs/design/tokens.json).

/// A key as the action bar and the hints show it: «⌘», «↩».
struct KeyCap: View {
    let key: String
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        Text(verbatim: key)
            .scaledFont(size: 11, weight: .medium)
            .foregroundStyle(Design.Base.secondary.color)
            .frame(minWidth: 18 * scale, minHeight: 20 * scale)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Design.Base.text.color.opacity(0.07)))
            .accessibilityHidden(true)
    }
}

/// Keys side by side: ["⌘", "↩"].
struct KeyCaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) { ForEach(keys, id: \.self) { KeyCap(key: $0) } }
    }
}

/// A small rounded square with a symbol on a vertical gradient: a row's state, a service, a computer.
struct GlassTile: View {
    let symbol: String
    let top: Color
    let bottom: Color
    var glyph: Color = .white
    var size: CGFloat = 26
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        let size = size * scale
        return RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .top) {
                // Light catching the top edge.
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.25), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
            }
            .overlay { Image(systemName: symbol).scaledFont(size: size * 0.46, weight: .semibold).foregroundStyle(glyph) }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// A state's tile: its tint, a shade darker at the bottom.
    static func state(_ state: Design.State, size: CGFloat = 26) -> GlassTile {
        let symbol = switch state {
        case .running: "play.fill"
        case .waiting: "exclamationmark"
        case .done: "checkmark"
        case .ended: "stop.fill"
        case .error: "xmark"
        case .stuck: "hourglass"
        }
        let tint = state.tint.color
        let dark = state == .waiting || state == .done
        return GlassTile(symbol: symbol, top: tint.opacity(0.92), bottom: tint, glyph: dark ? .black.opacity(0.78) : .white, size: size)
    }
}

/// The big search field across the top of a section, with what sits on its right.
struct SectionSearchBar<Trailing: View>: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        // A narrow window (or a large «Масштаб интерфейса») drops the figures before anything is cut off (the lists
        // show the same counts), then folds the tabs into a menu and the main button's keys (`barCompact`).
        ViewThatFits(in: .horizontal) {
            row(figures: true)
            row(figures: false)
            row(figures: false, compact: true)
        }
        .padding(.horizontal, 18)
        .frame(height: 58 * scale)
        .background { TitleBarArea() }
        .overlay(alignment: .bottom) { Rectangle().fill(Design.Base.separator.color).frame(height: 1) }
    }

    private func row(figures: Bool, compact: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .scaledFont(size: 15, weight: .medium)
                .foregroundStyle(Design.Base.secondary.color)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .scaledFont(size: 16)
                .focused(focus)
                .frame(minWidth: (compact ? 110 : 160) * scale, idealWidth: 220 * scale, maxWidth: .infinity)
            trailing()
                .environment(\.barFiguresShown, figures)
                .environment(\.barCompact, compact)
        }
    }
}

extension EnvironmentValues {
    /// False when the search bar has no room for its `BarStat`s.
    @Entry var barFiguresShown = true
    /// True when even without its figures the search bar has no room: `ChoiceBar` becomes a menu and
    /// `PrimaryBarButton` loses its keys.
    @Entry var barCompact = false
}

/// «Работают 3» in the search bar: a quiet word and a number.
struct BarStat: View {
    let title: LocalizedStringKey
    let value: String
    var tint: Color?
    @Environment(\.barFiguresShown) private var shown

    var body: some View {
        if shown {
            HStack(spacing: 5) {
                Text(title).foregroundStyle(Design.Base.secondary.color)
                Text(verbatim: value).fontWeight(.semibold).foregroundStyle(tint ?? Design.Base.text.color).monospacedDigit()
            }
            .scaledFont(size: 12)
            .fixedSize()
        }
    }
}

extension View {
    /// A section's side pane: its full width while the other pane has `Design.mainPaneMin`, then narrower down to
    /// `Design.sidePaneMin`, so a narrow window or a large «Масштаб интерфейса» squeezes it instead of cutting the
    /// window's content off at both edges. Its row needs `sidePaneRow()`.
    func sidePaneFrame() -> some View { modifier(SidePaneFrame()) }

    /// The row of a section's two panes: lets its `sidePaneFrame` know how wide the row is, unless the main window
    /// gave the width of its column already.
    func sidePaneRow() -> some View { modifier(SidePaneRow()) }
}

extension EnvironmentValues {
    /// The width of the row of a section's two panes, once it is laid out.
    @Entry var sidePaneRowWidth: CGFloat?
}

private struct SidePaneRow: ViewModifier {
    @Environment(\.sidePaneRowWidth) private var given
    @State private var width: CGFloat?

    func body(content: Content) -> some View {
        content
            .environment(\.sidePaneRowWidth, given ?? width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct SidePaneFrame: ViewModifier {
    @Environment(\.panelTextScale) private var scale
    @Environment(\.sidePaneRowWidth) private var row
    @AppStorage(Design.sidePaneWidthKey) private var dragged = 0.0

    func body(content: Content) -> some View {
        content.frame(width: Self.width(dragged: dragged, scale: scale, row: row))
    }

    /// The width the person dragged the divider to (0: none), else the design's; the other pane and the 1-point line
    /// keep their room first, down to `Design.sidePaneMin`.
    static func width(dragged: Double, scale: CGFloat, row: CGFloat?) -> CGFloat {
        let wanted = dragged > 0 ? CGFloat(dragged) : Design.sidePane * min(scale, 1.15)
        return min(wanted, max(Design.sidePaneMin, spare(scale: scale, row: row) ?? wanted))
    }

    static func spare(scale: CGFloat, row: CGFloat?) -> CGFloat? { row.map { $0 - Design.mainPaneMin * scale - 1 } }
}

/// The line between a section's two panes. Dragged, it sets the side pane's width — one width for every section,
/// kept between launches; a double click gives the side pane the design's width back.
struct PaneDivider: View {
    enum Side { case leading, trailing }
    /// Where the side pane is: on the left of the line or on its right.
    let side: Side
    @Environment(\.panelTextScale) private var scale
    @Environment(\.sidePaneRowWidth) private var row
    @AppStorage(Design.sidePaneWidthKey) private var dragged = 0.0
    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle().fill(Design.Base.separator.color).frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        guard inside != hovering else { return }
                        hovering = inside
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
                    .gesture(TapGesture(count: 2).onEnded { dragged = 0 }.exclusively(before: drag))
            }
            .zIndex(1)
            .accessibilityHidden(true)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let from = start ?? SidePaneFrame.width(dragged: dragged, scale: scale, row: row)
                start = from
                let moved = side == .leading ? value.translation.width : -value.translation.width
                let most = SidePaneFrame.spare(scale: scale, row: row) ?? .greatestFiniteMagnitude
                dragged = Double(max(Design.sidePaneMin, min(from + moved, most)).rounded())
            }
            .onEnded { _ in start = nil }
    }
}

/// The top bar of a section stands where a window's title bar is: dragging it moves the window and a double click
/// does what System Settings → Desktop & Dock asks for a title bar (zoom, minimize or nothing).
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitleBarView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TitleBarView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return super.mouseDown(with: event) }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}

/// The one main button of a section: dark on light, light on dark, with its key.
struct PrimaryBarButton: View {
    let title: LocalizedStringKey
    let keys: [String]
    let action: () -> Void
    @Environment(\.panelTextScale) private var scale
    @Environment(\.barCompact) private var compact

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).fontWeight(.semibold)
                HStack(spacing: 2) {
                    ForEach(compact ? [] : keys, id: \.self) { key in
                        Text(verbatim: key)
                            .scaledFont(size: 11, weight: .medium)
                            .foregroundStyle(Design.Base.onPrimary.color.opacity(0.6))
                    }
                }
                .accessibilityHidden(true)
            }
            .scaledFont(size: 13)
            .foregroundStyle(Design.Base.onPrimary.color)
            .padding(.horizontal, 12)
            .frame(height: 30 * scale)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Design.Base.primary.color))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }
}

/// Pressing shrinks a little, at once: the interface heard the click.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// «Работают · 3» over a part of the list.
struct ListSectionTitle: View {
    let title: String

    var body: some View {
        Text(verbatim: title)
            .scaledFont(size: 11.5, weight: .semibold)
            .foregroundStyle(Design.Base.secondary.color)
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row's frame: the chosen one on its own background, all of them the same height.
struct ListRowFrame<Content: View>: View {
    let isSelected: Bool
    var height: CGFloat = 46
    @ViewBuilder var content: () -> Content
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 12)
            .frame(minHeight: height * scale)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Design.Base.selected.color)
                }
            }
            .contentShape(Rectangle())
    }
}

/// A computer's name on its colour, small: «Mac mini».
struct ComputerTag: View {
    let name: String
    let colorIndex: Int

    var body: some View {
        Text(verbatim: name)
            .scaledFont(size: 11.5, weight: .medium)
            .foregroundStyle(Design.computer(colorIndex))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(Design.computer(colorIndex).opacity(0.15)))
            .frame(maxWidth: 130, alignment: .trailing)
            .help(name)
    }
}

/// One action of the bottom bar.
struct BarAction: Identifiable {
    let id: String
    let title: String
    var keys: [String] = []
    var shortcut: KeyboardShortcut?
    var isMain = false
    var isDestructive = false
    let perform: () -> Void
}

/// The bar at the bottom of a section: what is chosen on the left, its actions with their keys on the right.
struct ActionBar: View {
    let note: String
    let actions: [BarAction]
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        HStack(spacing: 14) {
            Text(verbatim: note)
                .scaledFont(size: 12.5)
                .foregroundStyle(Design.Base.secondary.color)
                .lineLimit(1)
            Spacer(minLength: 8)
            // The key caps go first when the window is narrow; the buttons and their shortcuts stay.
            ViewThatFits(in: .horizontal) {
                buttons(keys: true)
                buttons(keys: false)
                folded
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .frame(height: 44 * scale)
        .background(Design.Base.text.color.opacity(0.02))
        .overlay(alignment: .top) { Rectangle().fill(Design.Base.separator.color).frame(height: 1) }
    }

    /// The last step for a narrow window: the main action (else the first) as a button, the others in «Ещё».
    private var folded: some View {
        let main = actions.first(where: \.isMain) ?? actions.first
        let rest = actions.filter { $0.id != main?.id }
        return HStack(spacing: 14) {
            if !rest.isEmpty {
                Menu {
                    ForEach(rest) { action in
                        let item = Button(action.title, role: action.isDestructive ? .destructive : nil, action: action.perform)
                        if let shortcut = action.shortcut { item.keyboardShortcut(shortcut) } else { item }
                    }
                } label: {
                    Text("Ещё").scaledFont(size: 13)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize()
            }
            if let main {
                let button = Button(action: main.perform) {
                    Text(verbatim: main.title)
                        .fontWeight(.semibold)
                        .foregroundStyle(main.isDestructive ? Design.State.error.tint.color : Design.Base.text.color)
                        .scaledFont(size: 13)
                        .fixedSize()
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                if let shortcut = main.shortcut { button.keyboardShortcut(shortcut) } else { button }
            }
        }
    }

    private func buttons(keys: Bool) -> some View {
        HStack(spacing: 14) {
            ForEach(actions) { action in
                let button = Button(action: action.perform) {
                    HStack(spacing: 8) {
                        Text(verbatim: action.title)
                            .fontWeight(action.isMain ? .semibold : .regular)
                            .foregroundStyle(action.isDestructive ? Design.State.error.tint.color : Design.Base.text.color)
                        if keys && !action.keys.isEmpty { KeyCaps(keys: action.keys) }
                    }
                    .scaledFont(size: 13)
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                if let shortcut = action.shortcut { button.keyboardShortcut(shortcut) } else { button }
            }
        }
    }
}

/// A small figure in a frame of its own: «Контекст 41 %».
struct DetailTile<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // One line in every language, so the tiles of a row stay one height («IM HINTERGRUND»).
            Text(title).sectionCaption().lineLimit(1).minimumScaleFactor(0.75)
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Design.Base.text.color.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
    }
}

/// A thin bar in the limit colours.
struct ThinBar: View {
    let fraction: Double
    var color: Color?
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Design.Base.text.color.opacity(0.08))
                Capsule().fill(color ?? Design.limit(fraction * 100).color)
                    .frame(width: proxy.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// The state colours by what they say, for the places that used the system's orange, red, green and blue: the same
// tints as the tiles, the chips and the limit bars (`Design.State`).
extension Color {
    /// Something waits for the person, or is getting close to a limit.
    static let attention = Design.State.waiting.tint.color
    /// An error, a danger, a limit passed.
    static let failure = Design.State.error.tint.color
    /// Done, in order, far from a limit.
    static let success = Design.State.done.tint.color
    /// Working right now.
    static let activity = Design.State.running.tint.color
}

extension ShapeStyle where Self == Color {
    static var attention: Color { Color.attention }
    static var failure: Color { Color.failure }
    static var success: Color { Color.success }
    static var activity: Color { Color.activity }
}

extension View {
    /// A section's ground: its colour, a soft light from the top.
    func sectionBackground() -> some View {
        background {
            ZStack(alignment: .top) {
                Design.Base.background.color
                RadialGradient(colors: [Design.Base.text.color.opacity(0.035), .clear], center: .top, startRadius: 0, endRadius: 520)
                    .frame(height: 360)
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
        }
    }

    /// A small grey title in capitals over a figure or a part of a page in the main window: «КОНТЕКСТ».
    func sectionCaption() -> some View {
        scaledFont(size: 11, weight: .semibold).textCase(.uppercase).tracking(0.6)
            .foregroundStyle(Design.Base.secondary.color)
    }

    /// The same in the panel and its sheets, in the system's caption size.
    func panelCaption() -> some View {
        scaledFont(.caption, weight: .semibold).foregroundStyle(Design.Base.secondary.color).textCase(.uppercase)
    }

    /// A card on the section's ground with a hairline edge and a stripe of `stripe` down its leading side.
    func stripedCard(_ stripe: Color) -> some View {
        padding(14)
            .padding(.leading, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
            .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
            .overlay(alignment: .leading) { Capsule().fill(stripe).frame(width: 4).padding(.vertical, 12).padding(.leading, 4) }
    }

    /// A panel row's ground: lit under the pointer, a little while `held` (its project is open).
    func panelRowHover(_ isHovered: Bool, held: Bool = false) -> some View {
        background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(held ? 0.05 : isHovered ? 0.075 : 0)))
    }

    /// A status dot that glows while the thing is alive.
    func liveGlow(_ color: Color, on: Bool = true) -> some View {
        shadow(color: on ? color.opacity(0.7) : .clear, radius: on ? 5 : 0)
    }
}

/// A row's state in the panel's dense lists (design D): a dot — glowing while it works — when nothing is asked of
/// the person, a tile when something is (waiting, an error, stuck).
struct StateMark: View {
    let state: Design.State
    /// A tile with this symbol instead of the dot: a background run, a paused one.
    var symbol: String?
    var size: CGFloat = 20
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        if let symbol {
            GlassTile(symbol: symbol, top: state.tint.color.opacity(0.92), bottom: state.tint.color,
                      glyph: state == .waiting || state == .done ? .black.opacity(0.78) : .white, size: size)
        } else if [.waiting, .error, .stuck].contains(state) {
            GlassTile.state(state, size: size)
        } else {
            Circle()
                .fill(state.tint.color)
                .frame(width: 7 * scale, height: 7 * scale)
                .shadow(color: state == .running ? state.tint.color.opacity(0.7) : .clear, radius: 4)
                .frame(width: size * scale, height: size * scale)
                .accessibilityHidden(true)
        }
    }
}

/// A project's tile in the panel (design D): a folder, indigo while all is well, the state's colour when not.
struct ProjectTile: View {
    let health: Health
    var size: CGFloat = 20

    var body: some View {
        switch health {
        case .green: GlassTile(symbol: "folder.fill", top: Self.indigo.top.color, bottom: Self.indigo.bottom.color, size: size)
        case .yellow: GlassTile(symbol: "folder.fill", top: Design.State.waiting.tint.color.opacity(0.92), bottom: Design.State.waiting.tint.color,
                                glyph: .black.opacity(0.78), size: size)
        case .red: GlassTile(symbol: "exclamationmark", top: Design.State.error.tint.color.opacity(0.92), bottom: Design.State.error.tint.color, size: size)
        case .unknown: GlassTile(symbol: "folder.fill", top: Design.State.ended.tint.color.opacity(0.92), bottom: Design.State.ended.tint.color, size: size)
        }
    }

    /// The mock-up's project tile, #A3A0FF over #5E5CE6.
    static let indigo = (top: Design.Pair(light: "#8A87F5", dark: "#A3A0FF"), bottom: Design.Pair(light: "#4B49D1", dark: "#5E5CE6"))
}

extension Session.State {
    /// The design's state for a session's row.
    var design: Design.State {
        switch self {
        case .running: .running
        case .waiting: .waiting
        case .done: .done
        case .ended, .unknown: .ended
        case .error: .error
        }
    }
}

extension View {
    /// A window of its own in design D (logs, versions, calendar, help…): the section's ground under it, its lists,
    /// forms and text views without their system backgrounds so they lie on that ground.
    func designWindow() -> some View {
        scrollContentBackground(.hidden)
            .groupBoxStyle(DesignGroupBoxStyle())
            .sectionBackground()
    }
}

/// A group box in design D: its title small and grey over a card with a hairline edge.
struct DesignGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            configuration.label
                .scaledFont(size: 11.5, weight: .semibold)
                .foregroundStyle(Design.Base.secondary.color)
                .padding(.leading, 4)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous).fill(Design.Base.card.color))
                .overlay(RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
        }
    }
}
