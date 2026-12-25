import SwiftUI

/// What changed in the version a person just updated to: a card on top of the panel, once, until «Понятно».
/// Release 0.10 moved three Settings pages and went out without a word (Oleh, 2026-11-10: the app is on other
/// people's Macs). The lines here are for whoever knew the previous version; the full list is in
/// `docs/release-notes/` and goes to the release page and Sparkle's window (scripts/release.sh).
enum WhatsNew {
    /// Changes with a release that has something to say; a release without news keeps the old value and shows nothing.
    static let version = "0.18"

    static var items: [String] {
        [String(localized: "Сессии Claude Code: из AI Hub Bar можно написать в сессию, открытую в приложении Claude или Терминале, продолжить закрытую («Можно продолжить» в главном окне) и начать новую (⌘N) — на этом Mac или на связанном компьютере."),
         String(localized: "Утилиты Mac убраны — AI Hub Bar теперь только про AI: нет модулей «Ресурсы Mac», «Не спать», «Быстрые переключатели», «Раскладка», «История буфера», «Заметки» и «Быстрые команды», нет «Диска» в строке меню. Ваши заметки, команды и настройки этих модулей не удалены."),
         String(localized: "Mac по-прежнему может не засыпать, пока работает Claude: Настройки → «Сессии агентов» → «Пока работает Claude (сессия или фоновая задача)»."),
         String(localized: "Настройки, «Справка» и помощник первого запуска — в новом оформлении. Страницы и настройки на прежних местах; в боковой панели Настроек есть поиск (⌘F)."),
         String(localized: "Gemini: точную квоту теперь показывает только Antigravity, переключатель «Точная квота через вход Gemini CLI» убран. Запросы Gemini CLI за сутки считаются по-прежнему.")]
    }

    /// Shown to whoever already had a profile and has not seen this version's card. A new person has nothing to compare
    /// with: the assistant marks the card seen.
    static func shouldShow(seen: String, hasProfiles: Bool) -> Bool { hasProfiles && seen != version }
}

struct WhatsNewView: View {
    @AppStorage(StorageKey.whatsNewSeen) private var seen = ""
    @Environment(\.openSettingsPage) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(.attention)
                Text("Что нового").scaledFont(.callout, weight: .semibold)
                Spacer(minLength: 0)
            }
            ForEach(WhatsNew.items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "•").foregroundStyle(Design.Base.secondary.color)
                    Text(verbatim: item)
                        .scaledFont(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Открыть настройки") {
                    seen = WhatsNew.version
                    openSettings(.show)
                }
                Button("Понятно") { seen = WhatsNew.version }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
