import SwiftUI

// «Компаньон» (docs/specs/SPEC-companion.md): what the module is and its Settings section.

extension ModuleDefinition {
    static let companion = ModuleDefinition(
        kind: .companion,
        group: .mac,
        symbol: "sparkle",
        title: String(localized: "Компаньон"),
        summary: String(localized: "Люмен — маленький персонаж на рабочем столе: по его настроению видно, что делают агенты и лимиты; клик — что случилось, двойной клик — «Быстрый запрос»."),
        tagline: String(localized: "Люмен на рабочем столе"),
        isPanelBlock: false,
        places: [],
        keywords: [String(localized: "Люмен"), String(localized: "Сбросить место")]
    )
}

extension ModuleUI {
    static let companion = ModuleUI(
        settings: { AnyView(CompanionSection()) },
        sketch: nil
    )
}

/// «Компаньон» (SPEC-companion §8, stage 1): whether Lumen shows, how big, when it sleeps, its place.
struct CompanionSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Спрятать Люмена", systemImage: "eye.slash", isOn: $settings.companion.hidden)
            Picker("Размер", systemImage: "arrow.up.left.and.arrow.down.right", selection: $settings.companion.size) {
                ForEach(CompanionSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Button("Сбросить место", systemImage: "arrow.down.right.square") { settings.companion.place = nil }
                .disabled(settings.companion.place == nil)
                .help("Вернуть Люмена в правый нижний угол главного экрана.")
        } footer: {
            Footnote(text: String(localized: "Перетащите Люмена куда удобно — он запомнит экран и угол. Клик — что случилось и кнопки, двойной клик — «Быстрый запрос», правый клик — меню. Вокруг него клики проходят насквозь."))
        }
        Section {
            Toggle("Спит ночью", systemImage: "moon.zzz", isOn: $settings.companion.sleepsAtNight)
            Group {
                Picker("С", systemImage: "moon", selection: $settings.companion.nightFrom) { hours }
                Picker("До", systemImage: "sunrise", selection: $settings.companion.nightTo) { hours }
            }
            .disabled(!settings.companion.sleepsAtNight)
        } header: {
            Text("Настроение")
        } footer: {
            Footnote(text: String(localized: "Настроение берётся из того, что происходит: зовёт на запрос, ждёт вместе с сессией, работает, радуется готовому, голодает у края лимита и ест после сброса, потеет при полном контексте или нехватке памяти. Без работы и без вас 10 минут — засыпает."))
        }
    }

    private var hours: some View {
        ForEach(0..<24, id: \.self) { hour in
            Text(verbatim: String(format: "%02d:00", hour)).tag(hour)
        }
    }
}
