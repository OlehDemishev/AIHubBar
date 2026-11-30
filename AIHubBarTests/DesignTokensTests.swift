import AppKit
import Foundation
import Testing
@testable import AIHubBar

/// The Swift tokens and docs/design/tokens.json — the file the phone app takes — say the same.
struct DesignTokensTests {
    nonisolated(unsafe) private static let file: [String: Any] = {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/design/tokens.json")
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }()

    private func pair(_ value: Any?) -> Design.Pair? {
        guard let object = value as? [String: Any], let light = object["light"] as? String, let dark = object["dark"] as? String
        else { return nil }
        return Design.Pair(light: light, dark: dark)
    }

    @Test func computerColors() throws {
        let list = try #require(Self.file["computer"] as? [[String: Any]])
        #expect(list.count == Design.computers.count)
        for (entry, token) in zip(list, Design.computers) {
            #expect(entry["name"] as? String == token.name)
            #expect(pair(entry) == token.pair, "\(token.name)")
        }
    }

    @Test func states() throws {
        let states = try #require(Self.file["state"] as? [String: Any])
        #expect(Set(states.keys) == Set(Design.State.allCases.map(\.rawValue)))
        for state in Design.State.allCases {
            let entry = try #require(states[state.rawValue] as? [String: Any])
            #expect(pair(entry) == state.tint, "\(state)")
            #expect(pair(entry["chip"]) == state.chip, "\(state) chip")
            #expect(pair(entry["chipText"]) == state.chipText, "\(state) chip text")
        }
    }

    @Test func limitsAndBase() throws {
        let limit = try #require(Self.file["limit"] as? [String: Any])
        #expect(pair(limit["low"]) == Design.limit(50))
        #expect(pair(limit["middle"]) == Design.limit(51))
        #expect(pair(limit["middle"]) == Design.limit(80))
        #expect(pair(limit["high"]) == Design.limit(81))
        let base = try #require(Self.file["base"] as? [String: Any])
        #expect(pair(base["background"]) == Design.Base.background)
        #expect(pair(base["sidebar"]) == Design.Base.sidebar)
        #expect(pair(base["card"]) == Design.Base.card)
        #expect(pair(base["text"]) == Design.Base.text)
        #expect(pair(base["secondary"]) == Design.Base.secondary)
        #expect(pair(base["separator"]) == Design.Base.separator)
        #expect(pair(base["action"]) == Design.Base.action)
        #expect(pair(base["window"]) == Design.Base.window)
        #expect(pair(base["selected"]) == Design.Base.selected)
        #expect(pair(base["primary"]) == Design.Base.primary)
        #expect(pair(base["onPrimary"]) == Design.Base.onPrimary)
    }

    @Test func computerIndexWraps() {
        #expect(Design.computers[0].name == "indigo")
        #expect(Design.computerToken(8) == Design.computerToken(0))
        #expect(Design.computerToken(-1) == Design.computerToken(7))
    }

    @Test func hexColours() {
        let color = NSColor(hex: "#0062CC")
        #expect(abs(color.redComponent - 0) < 0.01 && abs(color.greenComponent - 98.0 / 255) < 0.01 && abs(color.blueComponent - 204.0 / 255) < 0.01)
        #expect(NSColor(hex: "nonsense").redComponent == 0)
    }

    /// Text on its chip, a state's tint and the secondary text on a card stay readable (4.5:1, WCAG AA).
    @Test func contrast() {
        func luminance(_ hex: String) -> Double {
            let color = NSColor(hex: hex)
            func channel(_ value: CGFloat) -> Double {
                let v = Double(value)
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(color.redComponent) + 0.7152 * channel(color.greenComponent) + 0.0722 * channel(color.blueComponent)
        }
        func ratio(_ a: String, _ b: String) -> Double {
            let (x, y) = (luminance(a), luminance(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for state in Design.State.allCases {
            #expect(ratio(state.chipText.light, state.chip.light) >= 4.5, "\(state) light")
            #expect(ratio(state.chipText.dark, state.chip.dark) >= 4.5, "\(state) dark")
        }
        #expect(ratio(Design.Base.secondary.light, Design.Base.card.light) >= 4.5)
        #expect(ratio(Design.Base.secondary.dark, Design.Base.card.dark) >= 4.5)
        #expect(ratio("#FFFFFF", Design.Base.action.light) >= 4.5)
        // Variant D: text on the section and on the chosen row, the main button's label on it.
        #expect(ratio(Design.Base.text.dark, Design.Base.selected.dark) >= 4.5)
        #expect(ratio(Design.Base.secondary.dark, Design.Base.background.dark) >= 4.5)
        #expect(ratio(Design.Base.secondary.light, Design.Base.background.light) >= 4.5)
        #expect(ratio(Design.Base.onPrimary.light, Design.Base.primary.light) >= 4.5)
        #expect(ratio(Design.Base.onPrimary.dark, Design.Base.primary.dark) >= 4.5)
    }
}
