import SwiftUI

/// What changed in the version a person just updated to: a card on top of the panel, once, until «Понятно».
/// Release 0.10 moved three Settings pages and went out without a word (Oleh, 2026-11-10: the app is on other
/// people's Macs). The lines here are for whoever knew the previous version; the full list is in
/// `docs/release-notes/` and goes to the release page and Sparkle's window (scripts/release.sh).
enum WhatsNew {
    /// Changes with a release that has something to say; a release without news keeps the old value and shows nothing.
    static let version = "0.16"

    static var items: [String] {
        [String(localized: "Новый вид — графит и стекло: панель, настройки и все окна. Размер текста и строк — Настройки → «Внешний вид» → «Масштаб интерфейса»."),
         String(localized: "«Пульт» — AI Hub Bar в своём окне: сессии и задачи, компьютеры, лимиты, экономика и скиллы. Кнопка «Пульт» — рядом с поиском панели."),
         String(localized: "«Где выполнить» в «Быстром запросе»: задача уходит в фон на другой Mac или сервер — проект переносится туда сам, итог приходит уведомлением, ветку можно забрать сюда."),
         String(localized: "«Привязать телефон…» в окне «Компьютеры»: приложение AI Hub Bar для iPhone, iPad и Android (выходит отдельно) видит сессии, задачи и лимиты этого Mac и отвечает на запросы разрешений."),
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
