import AppKit
import SwiftUI

/// The 1.0 design tokens (docs/design/tokens.json; SPEC-1.0 «The new design»): one set of names and colours for the
/// main window, the panel and the phone. `DesignTokensTests` keeps these values and the JSON file the same.
enum Design {
    /// A colour with its light and dark value, as hex.
    struct Pair: Equatable, Sendable {
        let light: String
        let dark: String

        var color: Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map {
                    $0 == .darkAqua || $0 == .vibrantDark
                } ?? false
                return NSColor(hex: dark ? self.dark : self.light)
            })
        }
    }

    struct ComputerColor: Equatable, Sendable {
        let name: String
        let pair: Pair
    }

    /// A colour per computer: this Mac is the first, the others follow in their order in Settings.
    static let computers: [ComputerColor] = [
        .init(name: "indigo", pair: .init(light: "#5E5CE6", dark: "#8E8AFF")),
        .init(name: "teal", pair: .init(light: "#0F9D9A", dark: "#2EC4C0")),
        .init(name: "pink", pair: .init(light: "#D9366E", dark: "#FF5C8F")),
        .init(name: "purple", pair: .init(light: "#9B51E0", dark: "#BF7BFF")),
        .init(name: "blue", pair: .init(light: "#2B9BD6", dark: "#5BBCF0")),
        .init(name: "brown", pair: .init(light: "#A0703C", dark: "#C99A66")),
        .init(name: "olive", pair: .init(light: "#6E8F1F", dark: "#9BBF45")),
        .init(name: "amber", pair: .init(light: "#D98A00", dark: "#F5A623")),
    ]

    /// The colour at `index`, wrapping around.
    static func computerToken(_ index: Int) -> ComputerColor {
        computers[((index % computers.count) + computers.count) % computers.count]
    }

    static func computer(_ index: Int) -> Color {
        computerToken(index).pair.color
    }

    /// What a session or a task is doing. Always shown with its word (`title`), never by colour alone.
    enum State: String, CaseIterable, Sendable {
        case running, waiting, done, ended, error, stuck

        var tint: Pair {
            switch self {
            case .running: .init(light: "#0062CC", dark: "#4C9BFF")
            case .waiting: .init(light: "#B35500", dark: "#FFB547")
            case .done: .init(light: "#1F7A3A", dark: "#5BD38A")
            case .ended: .init(light: "#6E6E73", dark: "#98989D")
            case .error: .init(light: "#C4251C", dark: "#FF6961")
            case .stuck: .init(light: "#8A6100", dark: "#E0B341")
            }
        }

        var chip: Pair {
            switch self {
            case .running: .init(light: "#E3EDFA", dark: "#1C2F48")
            case .waiting: .init(light: "#FCEBDA", dark: "#3D2C12")
            case .done: .init(light: "#E2F2E7", dark: "#173323")
            case .ended: .init(light: "#EDEDF0", dark: "#222226")
            case .error: .init(light: "#FDECEB", dark: "#47201E")
            case .stuck: .init(light: "#F6EED5", dark: "#3D3317")
            }
        }

        var chipText: Pair {
            switch self {
            case .running: .init(light: "#0062CC", dark: "#8DBDFF")
            case .waiting: .init(light: "#8A4100", dark: "#FFC266")
            case .done: .init(light: "#1F7A3A", dark: "#7EE0A6")
            case .ended: .init(light: "#4A4A4F", dark: "#C7C7CC")
            case .error: .init(light: "#A3201A", dark: "#FF9C96")
            case .stuck: .init(light: "#6B4B00", dark: "#F0CE73")
            }
        }
    }

    /// A limit's bar: green up to 50 %, orange up to 80 %, red above — as in the menu bar.
    static func limit(_ percent: Double) -> Pair {
        if percent <= 50 { return .init(light: "#1F7A3A", dark: "#5BD38A") }
        if percent <= 80 { return .init(light: "#B35500", dark: "#FFB547") }
        return .init(light: "#C4251C", dark: "#FF6961")
    }

    /// Variant D (chosen 2026-11-30): graphite and glass in the dark, the same layout in light.
    enum Base {
        /// Behind everything: the window itself.
        static let window = Pair(light: "#F5F5F7", dark: "#0B0B0D")
        /// A section's own background.
        static let background = Pair(light: "#FAFAFB", dark: "#111114")
        static let sidebar = Pair(light: "#ECECEE", dark: "#16161A")
        static let card = Pair(light: "#FFFFFF", dark: "#18181C")
        /// The chosen row.
        static let selected = Pair(light: "#EBEBEE", dark: "#222226")
        static let text = Pair(light: "#1D1D1F", dark: "#ECECEE")
        static let secondary = Pair(light: "#6E6E73", dark: "#9C9CA5")
        static let separator = Pair(light: "#E4E4E7", dark: "#242428")
        static let action = Pair(light: "#0062CC", dark: "#4C9BFF")
        /// The one main button: dark on light, light on dark.
        static let primary = Pair(light: "#1D1D1F", dark: "#F2F2F4")
        static let onPrimary = Pair(light: "#FFFFFF", dark: "#111114")
    }

    /// The narrower pane of a section — the list beside a page, or the chosen item beside a list — one width in
    /// every section, so the divider does not jump when the section changes.
    static let sidePane: CGFloat = 380
    /// How narrow the side pane gets in a narrow window before the other pane is squeezed (`sidePaneFrame`).
    static let sidePaneMin: CGFloat = 280
    /// Where the width the side pane was dragged to is kept (`PaneDivider`); 0 or none — the design's.
    static let sidePaneWidthKey = "sidePaneWidth"
    /// The other pane's least width, times «Масштаб интерфейса»: a session row keeps its name readable beside its
    /// figures.
    static let mainPaneMin: CGFloat = 330

    enum Radius {
        static let small: CGFloat = 7
        static let medium: CGFloat = 10
        static let large: CGFloat = 12
    }
}

extension NSColor {
    /// `#RRGGBB`; black for anything else.
    convenience init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = digits.count == 6 ? UInt32(digits, radix: 16) ?? 0 : 0
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
