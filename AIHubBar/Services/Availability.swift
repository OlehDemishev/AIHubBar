import Observation

/// Features that are built but that ordinary users can't use yet (Oleh, 2026-12-08), in one place. A feature that is
/// not available is only hidden: its code stays and keeps working, and testers with Settings → General → «Бета-версии»
/// on (`AppSettings.betaUpdates`) see and use it as before.
///
/// The day a feature ships, set its line in `Released` to `true`: nothing else has to change.
enum Availability {
    /// Ready for everyone. Each line is the one switch for its feature.
    enum Released {
        /// The phone and tablet app (the AIHubBar-mobile repository): not in the App Store or Google Play yet.
        static let phoneApp = false
        /// AI Hub Bar Pro, the paid hosted relay: it can't be bought yet.
        static let pro = false
        /// The Windows app (`desktop/`): an unsigned pre-release that lags behind the Mac. The Mac app offers nothing
        /// of it today; anything that comes to offer it is gated by `windowsApp`.
        static let windowsApp = false
    }

    /// Linking a phone or a tablet, and the phones in texts: «Привязать телефон», «Телефон или планшет» in «Добавить
    /// устройство», the phones in «Компьютеры». Linking another computer (SSH, the account, a code) doesn't depend on it.
    @MainActor static var phoneApp: Bool { Beta.shared.shows(Released.phoneApp) }
    /// Mentions of AI Hub Bar Pro.
    @MainActor static var pro: Bool { Beta.shared.shows(Released.pro) }
    /// Mentions that offer the Windows app.
    @MainActor static var windowsApp: Bool { Beta.shared.shows(Released.windowsApp) }

    /// Whether a feature shows: released, or the person tests betas.
    static func shows(released: Bool, beta: Bool) -> Bool { released || beta }

    /// «Бета-версии» as the flags read it, kept by `AppContainer.followBetaUpdates`. Observable: a view that read a
    /// flag draws again when the setting changes. Code off the main actor reads `Released` alone.
    @MainActor
    @Observable
    final class Beta {
        static let shared = Beta()

        var isOn = false

        func shows(_ released: Bool) -> Bool { Availability.shows(released: released, beta: isOn) }
    }
}
