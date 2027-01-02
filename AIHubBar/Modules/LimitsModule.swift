import AppKit
import SwiftUI

// «Лимиты AI» (docs/specs/SPEC-refactor.md §3): what the module is, its Settings sections and its «Панель сейчас» line.

extension ModuleDefinition {
    static let limits = ModuleDefinition(
        kind: .limits,
        group: .ai,
        symbol: "gauge.with.dots.needle.33percent",
        title: String(localized: "Лимиты AI"),
        summary: String(localized: "Сколько осталось от лимитов подписок AI, прогноз, расход по проектам и по API."),
        tagline: String(localized: "Сессия, неделя, прогноз, другие AI"),
        isBuiltIn: true,
        places: ModulePlace.allCases,
        menuBarKinds: [.session, .week, .modelWeek, .resetCountdown, .forecast, .otherAI],
        primaryMenuBarKinds: [.session, .week],
        notifications: [.limits],
        island: IslandSlot(ears: [.sessionLimit, .weekLimit, .otherAI], left: true),
        telegram: .limitAlerts,
        keywords: [String(localized: "Уведомлять на, %"), String(localized: "Ставить фоновые задачи на паузу"),
            String(localized: "Сводка за неделю в Telegram"), String(localized: "Продлевать вход Claude Code сам"),
            String(localized: "Другие AI")]
    )
}

extension ModuleUI {
    static let limits = ModuleUI(
        settings: {
            AnyView(Group {
                LimitSection()
                HubSection()
            })
        },
        sketch: { AnyView(LimitsSketch()) }
    )
}

/// «Панель сейчас»: the session and week bars, else its tagline.
private struct LimitsSketch: View {
    @Environment(UsageStore.self) private var usage
    @Environment(HubLimitsStore.self) private var hub
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let main = MainService.current(usage: usage, hub: hub, settings: settings)
        if let session = main?.firstLimit?.percent {
            HStack(spacing: 6) {
                MiniRing(value: session)
                if let week = main?.secondLimit?.percent { MiniRing(value: week) }
            }
        } else {
            SketchLine(ModuleKind.limits.tagline)
        }
    }
}

struct LimitSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(HubLimitsStore.self) private var hub
    @Environment(UsageStore.self) private var usage
    @Environment(WeeklySummarySender.self) private var weeklySummary
    @State private var thresholdsText = ""
    @State private var summarySent: Bool?
    @State private var daySent: Bool?

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker("Вид лимитов", systemImage: "chart.bar.fill", selection: $settings.limitsStyle) {
                ForEach(LimitsStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Главный сервис", systemImage: "star", selection: $settings.mainService) {
                Text("Автоматически").tag(MainService.auto)
                Text(verbatim: "Claude").tag(MainService.claude)
                ForEach(MainService.choices(saved: settings.mainService, others: hub.usages)) { source in
                    Text(source.title).tag(source.rawValue)
                }
            }
        } footer: {
            Footnote(text: String(localized: "Лимиты главного сервиса идут первыми в панели и показаны в строке меню и на острове. «Автоматически» — Claude, а без него первый сервис, у которого есть лимиты."))
        }
        Section {
            IconRow("Уведомлять на, %", systemImage: "bell.badge") {
                // No title: in a Form a titled field also shows its title as a label next to it.
                TextField("", text: $thresholdsText, prompt: Text(verbatim: "50, 80, 95"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                    .onSubmit(applyThresholds)
            }
            VStack(alignment: .leading, spacing: 2) {
                Picker("Ставить фоновые задачи на паузу", systemImage: "pause.circle", selection: $settings.runGuardPercent) {
                    ForEach(RunGuard.thresholds, id: \.self) { value in
                        Text(value == 0 ? String(localized: "никогда") : String(localized: "с \(value) %")).tag(value)
                    }
                }
                Text("Когда сессия или неделя дошла до порога, фоновые задачи замирают там, где были, а запланированные ждут. После сброса лимита работа продолжается сама. Так задача не обрывается на полпути из-за лимита.")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Сводка за неделю в Telegram", systemImage: "calendar.badge.clock", isOn: $settings.weeklySummary)
                if settings.weeklySummary {
                    HStack {
                        Picker("День", selection: $settings.weeklySummaryWeekday) {
                            ForEach(1...7, id: \.self) { day in
                                Text(Calendar.current.standaloneWeekdaySymbols[day - 1].capitalized).tag(day)
                            }
                        }
                        Picker("Час", selection: $settings.weeklySummaryHour) {
                            ForEach(6...23, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                        }
                        .frame(width: 140)
                    }
                }
                HStack {
                    Button("Отправить сейчас") {
                        Task { summarySent = await weeklySummary.send() }
                    }
                    .controlSize(.small)
                    if let summarySent {
                        Text(summarySent ? String(localized: "Отправлено") : String(localized: "Не отправилось: Telegram не настроен (модуль «Telegram») или нет связи"))
                            .scaledFont(.caption)
                            .foregroundStyle(summarySent ? Design.Base.secondary.color : Color.attention)
                    }
                }
                Text("Отдельным сообщением в Telegram: расход недели по проектам, самые тяжёлые сессии, сколько раз упирался в лимит, итоги фоновых задач.")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Итог дня в Telegram", systemImage: "calendar.day.timeline.left", isOn: $settings.daySummary)
                HStack {
                    if settings.daySummary {
                        Picker("Час", selection: $settings.daySummaryHour) {
                            ForEach(6...23, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                        }
                        .frame(width: 140)
                    }
                    Button("Отправить сейчас") {
                        Task { daySent = await weeklySummary.sendDay() }
                    }
                    .controlSize(.small)
                    if let daySent {
                        Text(daySent ? String(localized: "Отправлено") : String(localized: "Не отправилось"))
                            .scaledFont(.caption)
                            .foregroundStyle(daySent ? Design.Base.secondary.color : Color.attention)
                    }
                }
                Text("Раз в день: расход по проектам за сегодня, фоновые задачи с их итогом и лимиты всех сервисов. В день без работы не приходит. То же видно в окне «История расхода».")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Продлевать вход Claude Code сам", systemImage: "key", isOn: $settings.renewClaudeLogin)
                Text("Когда вход истёк (claude давно не запускался, а работа идёт в приложении Claude), AI Hub Bar отправляет через claude запрос из одного слова — самая маленькая модель, без инструментов, не чаще раза в час. Вход продлевается примерно на 8 часов.")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = usage.lastError {
                Text(error).scaledFont(.callout).foregroundStyle(.attention)
            }
        } header: {
            Text("Лимиты подписки")
        } footer: {
            Footnote(text: String(localized: "Данные — с того же адреса, что использует Claude Code (токен читается из связки ключей «Claude Code-credentials» и нигде не сохраняется). Уведомление — один раз на окно сессии/недели при пересечении порога и когда лимит восстановился. Значения пишутся в ~/Library/Application Support/AI Hub Bar/usage.json."))
        }
        .onAppear { thresholdsText = settings.limitThresholds.map(String.init).joined(separator: ", ") }
        .onDisappear(perform: applyThresholds)
    }

    /// «50, 80, 95» → [50, 80, 95]; invalid input keeps the previous thresholds.
    private func applyThresholds() {
        let values = SettingsParsing.thresholds(thresholdsText)
        if !values.isEmpty { settings.limitThresholds = values }
        thresholdsText = settings.limitThresholds.map(String.init).joined(separator: ", ")
    }
}
