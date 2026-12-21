import AppKit
import SwiftUI

struct GeneralSettings: View {
    @Environment(ProfileStore.self) private var modes
    @Environment(NotificationPermission.self) private var notifications
    @Environment(LoginItemController.self) private var loginItem
    @Environment(AppSettings.self) private var settings
    @Environment(ProjectStore.self) private var store
    @Environment(HookController.self) private var hooks

    var body: some View {
        @Bindable var settings = settings
        // Design D (the mock-up D-Settings): groups of rows with quiet controls instead of the system's form.
        DesignPage {
            DesignGroup {
                DesignSwitchRow("Запускать при входе в систему", note: loginItem.state.message.map { Text(verbatim: $0) }, isOn: Binding(
                    get: { loginItem.state.isOn },
                    set: { loginItem.setEnabled($0) }
                ))
                if loginItem.state == .requiresApproval {
                    DesignFreeRow {
                        Button("Открыть «Объекты входа»") { loginItem.openSystemSettings() }
                    }
                }
                if let error = loginItem.lastError {
                    DesignFreeRow {
                        Text("Ошибка: \(error)").scaledFont(size: 12.5).foregroundStyle(.failure)
                    }
                }
                LanguagePicker()
            }

            if MainWindowFeature.isOn {
                DesignGroup("Пульт", footer: String(localized: "Пульт — большое окно AI Hub Bar. Открывается кнопкой в панели, двойным щелчком по AI Hub Bar в «Программах», через Spotlight или Launchpad, щелчком по значку в Dock и своей клавишей на вкладке «Клавиши».")) {
                    DesignRow("Значок в Dock") {
                        DesignSelect("Значок в Dock", value: settings.dockIcon.title, selection: $settings.dockIcon) {
                            ForEach(DockIcon.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .onChange(of: settings.dockIcon) { DockPresence.update() }
                    }
                }
            }

            DesignGroup(footer: String(localized: "Нужны для «Claude ждёт ответа», итогов фоновых задач, порогов лимитов и результатов команд. Клик по уведомлению ведёт к сессии, PR, журналу или отчёту.")) {
                DesignRow("Уведомления") {
                    DesignStatus(text: notificationsText, state: notifications.state == .allowed ? .done : .waiting)
                    if notifications.state == .notAsked {
                        Button("Разрешить") { notifications.request() }
                    } else if notifications.state == .allowed {
                        Button("Проверить") { Notifier.postTest() }
                    } else {
                        Button("Открыть настройки") { NotificationPermission.openSystemSettings() }
                    }
                }
            }

            DesignGroup("Telegram") {
                DesignRow("Бот, чат и меню — модуль «Telegram»") {
                    Button("Открыть") { SettingsRoute.open(module: .telegram) }
                        .help("Токен бота, чат и какой Mac отвечает — на странице модуля «Telegram»")
                }
            }

            DesignGroup("Перенос и обмен", footer: String(localized: "Один файл .aihubbar: все профили, внешний вид, строка меню, пороги. Без ключей, токенов и журналов. Двойной клик по такому файлу открывает импорт. Папки проектов — на вкладке «Профили».")) {
                ImportConfirmation()
                DesignFreeRow {
                    Button("Экспорт настроек…") { SettingsFiles.save(modes.exportBundle(), suggestedName: "AI Hub Bar") }
                    Button("Импорт…") { SettingsFiles.chooseImport(into: modes) }
                }
            }

            FeedbackSection()

            SupportSection()

            DesignGroup("Обновления") {
                DesignRow("Версия") {
                    Text(verbatim: Self.version).scaledFont(size: 13).monospacedDigit().foregroundStyle(Design.Base.secondary.color)
                        .textSelection(.enabled)
                    Button("Проверить сейчас") { Updates.checkNow() }
                }
                UpdatesRow()
                BetaRow()
                DesignRow("Журнал") {
                    Button("Показать в Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppLog.fileURL])
                    }
                }
            }
        }
        .onAppear {
            loginItem.refresh()
            notifications.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            notifications.refresh()
        }
    }

    private var notificationsText: String {
        switch notifications.state {
        case .allowed: String(localized: "включены")
        case .denied: String(localized: "выключены в macOS")
        case .notAsked: String(localized: "ещё не разрешены")
        case .unknown: "—"
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// The interface language (SPEC-modes §13): the system's, or one of AI Hub Bar's translations. macOS reads the
/// per-app `AppleLanguages` at launch, so a change needs a relaunch.
struct LanguagePicker: View {
    // The app's own domain: through `standard` the system's list comes back, and «Как в системе» would not show.
    @State private var choice = (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first.flatMap { language in
        (Bundle.main.localizations + ["ru"]).first { language.hasPrefix($0) }
    } ?? ""

    /// Kept in the saved values, not in this view's state: the page is rebuilt each time it is opened, and the button
    /// has to stay until the app really runs in the chosen language.
    private var needsRelaunch: Bool {
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return InterfaceLanguage.afterRelaunch(choice: choice, system: system ?? Locale.preferredLanguages, available: Bundle.main.localizations) != InterfaceLanguage.running
    }

    /// Translations plus the development language (Russian), which has no `.lproj` of its own.
    private var languages: [String] {
        Set(Bundle.main.localizations + [Bundle.main.developmentLocalization ?? "ru"]).filter { $0 != "Base" }.sorted()
    }

    var body: some View {
        DesignRow("Язык интерфейса") {
            DesignSelect("Язык интерфейса", value: choice.isEmpty ? String(localized: "Как в системе") : InterfaceLanguage.title(choice), selection: $choice) {
                Text("Как в системе").tag("")
                ForEach(languages, id: \.self) { code in
                    Text(verbatim: InterfaceLanguage.title(code)).tag(code)
                }
            }
            .onChange(of: choice) {
                if choice.isEmpty {
                    UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                } else {
                    UserDefaults.standard.set([choice], forKey: "AppleLanguages")
                }
            }
        }
        if needsRelaunch {
            DesignRow("Язык сменится после перезапуска.") {
                Button("Перезапустить") { Relaunch.now() }
            }
        }
    }
}

@MainActor
enum Relaunch {
    static func now() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// Ideas and problems go to the repository's issue forms (Feedback); after a crash the app offers to report it.
struct FeedbackSection: View {
    @AppStorage(CrashReports.askKey) private var asksAfterCrash = true

    var body: some View {
        DesignGroup("Обратная связь", footer: String(localized: "Откроется форма на GitHub, версия и macOS в ней уже заполнены. Сама программа ничего не отправляет: перед отправкой видно всё, что уходит. Нужен аккаунт GitHub.")) {
            DesignFreeRow {
                Button("Предложить идею…") { Feedback.suggestIdea() }
                Button("Сообщить о проблеме…") { Feedback.reportProblem() }
            }
            DesignSwitchRow("После сбоя предлагать отправить отчёт", isOn: $asksAfterCrash)
        }
    }
}

/// A quiet link to site/support.html; the app never asks for a donation by itself.
struct SupportSection: View {
    var body: some View {
        DesignGroup(footer: String(localized: "AI Hub Bar бесплатный. Откроется страница на сайте со способами поддержки.")) {
            DesignRow("Поддержать проект") {
                Button("Открыть") { Feedback.supportProject() }
            }
        }
    }
}

/// The daily check for updates (Sparkle, scripts/release.sh); «Проверить сейчас» is beside the version.
struct UpdatesRow: View {
    @State private var automatic = Updates.checksAutomatically

    var body: some View {
        DesignSwitchRow("Проверять раз в день", isOn: $automatic)
            .onChange(of: automatic) { Updates.checksAutomatically = automatic }
    }
}

/// «Бета-версии»: beta builds before everyone else, and the modules still in beta testing.
struct BetaRow: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        let testing = ModuleKind.allCases.filter(\.isBeta).map(\.title)
        DesignSwitchRow(
            "Бета-версии",
            note: testing.isEmpty
                ? Text("Новые сборки раньше всех. Может работать с ошибками; выключите — останетесь на этой версии до следующего обычного выпуска.")
                : Text("Новые сборки раньше всех и функции на испытании: \(testing.joined(separator: ", ")). Может работать с ошибками; выключите — останетесь на этой версии до следующего обычного выпуска."),
            isOn: $settings.betaUpdates)
    }
}
