import AppKit

/// When AI Hub Bar shows in the Dock and ⌘Tab (1.0). It is a menu bar app first: by default the icon is there only
/// while the main window is open; «Всегда» keeps it, and a click on it opens the main window.
enum DockIcon: String, CaseIterable, Sendable {
    case whileOpen, always

    var title: String {
        switch self {
        case .whileOpen: String(localized: "Пока открыт пульт")
        case .always: String(localized: "Всегда")
        }
    }

    /// The activation policy for this setting, with the main window open or not.
    func policy(windowOpen: Bool) -> NSApplication.ActivationPolicy {
        self == .always || windowOpen ? .regular : .accessory
    }
}

/// Keeps the app's activation policy in step with the setting and the main window.
@MainActor
enum DockPresence {
    static var setting: () -> DockIcon = { .whileOpen }

    static var windowOpen = false {
        didSet { update() }
    }

    /// Does nothing before the app object exists (while `App.init` runs `NSApp` is nil).
    static func update() {
        guard MainWindowFeature.isOn, let app = NSApp else { return }
        let policy = setting().policy(windowOpen: windowOpen)
        if app.activationPolicy() != policy { app.setActivationPolicy(policy) }
    }
}
