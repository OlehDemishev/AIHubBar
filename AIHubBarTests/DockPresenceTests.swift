import Foundation
import Testing
@testable import AIHubBar

/// The Dock icon setting and the main window's key (1.0).
@MainActor
struct DockPresenceTests {
    @Test func policy() {
        #expect(DockIcon.whileOpen.policy(windowOpen: false) == .accessory)
        #expect(DockIcon.whileOpen.policy(windowOpen: true) == .regular)
        #expect(DockIcon.always.policy(windowOpen: false) == .regular)
        #expect(DockIcon.always.policy(windowOpen: true) == .regular)
    }

    @Test func savedWithDefaults() {
        let defaults = UserDefaults(suiteName: "dock-presence-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        // Nothing changes for people who had the app before: only while the window is open, and no new key.
        #expect(settings.dockIcon == .whileOpen)
        #expect(settings.mainWindowHotKey == .off)
        settings.dockIcon = .always
        settings.mainWindowHotKey = .optionCommandO
        let again = AppSettings(defaults: defaults)
        #expect(again.dockIcon == .always && again.mainWindowHotKey == .optionCommandO)
    }

    /// The main window's keys never take one of the app's other keys.
    @Test func keysOfTheirOwn() {
        let others = Set(PanelHotKey.allCases.filter { $0 != .off }.map { KeyCombo(keyCode: $0.keyCode, modifiers: $0.modifiers) })
            .union(OpenPanelHotKey.allCases.filter { $0 != .off }.map { KeyCombo(keyCode: $0.keyCode, modifiers: $0.modifiers) })
            .union(QuickPromptHotKey.allCases.filter { $0 != .off }.map { KeyCombo(keyCode: $0.keyCode, modifiers: $0.modifiers) })
        for key in MainWindowHotKey.allCases where key != .off {
            #expect(!others.contains(KeyCombo(keyCode: key.keyCode, modifiers: key.modifiers)), "\(key.title)")
        }
    }
}
