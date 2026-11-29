import SwiftUI

/// What changed in the version a person just updated to: a card on top of the panel, once, until «Понятно».
/// Release 0.10 moved three Settings pages and went out without a word (Oleh, 2026-11-10: the app is on other
/// people's Macs). The lines here are for whoever knew the previous version; the full list is in
/// `docs/release-notes/` and goes to the release page and Sparkle's window (scripts/release.sh).
enum WhatsNew {
    /// Changes with a release that has something to say; a release without news keeps the old value and shows nothing.
    static let version = "0.16"

    static var items: [String] {
        [String(localized: "«Где выполнить» в «Быстром запросе»: задача уходит в фон на другой Mac или сервер — проект переносится туда сам, итог приходит уведомлением, ветку можно забрать сюда."),
         String(localized: "Окно «Компьютеры» (значок справа в «На других компьютерах»): проекты и фоновые задачи каждого компьютера, новая сессия там и его цвет в панели."),
         String(localized: "Сессии и задачи других компьютеров — своим разделом под сессиями этого Mac; сверху те, что ждут ответа, дальше — по вашему последнему запросу."),
         String(localized: "Задачу на другой компьютер можно дать из чата Claude (MCP-сервер AI Hub Bar) и командой /run в Telegram."),
         String(localized: "Скиллы: «Создать скилл» своими словами, «Похожие скиллы» и сколько каждый скилл добавляет к каждой сессии («Порядок»).")]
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
                Image(systemName: "sparkles").foregroundStyle(.orange)
                Text("Что нового").scaledFont(.callout, weight: .semibold)
                Spacer(minLength: 0)
            }
            ForEach(WhatsNew.items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "•").foregroundStyle(.secondary)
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
