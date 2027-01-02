import AppKit
import SwiftUI

// «Сессии агентов» (docs/specs/SPEC-refactor.md §3): what the module is, its Settings sections and its «Панель сейчас» line.

extension ModuleDefinition {
    static let sessions = ModuleDefinition(
        kind: .sessions,
        group: .ai,
        symbol: "bubble.left.and.text.bubble.right",
        title: String(localized: "Сессии агентов"),
        summary: String(localized: "Сессии Claude Code, Codex и Antigravity на этом Mac и фоновые задачи."),
        tagline: String(localized: "Claude Code, Codex, Antigravity, фоновые задачи"),
        isBuiltIn: true,
        places: ModulePlace.allCases,
        menuBarKinds: [.waiting, .running, .background, .queued],
        primaryMenuBarKinds: [.waiting],
        notifications: [.waiting, .context, .stuck, .background],
        island: IslandSlot(ears: [.sessions, .background], left: false),
        telegram: .backgroundResults,
        keywords: ["Hooks", String(localized: "Отслеживание сессий"), "Telegram", String(localized: "Ответы из Telegram"), String(localized: "Фоновые задачи"), String(localized: "Ночные задачи начинаются в")]
    )
}

extension ModuleUI {
    static let sessions = ModuleUI(
        settings: {
            AnyView(Group {
                SessionSection()
                RemoteMachinesSection()
                BackgroundRunsSection()
                SessionsKeepAwakeSection()
                TelegramApprovalsSection()
            })
        },
        sketch: { AnyView(SessionsSketch()) }
    )
}

/// «Панель сейчас»: how many sessions wait and work.
private struct SessionsSketch: View {
    @Environment(SessionStore.self) private var sessions

    var body: some View {
        let running = sessions.items.filter { $0.state == .running }.count
        SketchLine(sessions.items.isEmpty ? String(localized: "Нет сессий")
                   : String(localized: "Ждут: \(sessions.waitingCount) · работают: \(running)"))
    }
}

struct SessionSection: View {
    @Environment(HookController.self) private var hooks
    @Environment(AppSettings.self) private var settings
    @Environment(AIServiceStore.self) private var services
    @Environment(\.openSettingsPage) private var openSettings

    /// Claude Code's own hooks: nothing to offer on a Mac without it, unless they are there.
    private var hasClaude: Bool { services.agents[.claudeCode] != nil || !services.hasScanned || hooks.status != .notInstalled }

    var body: some View {
        @Bindable var settings = settings
        Section {
            if hasClaude { tracking }
            if services.agents[.codex] != nil {
                Button("Отслеживание Codex…") { openSettings(.service(.codex)) }
            }
            Toggle("Отвечать на запросы разрешений из уведомлений и панели", systemImage: "hand.raised", isOn: $settings.approvalsFromApp)
            Text("Когда агент просит разрешение (команда, правка файла), в уведомлении и в строке сессии появляются «Разрешить» и «Отклонить». В сессии, открытой в другом месте, остаётся и собственный вопрос агента — работает тот ответ, что пришёл первым.")
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Сессии агентов")
        } footer: {
            if hasClaude { Footnote(text: String(localized: "Записи отслеживания добавляются в ~/.claude/settings.json (остальные настройки не трогаются, перед изменением рядом сохраняется копия). Они записывают состояние каждой сессии Claude Code на этом Mac — в Терминале, в приложении Claude, фоновых — чтобы AI Hub Bar показывал их в панели.")) }
        }
        .onAppear { hooks.refresh() }
    }

    @ViewBuilder private var tracking: some View {
        IconRow("Отслеживание сессий", systemImage: "link") {
            Text(hooks.status.title)
                .foregroundStyle(hooks.status == .installed ? .success : hooks.status == .outdated ? .attention : .secondary)
        }
        HStack {
            // «Обновить» only when something is out of date: installed hooks need nothing.
            if hooks.status != .installed {
                Button(hooks.status == .notInstalled ? String(localized: "Включить отслеживание") : String(localized: "Обновить отслеживание")) { hooks.install() }
            }
            if hooks.status != .notInstalled {
                Button("Выключить отслеживание") { hooks.uninstall() }
            }
        }
        if let message = hooks.message {
            Text(message)
                .scaledFont(.callout)
                .foregroundStyle(hooks.isError ? .failure : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// «Сессии агентов» → «Фоновые задачи»: `claude -p` runs without a window, their time limit, night start and results.
struct BackgroundRunsSection: View {
    @Environment(AppSettings.self) private var settings
    /// Whether a Telegram bot is set up — read from disk when the page opens or the folder changes, not on every redraw.
    @State private var hasTelegram = true

    var body: some View {
        @Bindable var settings = settings
        Section {
            Stepper(value: $settings.backgroundTimeLimitMinutes, in: 10...600, step: 10) {
                IconRow("Лимит времени", systemImage: "timer", value: String(localized: "\(settings.backgroundTimeLimitMinutes) мин"))
            }
            Picker("Ночные задачи начинаются в", systemImage: "moon.stars", selection: $settings.nightStartHour) {
                ForEach(NightQueue.hours, id: \.self) { Text(verbatim: String(format: "%02d:00", $0)).tag($0) }
            }
            if settings.telegramForBackground, !hasTelegram {
                Text("Telegram не настроен (модуль «Telegram») — будет только уведомление macOS.")
                    .scaledFont(.callout)
                    .foregroundStyle(.attention)
            }
        } header: {
            Text("Фоновые задачи")
        } footer: {
            Footnote(text: String(localized: "«Фон» запускает claude -p без окна: разрешены чтение и правка файлов проекта, проверки и сборки, git без push в main и без force, gh pr create/view/list; остальное отклоняется. Итог — уведомлением и в Telegram."))
        }
        .task(id: settings.telegramForBackground) {
            hasTelegram = Telegram.isSetUp(settings)
        }
    }
}

/// Permission requests answered from the phone, through a bot of AI Hub Bar's own.
struct TelegramApprovalsSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(TelegramApprovals.self) private var telegram
    @Environment(TelegramBotController.self) private var bot
    @State private var token = ""
    @State private var busy = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle("Присылать запросы разрешений в Telegram", systemImage: "paperplane", isOn: $settings.telegramApprovals)
            if bot.handlesRequests {
                Label("Запросы идут через бот модуля «Telegram» — отдельный бот ниже не нужен.", systemImage: "checkmark.circle")
                    .foregroundStyle(Design.Base.secondary.color)
            }
            IconRow("Токен бота", systemImage: "key") {
                HStack {
                    if telegram.hasToken {
                        Text(telegram.botName ?? String(localized: "сохранён в Связке ключей")).foregroundStyle(Design.Base.secondary.color)
                        Button("Удалить") { Task { await telegram.removeToken() } }
                    } else {
                        SecureField("", text: $token, prompt: Text(verbatim: "123456:ABC…"))
                            .frame(width: 200)
                        Button("Сохранить") {
                            busy = true
                            Task {
                                await telegram.saveToken(token)
                                token = ""
                                busy = false
                            }
                        }
                        .disabled(token.isEmpty || busy)
                    }
                }
            }
            TextField("ID чата", text: $settings.telegramApprovalsChatID, prompt: Text("как на странице «Telegram»"))
            HStack {
                Button("Проверить") {
                    busy = true
                    Task { await telegram.check(); busy = false }
                }
                .disabled(!telegram.hasToken || busy)
                if let status = telegram.status {
                    Text(status).scaledFont(.caption).foregroundStyle(telegram.isRefused ? .attention : Design.Base.secondary.color)
                }
            }
        } header: {
            Text("Ответы из Telegram")
        } footer: {
            Footnote(text: String(localized: "Нужен отдельный бот, не тот, что на странице «Telegram»: эти ответы бот получает через свои обновления, а у основного бота их может читать другая программа, и они забирали бы сообщения друг у друга. Создайте бота в @BotFather (/newbot), вставьте его токен, откройте бота в Telegram и нажмите «Start», затем «Проверить». Кнопки принимаются только из указанного чата."))
        }
    }
}
