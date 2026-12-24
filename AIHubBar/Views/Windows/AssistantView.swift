import AppKit
import SwiftUI

/// The setup assistant (SPEC-modes §5): one block per screen on the left, a live preview of the panel and the menu bar
/// on the right; «Назад», «Пропустить» (keep the template's choice), «Далее», «Готово».
struct AssistantView: View {
    @Environment(ProfileStore.self) private var modes
    @Environment(AppSettings.self) private var settings
    @Environment(AIServiceStore.self) private var services
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettingsPage) private var openSettings
    @State private var draft: AssistantDraft?
    @State private var folderError: String?
    /// The cost notice of «Компаньон» asked by the assistant itself.
    @State private var companionAsk: CompanionAsk?

    /// Where it was asked from: its row of «Модули», or «Готово» with a template's own tick.
    private enum CompanionAsk { case tick, finish }

    /// «Включить» at «Готово»: the assistant finishes once the sheet is gone — a window with a sheet on it does not
    /// close (seen live 2026-12-24).
    @State private var finishesAfterNotice = false

    private static let templates = ProfileTemplate.loadAll().filter { $0.isOffered() }
    static let icons = [
        "sparkle", "video", "doc.text", "books.vertical", "megaphone", "chevron.left.forwardslash.chevron.right",
        "pencil.and.outline", "graduationcap", "briefcase", "paintbrush", "camera", "music.note", "globe", "heart",
    ]

    var body: some View {
        Group {
            if let binding = Binding($draft) {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        header(binding.wrappedValue)
                        if binding.wrappedValue.step == .commands {
                            // The commands are a form of their own, which scrolls by itself.
                            commandsStep(binding)
                        } else {
                            ScrollView {
                                step(binding)
                                    .padding(.horizontal, Self.inset)
                                    .padding(.top, 4)
                                    .padding(.bottom, 24)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(QuietButtonStyle())
                        }
                        navigation(binding)
                    }
                    .frame(width: 470)
                    Rectangle().fill(Design.Base.text.color.opacity(0.07)).frame(width: 1)
                    // The stage the preview stands on: the window's own ground, darker than the page.
                    AssistantSidePane(draft: binding.wrappedValue)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Design.Base.window.color)
                }
            } else {
                ProgressView()
            }
        }
        .frame(width: 900, height: 620)
        // One notice for both askers: the assistant's own tick, and a settings file imported here.
        .companionCostNotice(companionAsk != nil || modes.asksCompanionCost, answer: answerCompanionCost) {
            guard finishesAfterNotice, let draft else { return }
            finishesAfterNotice = false
            // One turn later: at the closing itself the window still holds the sheet.
            Task { @MainActor in finish(draft) }
        }
        .alert("Не удалось создать папку", isPresented: Binding(get: { folderError != nil }, set: { if !$0 { folderError = nil } })) {
            Button("OK") {}
        } message: {
            Text(folderError ?? "")
        }
        .onAppear {
            if draft == nil, let step = DemoMode.assistantStep {
                // The demo copy's pictures: a first launch with every step, a template of folder projects chosen.
                var demo = AssistantDraft(firstLaunch: true, menuBar: modes.menuBar, reminderHours: settings.calendarReminderHours)
                demo.choose(Self.templates.first { $0.id == "texts" } ?? Self.templates.first { $0.mode.source.isFolders })
                demo.showAllSteps()
                demo.step = step
                draft = demo
            }
            if draft == nil {
                // A new profile starts with every block shown; the «Что будет в панели» step decides.
                draft = AssistantDraft(firstLaunch: modes.needsAssistant, menuBar: modes.menuBar,
                                       reminderHours: settings.calendarReminderHours)
            }
        }
    }

    /// The page's side margin: the groups' cards line up with the title.
    private static let inset: CGFloat = 28

    private func header(_ draft: AssistantDraft) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Шаг \(draft.index + 1) из \(draft.steps.count)").sectionCaption()
            Text(draft.step.title).scaledFont(size: 24, weight: .semibold).tracking(-0.4)
                .foregroundStyle(Design.Base.text.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            // How far along: a quiet line, not the system's blue bar.
            ThinBar(fraction: Double(draft.index + 1) / Double(max(draft.steps.count, 1)), color: Design.Base.text.color.opacity(0.55), height: 3)
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 26)
        .padding(.bottom, 18)
    }

    private func navigation(_ draft: Binding<AssistantDraft>) -> some View {
        HStack {
            Button("Назад") { withAnimation(.snappy) { draft.wrappedValue.back() } }
                .buttonStyle(QuietButtonStyle())
                .disabled(draft.wrappedValue.isFirst)
            Spacer()
            if draft.wrappedValue.isLast {
                PrimaryBarButton(title: "Готово", keys: ["↩"]) { finish(draft.wrappedValue) }
                    .keyboardShortcut(.defaultAction)
            } else {
                PrimaryBarButton(title: "Далее", keys: ["↩"]) { withAnimation(.snappy) { draft.wrappedValue.next() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(Design.Base.text.color.opacity(0.07)).frame(height: 1) }
    }

    private func answerCompanionCost(_ agreed: Bool) {
        guard let asked = companionAsk else { return modes.answerCompanionCost(agreed) }
        companionAsk = nil
        guard var answered = draft else { return }
        answered.answerCompanionCost(agreed)
        draft = answered
        finishesAfterNotice = asked == .finish && agreed
    }

    private func finish(_ draft: AssistantDraft) {
        guard !draft.mustAskCompanionCost(installed: modes.installedModules.contains(.companion)) else {
            companionAsk = .finish
            return
        }
        // The panel blocks and the menu bar chosen here belong to the new profile (SPEC-profiles §6).
        // A first profile starts calm: limits and sessions in sight, the rest under the panel's «Ещё» row.
        if draft.firstLaunch {
            UserDefaults.standard.set(false, forKey: StorageKey.panelMoreExpanded)
            // Nothing is new to someone who starts today.
            UserDefaults.standard.set(WhatsNew.version, forKey: StorageKey.whatsNewSeen)
        }
        var profile = draft.mode
        profile.modules = nil
        profile.modules = profile.normalizedModules(hidden: draft.hiddenModules)
            + draft.extraModules.filter(\.isPanelBlock).map { ProfileModule($0) }
        profile.menuBar = draft.menuBar
        // Commands shouldn't start out on a service this Mac doesn't have.
        if profile.service == nil, services.hasScanned, services.agents[.claudeCode] == nil,
           let other = services.available.first(where: { $0 != .claudeCode }) {
            profile.service = other.id
        }
        if let folder = draft.mode.source.folder.map(PathText.expand), !FileManager.default.fileExists(atPath: folder) {
            do {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            } catch {
                AppLog.error("Assistant: folder \(folder): \(error.localizedDescription)")
                folderError = error.localizedDescription
                return
            }
        }
        settings.calendarReminderHours = draft.reminderHours
        modes.addFromAssistant(profile)
        for kind in draft.extraModules where !kind.isPanelBlock { modes.install(kind) }
        // A «Включить» under the cost notice is kept even where a ready set once left the switch off.
        if draft.agreedToCompanionCost, draft.extraModules.contains(.companion) { modes.setOn(.companion, true) }
        dismissWindow(.assistant)
    }

    // MARK: - Steps

    @ViewBuilder
    private func step(_ draft: Binding<AssistantDraft>) -> some View {
        switch draft.wrappedValue.step {
        case .welcome: welcomeStep
        case .template: templateStep(draft)
        case .modules: modulesStep(draft)
        case .folder: folderStep(draft)
        case .stages: stagesStep(draft)
        case .metrics: metricsStep(draft)
        case .calendar: calendarStep(draft)
        case .service: serviceStep(draft)
        case .commands: commandsStep(draft)
        case .launch: launchStep(draft)
        case .menuBar: menuBarStep(draft)
        case .name: nameStep(draft)
        case .finish: finishStep(draft)
        }
    }

    /// What a step says before its groups.
    private func intro(_ text: String) -> some View {
        Text(verbatim: text)
            .scaledFont(size: 13)
            .foregroundStyle(Design.Base.secondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The first screen on a new Mac: what AI Hub Bar is and what it still needs (SPEC-modes §9.8).
    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("AI Hub Bar живёт в строке меню (✦): проекты, лимиты подписки Claude, сессии и команды для AI — в одной панели. Сначала проверим, что всё готово, потом настроим первый профиль.")
                .scaledFont(size: 13.5)
                .foregroundStyle(Design.Base.text.color)
                .fixedSize(horizontal: false, vertical: true)
            ReadinessSection()
            Text("Всё это можно сделать и позже: в Настройках и в окне «Справка».")
                .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
            ImportConfirmation()
            HStack {
                Button("Перенести настройки из файла…") { SettingsFiles.chooseImport(into: modes) }
                if modes.lastMessage != nil, modes.pendingImport == nil {
                    Button("Закрыть помощника") { dismissWindow(.assistant) }
                }
            }
        }
    }

    /// The last screen of a first launch: where everything is now.
    private func finishStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            DesignGroup {
                AssistantRow(title: String(localized: "Панель открывается по значку ✦ в строке меню."), symbol: "menubar.arrow.up.rectangle") {}
                // Quick commands hidden (`Availability.macTools`): not promised.
                AssistantRow(title: Availability.macTools ? String(localized: "Поиск по проектам, сессиям и командам — из любой программы, сочетанием в Настройках → «Клавиши».")
                                                          : String(localized: "Поиск по проектам и сессиям — из любой программы, сочетанием в Настройках → «Клавиши»."),
                             symbol: "magnifyingglass") {}
                AssistantRow(title: String(localized: "Модули, профили и внешний вид меняются в Настройках в любой момент."), symbol: "gearshape") {}
            }
            if !draft.wrappedValue.detailed {
                Button("Настроить подробнее…") { withAnimation(.snappy) { draft.wrappedValue.showAllSteps() } }
            }
        }
    }

    private func templateStep(_ draft: Binding<AssistantDraft>) -> some View {
        DesignGroup {
            ForEach(Self.templates) { template in
                ChoiceRow(title: template.title, note: template.description, symbol: template.mode.icon,
                          isChosen: draft.wrappedValue.templateID == template.id) {
                    draft.wrappedValue.choose(template, hasNotch: NotchGeometry.macHasNotch)
                }
            }
            ChoiceRow(title: String(localized: "С нуля"), note: String(localized: "Пустой профиль: всё выберете на следующих шагах."), symbol: "square.dashed",
                      isChosen: draft.wrappedValue.templateID == nil) {
                draft.wrappedValue.choose(nil, hasNotch: NotchGeometry.macHasNotch)
            }
        }
    }

    private func folderStep(_ draft: Binding<AssistantDraft>) -> some View {
        let folder = draft.wrappedValue.mode.source.folder ?? "~/Documents"
        let kind = draft.wrappedValue.mode.source.isGit ? 0 : draft.wrappedValue.mode.source.isInbox ? 2 : 1
        func setKind(_ kind: Int) {
            let path = PathText.tilde(PathText.expand(folder))
            draft.wrappedValue.mode.source = kind == 0 ? .gitBuiltin(projects: path) : kind == 2 ? .inbox(path) : .folders(path)
            if kind == 0 { draft.wrappedValue.mode.card = .statusMD; draft.wrappedValue.mode.permissions = .code }
            else { draft.wrappedValue.mode.card = .projectMD; if draft.wrappedValue.mode.permissions == .code { draft.wrappedValue.mode.permissions = .filesOnly } }
        }
        let found: String? = if let analysis = draft.wrappedValue.analysis {
            analysis.text
        } else if !FileManager.default.fileExists(atPath: PathText.expand(folder)) {
            String(localized: "Такой папки пока нет — она будет создана при «Готово».")
        } else {
            nil
        }
        return VStack(alignment: .leading, spacing: 22) {
            intro(Self.templates.first { $0.id == draft.wrappedValue.templateID }?.folderHint ?? String(localized: "Папка, где каждая подпапка — проект."))
            DesignGroup(footer: found) {
                HStack(spacing: 12) {
                    Image(systemName: "folder").foregroundStyle(Design.Base.secondary.color).accessibilityHidden(true)
                    Text(folder).lineLimit(1).truncationMode(.middle).foregroundStyle(Design.Base.text.color)
                    Spacer(minLength: 0)
                    Button("Выбрать…") { chooseFolder(draft) }
                }
                .designRowFrame()
            }
            DesignGroup("Проекты — это",
                        footer: draft.wrappedValue.analysis?.suggestsGit == true ? String(localized: "Внутри git-репозитории — предлагаю источник «git-репозитории».") : nil) {
                ChoiceRow(title: String(localized: "git-репозитории"), isChosen: kind == 0) { setKind(0) }
                ChoiceRow(title: String(localized: "папки (каждая подпапка — проект)"), isChosen: kind == 1) { setKind(1) }
                ChoiceRow(title: String(localized: "одна папка"), isChosen: kind == 2) { setKind(2) }
            }
        }
        .onAppear {
            if draft.wrappedValue.analysis == nil, FileManager.default.fileExists(atPath: PathText.expand(folder)) {
                draft.wrappedValue.analysis = .of(PathText.expand(folder))
            }
        }
    }

    private func chooseFolder(_ draft: Binding<AssistantDraft>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Выбрать")
        let current = PathText.expand(draft.wrappedValue.mode.source.folder ?? "~/Documents")
        panel.directoryURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: current) ? current : PathText.expand("~/Documents"))
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.wrappedValue.setFolder(url.path, analysis: .of(url.path))
    }

    private func stagesStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            intro(String(localized: "Этапы, через которые проходит каждый проект. Этап меняется прямо из панели и записывается в проект.md."))
            if !draft.wrappedValue.mode.stages.isEmpty {
                DesignGroup {
                    ForEach(Array(draft.wrappedValue.mode.stages.enumerated()), id: \.offset) { index, _ in
                        HStack(spacing: 10) {
                            TextField("Этап", text: Binding(
                                get: { draft.wrappedValue.mode.stages[index] },
                                set: { draft.wrappedValue.mode.stages[index] = $0 }
                            ))
                            .textFieldStyle(.plain)
                            .foregroundStyle(Design.Base.text.color)
                            Button { draft.wrappedValue.mode.stages.remove(at: index) } label: {
                                Image(systemName: "minus.circle").foregroundStyle(Design.Base.secondary.color)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Убрать этап"))
                            .help("Убрать этап")
                        }
                        .designRowFrame()
                    }
                }
            }
            Button("Добавить этап") { draft.wrappedValue.mode.stages.append("") }
        }
    }

    private func metricsStep(_ draft: Binding<AssistantDraft>) -> some View {
        DesignGroup(footer: String(localized: "Слова считаются по главному файлу проекта (.md, .txt, .rtf, .docx).")) {
            ForEach(FolderMetric.allCases, id: \.self) { metric in
                AssistantRow(title: metric.title) {
                    Toggle(metric.title, isOn: Binding(
                        get: { draft.wrappedValue.mode.metrics.contains(metric.rawValue) },
                        set: { on in
                            let order = FolderMetric.allCases.map(\.rawValue)
                            draft.wrappedValue.mode.metrics.removeAll { $0 == metric.rawValue }
                            if on { draft.wrappedValue.mode.metrics.append(metric.rawValue) }
                            draft.wrappedValue.mode.metrics.sort { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
                        }
                    ))
                    .assistantSwitch()
                }
            }
            if draft.wrappedValue.mode.metrics.contains(FolderMetric.duration.rawValue) {
                AssistantRow(title: String(localized: "Темп речи: \(draft.wrappedValue.mode.wordsPerMinute) слов/мин")) {
                    Stepper("Темп речи: \(draft.wrappedValue.mode.wordsPerMinute) слов/мин", value: draft.mode.wordsPerMinute, in: 80...250, step: 10)
                        .labelsHidden()
                }
            }
        }
    }

    private static let reminders: [(hours: [Int], title: String)] = [
        ([], String(localized: "не напоминать")), ([2], String(localized: "за 2 часа")), ([24], String(localized: "за сутки")),
        ([24, 2], String(localized: "за сутки и за 2 часа")), ([72, 24], String(localized: "за 3 дня и за сутки")),
    ]

    private func calendarStep(_ draft: Binding<AssistantDraft>) -> some View {
        let calendar = draft.wrappedValue.mode.calendar
        return VStack(alignment: .leading, spacing: 22) {
            DesignGroup("Календарь") {
                ChoiceRow(title: String(localized: "Выключен"), isChosen: calendar == .off) { draft.wrappedValue.mode.calendar = .off }
                ChoiceRow(title: String(localized: "Дедлайны и публикации из проект.md"), isChosen: calendar == .dates) { draft.wrappedValue.mode.calendar = .dates }
                ChoiceRow(title: String(localized: "+ контент-план (контент-план.md)"), isChosen: calendar == .contentPlan) { draft.wrappedValue.mode.calendar = .contentPlan }
            }
            if calendar != .off {
                DesignGroup {
                    DesignRow("Напоминать") {
                        DesignSelect("Напоминать", value: Self.reminders.first { $0.hours == draft.wrappedValue.reminderHours }?.title ?? "",
                                     selection: draft.reminderHours) {
                            ForEach(Self.reminders, id: \.hours) { Text(verbatim: $0.title).tag($0.hours) }
                        }
                    }
                }
            }
        }
    }

    private func serviceStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            intro(String(localized: "Кто выполняет команды профиля. Модель по API получает только текст файла; агент (Claude Code и др.) работает с файлами в папке проекта."))
            DesignGroup("Сервис", footer: String(localized: "Агенты ставятся отдельно; ключи API вставляются в Настройках → «Сервисы AI». Вернитесь сюда — список обновится.")) {
                ChoiceRow(title: AIService.claudeCode.title, isChosen: draft.wrappedValue.mode.service == nil) { draft.wrappedValue.mode.service = nil }
                ForEach(services.available.filter { $0 != .claudeCode }, id: \.id) { service in
                    ChoiceRow(title: service.title, isChosen: draft.wrappedValue.mode.service == service.id) { draft.wrappedValue.mode.service = service.id }
                }
            }
            Button("Подключить другой сервис…") {
                // The first AI besides Claude Code: its page has the agent and the API key.
                openSettings(.service(.codex))
            }
        }
    }

    private func commandsStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            intro(String(localized: "Команды появятся у каждого проекта. «Своя задача» есть всегда. Тексты можно поправить сейчас или позже в Настройках."))
                // Whole in every language: the form under it takes what is left, not a line of this text.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Self.inset)
                .padding(.top, 4)
                .padding(.bottom, 6)
            Form {
                Section {
                    ForEach(draft.mode.commands) { $command in
                        CommandEditor(command: $command, startsOpen: DemoMode.shownState == "command" && command.id == draft.wrappedValue.mode.commands.last?.id) { let id = command.id; draft.wrappedValue.mode.commands.removeAll { $0.id == id } }
                    }
                    Button("Добавить команду") {
                        draft.wrappedValue.mode.commands.append(CommandTemplate(title: String(localized: "Новая команда"), task: "", output: String(localized: "результат-<время>.md")))
                    }
                }
            }
            .settingsFormStyle()
            // The form's own side margin is 32 pt; the assistant's is narrower.
            .padding(.horizontal, Self.inset - 32)
            .clipped()
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func launchStep(_ draft: Binding<AssistantDraft>) -> some View {
        let launch = draft.wrappedValue.mode.launchMode
        return VStack(alignment: .leading, spacing: 22) {
            DesignGroup("Где запускать Claude") {
                ChoiceRow(title: String(localized: "Спрашивать каждый раз"), isChosen: launch == nil) { draft.wrappedValue.mode.launchMode = nil }
                ChoiceRow(title: String(localized: "В фоне — результат придёт уведомлением"), isChosen: launch == .background) { draft.wrappedValue.mode.launchMode = .background }
                ChoiceRow(title: String(localized: "В Терминале — видно, что он делает"), isChosen: launch == .terminal) { draft.wrappedValue.mode.launchMode = .terminal }
            }
            DesignGroup("Что разрешить в фоне", footer: permissionsText(draft.wrappedValue.mode.permissions)) {
                ForEach(PermissionProfile.allCases, id: \.self) { profile in
                    ChoiceRow(title: profile.title, isChosen: draft.wrappedValue.mode.permissions == profile) { draft.wrappedValue.mode.permissions = profile }
                }
            }
        }
    }

    private func permissionsText(_ profile: PermissionProfile) -> String {
        switch profile {
        case .code: String(localized: "Чтение и правка файлов, git (без push в main и удаления истории), проверки и сборки, pull request.")
        case .filesOnly: String(localized: "Читать и писать только внутри папки проекта. Без терминала и интернета.")
        case .filesAndWeb: String(localized: "Файлы проекта плюс поиск и чтение страниц в интернете. Без терминала.")
        }
    }

    /// Which modules the new profile has (SPEC-profiles §5). «Проекты» brings the project steps that follow.
    private func modulesStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            intro(String(localized: "Что будет в панели этого профиля. Порядок и всё остальное можно поменять потом в Настройках → «Что показывать»."))
            DesignGroup(footer: draft.wrappedValue.canChange(.upcoming) ? nil : String(localized: "«Ближайшее» берёт даты из проектов-папок: включите «Проекты» с папками.")) {
                ForEach(AssistantDraft.offeredModules, id: \.self) { kind in
                    AssistantRow(title: kind.title, note: kind.summary, symbol: kind.symbol) {
                        Toggle(kind.title, isOn: Binding(
                            get: { draft.wrappedValue.hasModule(kind) },
                            set: { on in
                                withAnimation(.snappy) { draft.wrappedValue.setModule(kind, on) }
                                if kind == .companion, draft.wrappedValue.mustAskCompanionCost(installed: modes.installedModules.contains(kind)) {
                                    companionAsk = .tick
                                }
                            }
                        ))
                        .assistantSwitch()
                    }
                    .disabled(!draft.wrappedValue.canChange(kind))
                    .opacity(draft.wrappedValue.canChange(kind) ? 1 : 0.5)
                }
            }
        }
    }

    private func menuBarStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            DesignGroup("Набор", footer: String(localized: "«Минимум» — значок и события, «Лимиты» — ещё проценты сессии и недели, «Всё» — всё, что есть. Отдельные элементы — в Настройках → «Что показывать» → «Строка меню».")) {
                ForEach(MenuBarConfig.Preset.allCases.filter { $0 != .custom }, id: \.self) { preset in
                    ChoiceRow(title: preset.title, isChosen: draft.wrappedValue.menuBar.preset == preset) {
                        var config = draft.wrappedValue.menuBar
                        // A hidden module's elements and «Диск» (`Availability.macTools`) stay as they were, as in
                        // «Строка меню».
                        if preset != .custom { config.takeElements(of: preset, keeping: MenuBarElement.Kind.withdrawn) }
                        config.preset = preset
                        draft.wrappedValue.menuBar = config
                    }
                }
            }
            DesignGroup {
                DesignSwitchRow("Значок профиля вместо ✦", isOn: Binding(
                    get: { draft.wrappedValue.menuBar.element(.icon).symbol == "mode" },
                    set: { on in draft.wrappedValue.menuBar.set(.icon) { $0.symbol = on ? "mode" : "sparkle" } }
                ))
            }
        }
    }

    private func nameStep(_ draft: Binding<AssistantDraft>) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            DesignGroup {
                TextField("Название", text: draft.mode.name)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Design.Base.text.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .designRowFrame()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 10), count: 7), alignment: .leading, spacing: 10) {
                ForEach(Self.icons, id: \.self) { icon in
                    let chosen = draft.wrappedValue.mode.icon == icon
                    let shape = RoundedRectangle(cornerRadius: Design.Radius.medium, style: .continuous)
                    Button { draft.wrappedValue.mode.icon = icon } label: {
                        Image(systemName: icon)
                            .scaledFont(size: 15, weight: .medium)
                            .foregroundStyle(chosen ? Design.Base.text.color : Design.Base.secondary.color)
                            .frame(width: 44, height: 44)
                            // The chosen one on a quiet shade with a lit edge, as the chosen row of a sidebar.
                            .background(shape.fill(Design.Base.text.color.opacity(chosen ? 0.11 : 0.03)))
                            .overlay(shape.strokeBorder(Design.Base.text.color.opacity(chosen ? 0.22 : 0.07)))
                            .contentShape(shape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: icon))
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            Text("«Готово» добавит профиль и сделает его текущим. Дальше всё правится в Настройках → «Профили».")
                .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Rows of the assistant's groups

/// A row of a group whose name is already in the person's language: a quiet symbol, the name, a line under it,
/// its control on the right.
private struct AssistantRow<Trailing: View>: View {
    let title: String
    var note: String?
    var symbol: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .scaledFont(size: 14, weight: .medium)
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .foregroundStyle(Design.Base.text.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(verbatim: note)
                        .scaledFont(size: 12)
                        .foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .designRowFrame()
    }
}

/// One of a few choices, as a row: the chosen one on a quiet shade with a mark, no system accent.
private struct ChoiceRow: View {
    let title: String
    var note: String?
    var symbol: String?
    let isChosen: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            AssistantRow(title: title, note: note, symbol: symbol) {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .scaledFont(size: 16)
                    .foregroundStyle(isChosen ? Design.Base.text.color : Design.Base.secondary.color.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .background(Design.Base.text.color.opacity(isChosen ? 0.06 : isHovered ? 0.03 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private extension View {
    /// A switch on the right of a row, named for VoiceOver by its hidden label.
    func assistantSwitch() -> some View {
        labelsHidden().toggleStyle(.switch).tint(Design.Base.action.color)
    }
}

/// The right side: the menu bar item and the panel as they would look with this draft, on sample data.
struct AssistantPreview: View {
    let draft: AssistantDraft

    private var mode: Profile { draft.mode }

    private var sampleProjects: [FolderProject] {
        let names: [String] = switch draft.templateID {
        case "video": [String(localized: "Ролик про кофе"), String(localized: "Обзор чайников"), String(localized: "Shorts: лайфхак")]
        case "texts": [String(localized: "Статья о сне"), String(localized: "Рассылка №12"), String(localized: "Пост про отпуск")]
        case "research": [String(localized: "Курсовая: климат"), String(localized: "Нейросети в медицине")]
        case "social": [String(localized: "Запуск курса"), String(localized: "Instagram: ноябрь")]
        default: [String(localized: "Проект один"), String(localized: "Проект два")]
        }
        let stages = mode.stageList
        return names.enumerated().map { index, name in
            var card = ProjectCardFile()
            if !stages.isEmpty { card.values[.stage] = stages[min(index + 1, stages.count - 1)] }
            card.values[.deadline] = CalendarScanner.text(Date.now.addingTimeInterval(Double(index + 2) * 86_400), withTime: false)
            card.values[.publish] = CalendarScanner.text(Date.now.addingTimeInterval(Double(index + 5) * 86_400), withTime: false)
            return FolderProject(name: name, path: "/\(name)", card: card, hasCardFile: true, mainFile: String(localized: "текст.md"),
                                 words: [1340, 820, 150][index % 3], sources: [4, 0, 2][index % 3],
                                 lastActivity: Date.now.addingTimeInterval(-Double(index + 1) * 5400))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Предпросмотр").sectionCaption()
            menuBar
            panel
            Spacer()
        }
        .padding(24)
    }

    private var menuBar: some View {
        var data = MenuBarData.sample
        data.modeIcon = mode.icon
        data.modeName = mode.name
        return HStack {
            Spacer()
            MenuBarItemImage(config: draft.menuBar.drawn, data: data)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Design.Base.text.color.opacity(0.08)))
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: mode.icon)
                Text(mode.name.isEmpty ? String(localized: "Новый профиль") : mode.name).fontWeight(.semibold)
            }
            .scaledFont(.callout)
            if !draft.hiddenModules.contains(.limits) {
                VStack(alignment: .leading, spacing: 4) {
                    sampleBar(String(localized: "Сессия"), 0.34, .success)
                    sampleBar(String(localized: "Неделя"), 0.58, .attention)
                }
            }
            if mode.calendar != .off, mode.source.isFolders, !draft.hiddenModules.contains(.upcoming) {
                Rectangle().fill(Design.Base.text.color.opacity(0.07)).frame(height: 1)
                Text("Ближайшее").scaledFont(.caption, weight: .semibold).foregroundStyle(Design.Base.secondary.color)
                ForEach(sampleProjects.prefix(2)) { project in
                    HStack {
                        Image(systemName: "flag").foregroundStyle(Design.Base.secondary.color)
                        Text(project.name)
                        Spacer()
                        Text(project.card.deadline.map { CalendarText.relative($0, hasTime: false) } ?? "").foregroundStyle(Design.Base.secondary.color)
                    }
                    .scaledFont(.caption)
                }
            }
            if mode.showProjects {
                Rectangle().fill(Design.Base.text.color.opacity(0.07)).frame(height: 1)
                if mode.source.isGit {
                    gitRow("my-app", branch: "main", detail: String(localized: "2 файла · PR #12 ✓"), color: .attention)
                    gitRow("website", branch: "feat/blog", detail: String(localized: "чисто · 3 ч назад"), color: .success)
                } else if mode.source.isFolders {
                    ForEach(sampleProjects) { project in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(project.name).fontWeight(.medium)
                                Spacer()
                                if let stage = project.card.stage {
                                    StageChip(stage: stage, index: mode.stageList.firstIndex(of: stage), count: mode.stageList.count)
                                }
                            }
                            let metrics = mode.metrics.compactMap(FolderMetric.init(rawValue:))
                                .compactMap { $0.text(for: project, wordsPerMinute: mode.wordsPerMinute) }
                            if !metrics.isEmpty {
                                Text(metrics.joined(separator: " · ")).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
                            }
                        }
                    }
                    FlowLayout(spacing: 4) {
                        ForEach(mode.commands.prefix(4) + [CommandTemplate.customTask]) { command in
                            Text(command.title).scaledFont(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Design.Base.text.color.opacity(0.08)))
                        }
                    }
                }
            }
        }
        .scaledFont(.callout)
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .foregroundStyle(Design.Base.text.color)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Design.Base.card.color).shadow(color: .black.opacity(0.22), radius: 16, y: 6))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.08)))
    }

    private func sampleBar(_ title: String, _ value: Double, _ color: Color) -> some View {
        // Bars, as in the panel.
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                Spacer()
                Text(verbatim: UsageText.percent(value * 100)).scaledFont(.caption, weight: .medium).monospacedDigit()
            }
            SampleLimitBar(value: value * 100)
        }
    }

    private func gitRow(_ name: String, branch: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).fontWeight(.medium)
                Spacer()
            }
            Text("\(branch) · \(detail)").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
        }
    }
}
