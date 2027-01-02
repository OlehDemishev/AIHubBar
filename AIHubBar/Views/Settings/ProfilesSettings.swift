import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → «Режимы»: list of modes on the left, the selected mode's blocks on the right (SPEC-modes §2).
struct ProfilesSettings: View {
    @Environment(ProfileStore.self) private var modes
    @Environment(\.openWindow) private var openWindow
    @State private var confirmingDelete = false
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ImportConfirmation()
            HStack(alignment: .top, spacing: 0) {
                list
                    .frame(width: 190)
                Divider()
                if let mode = modes.modes.first(where: { $0.id == (selection ?? modes.currentID) }) {
                    ProfileEditor(mode: mode)
                        .id(mode.id)
                } else {
                    Text("Выберите профиль").foregroundStyle(Design.Base.secondary.color).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear { selection = selection ?? modes.currentID }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $selection) {
                ForEach(modes.modes) { mode in
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { modes.enabledIDs.contains(mode.id) },
                            set: { modes.setEnabled(mode.id, $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .help("Показывать в переключателе панели")
                        Image(systemName: mode.icon).frame(width: 16)
                        // One kind of check mark (the checkbox: in the switcher); the current mode is said in words.
                        VStack(alignment: .leading, spacing: 0) {
                            Text(mode.name).lineLimit(1).truncationMode(.middle)
                            if mode.id == modes.currentID {
                                Text("текущий").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .help(mode.name)
                    .tag(mode.id)
                }
            }
            .listStyle(.sidebar)
            // The sidebar material would run up under the Settings tabs; one window colour instead.
            .scrollContentBackground(.hidden)

            HStack(spacing: 4) {
                Menu {
                    Button("Помощник…") {
                        NSApp.activate()
                        openWindow(.assistant)
                    }
                    Divider()
                    Section("Сразу из шаблона") {
                        ForEach(Self.templates) { template in
                            Button(template.title) { add(template) }
                        }
                    }
                } label: { Label("Добавить профиль из шаблона", systemImage: "plus").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Добавить профиль из шаблона")
                Button { selection.map { _ = modes.duplicate($0) } } label: { Label("Дублировать", systemImage: "plus.square.on.square").labelStyle(.iconOnly) }
                    .help("Дублировать")
                Button { selection.map { modes.move($0, by: -1) } } label: { Label("Выше", systemImage: "arrow.up").labelStyle(.iconOnly) }
                    .help("Выше")
                Button { selection.map { modes.move($0, by: 1) } } label: { Label("Ниже", systemImage: "arrow.down").labelStyle(.iconOnly) }
                    .help("Ниже")
                Spacer()
                Menu {
                    Button("Экспорт профиля…") { selection.map(exportMode) }
                    Button("Импорт…") { SettingsFiles.chooseImport(into: modes) }
                } label: { Label("Экспорт и импорт", systemImage: "square.and.arrow.up.on.square").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Экспорт и импорт")
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Удалить профиль", systemImage: "trash").labelStyle(.iconOnly)
                }
                .disabled(selection == nil || modes.modes.isEmpty)
                .help("Удалить профиль")
                .confirmationDialog("Удалить профиль?", isPresented: $confirmingDelete) {
                    Button("Удалить", role: .destructive) {
                        if let id = selection { modes.delete(id); selection = modes.currentID }
                    }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("Настройки профиля пропадут. Папки проектов останутся на месте.")
                }
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private static let templates = ProfileTemplate.loadAll().filter { $0.isOffered() }

    /// Asks for the folder the template's projects are in (it may be created in the panel), then adds the mode.
    private func add(_ template: ProfileTemplate) {
        // A profile without projects («Утилиты Mac») needs no folder.
        if template.mode.source == .none {
            selection = modes.add(template, folder: "").id
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Выбрать")
        panel.message = "«\(template.title)»: \(template.folderHint)"
        let suggested = PathText.expand(template.mode.source.folder ?? "~/Documents")
        panel.directoryURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: suggested) ? suggested : PathText.expand("~/Documents"))
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selection = modes.add(template, folder: url.path).id
    }

    private func exportMode(_ id: String) {
        guard let bundle = modes.exportMode(id), let mode = bundle.modes.first else { return }
        SettingsFiles.save(bundle, suggestedName: mode.name)
    }
}

/// The right side of «Режимы»: blocks of one mode. Blocks of later stages are listed as coming.
private struct ProfileEditor: View {
    @Environment(ProfileStore.self) private var modes
    @Environment(AIServiceStore.self) private var services
    @Environment(AppSettings.self) private var settings
    @State var mode: Profile

    /// The profile as the store has it now.
    private var stored: Profile? { modes.modes.first { $0.id == mode.id } }

    private static let icons = [
        "chevron.left.forwardslash.chevron.right", "video", "doc.text", "books.vertical", "megaphone", "sparkle",
        "pencil.and.outline", "graduationcap", "briefcase", "paintbrush",
    ]

    var body: some View {
        Form {
            Section {
                IconRow("Название", systemImage: "character.cursor.ibeam") {
                    TextField("Название", text: $mode.name)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                }
                Picker("Значок", systemImage: "star", selection: $mode.icon) {
                    ForEach(Self.icons, id: \.self) { Image(systemName: $0).tag($0) }
                }
                if mode.id != modes.currentID {
                    Button("Сделать текущим") { modes.select(mode.id) }
                }
            }

            panelSection

            Section("Проекты") {
                Picker("Источник", systemImage: "tray.full", selection: Binding(
                    get: { SourceKind(mode.source) },
                    set: { mode.source = $0.source(keeping: mode.source) }
                )) {
                    ForEach(SourceKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                switch mode.source {
                case let .gitBuiltin(path):
                    TildeFolderField(title: String(localized: "Папка проектов"), path: path) { mode.source = .gitBuiltin(projects: $0) }
                case let .folders(path):
                    TildeFolderField(title: String(localized: "Папка проектов"), path: path) { mode.source = .folders($0) }
                case let .inbox(path):
                    TildeFolderField(title: String(localized: "Папка"), path: path) { mode.source = .inbox($0) }
                case .none:
                    EmptyView()
                }
            }

            if case let .gitBuiltin(projects) = mode.source {
                sharedRulesSection(projects: projects)
            }

            if mode.source.isFolders {
                Section {
                    TextField("Этапы", text: Binding(
                        get: { mode.stages.joined(separator: ", ") },
                        // Empty items stay while typing («идея, »); `Profile.stageList` drops them.
                        set: { mode.stages = $0.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
                    ), prompt: Text("идея, черновик, готово"))
                    ForEach(FolderMetric.allCases, id: \.self) { metric in
                        Toggle(metric.title, isOn: Binding(
                            get: { mode.metrics.contains(metric.rawValue) },
                            set: { on in
                                mode.metrics.removeAll { $0 == metric.rawValue }
                                if on {
                                    // Keep the order of FolderMetric.
                                    let order = FolderMetric.allCases.map(\.rawValue)
                                    mode.metrics.append(metric.rawValue)
                                    mode.metrics.sort { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
                                }
                            }
                        ))
                    }
                    Picker("Календарь", systemImage: "calendar", selection: $mode.calendar) {
                        Text("Выключен").tag(CalendarMode.off)
                        Text("Дедлайны и публикации").tag(CalendarMode.dates)
                        Text("+ контент-план").tag(CalendarMode.contentPlan)
                    }
                    Stepper(mode.wordGoal > 0 ? String(localized: "Цель: \(mode.wordGoal) слов/день") : String(localized: "Цель по словам: нет"),
                            value: $mode.wordGoal, in: 0...20000, step: 100)
                    if mode.metrics.contains(FolderMetric.duration.rawValue) {
                        Stepper("Темп речи: \(mode.wordsPerMinute) слов/мин", value: $mode.wordsPerMinute, in: 80...250, step: 10)
                    }
                } header: {
                    Text("Карточка, этапы и метрики")
                } footer: {
                    Text("Карточка проекта — файл проект.md в папке проекта (этап, дедлайн, публикация, формат, главный файл, площадка); этап меняется прямо из панели. Слова считаются по главному файлу.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                }
            }

            Section {
                Picker("Сервис по умолчанию", systemImage: "sparkles", selection: $mode.service) {
                    Text(AIService.claudeCode.title).tag(String?.none)
                    ForEach(services.available.filter { $0 != .claudeCode }, id: \.id) { Text($0.title).tag(String?.some($0.id)) }
                    if let id = mode.service, !services.available.contains(where: { $0.id == id }) {
                        Text((AIService(id: id)?.title ?? id) + String(localized: " — не найден на этом Mac")).tag(String?.some(id))
                    }
                }
                Picker("Права Claude в фоне", systemImage: "lock", selection: $mode.permissions) {
                    ForEach(PermissionProfile.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help("«Только файлы»: читать и писать внутри папки проекта, без терминала и интернета")
                Picker("Где запускать Claude", systemImage: "play.rectangle", selection: $mode.launchMode) {
                    Text("Спрашивать").tag(LaunchMode?.none)
                    ForEach(LaunchMode.allCases, id: \.self) { Text($0.title).tag(LaunchMode?.some($0)) }
                }
            } header: {
                Text("Сервис AI")
            } footer: {
                Text("Сервис команд-шаблонов профиля. Агенты и ключи — Настройки → «Сервисы AI».").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
            }

            if mode.source.isFolders {
                Section {
                    ForEach($mode.commands) { $command in
                        CommandEditor(command: $command, startsOpen: DemoMode.shownState == "command" && command.id == mode.commands.last?.id) { let id = command.id; mode.commands.removeAll { $0.id == id } }
                    }
                    Button("Добавить команду") {
                        mode.commands.append(CommandTemplate(title: String(localized: "Новая команда"), task: "", output: String(localized: "результат-<время>.md")))
                    }
                } header: {
                    Text("Команды проектов")
                } footer: {
                    Text("Подстановки: {проект} {файл} {формат} {площадка} {хронометраж} {текст} {язык}; в имени файла ещё <время> и <файл>. Результат — всегда новый файл в папке проекта. «Своя задача» есть всегда.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                }
            }

            if !mode.source.isFolders {
                Section {
                    Text("Карточка проект.md, этапы, метрики, команды, права в фоне и календарь — у профилей с источником «папки».")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                }
            }
        }
        .settingsFormStyle()
        .onChange(of: mode) { if stored != mode { modes.update(mode) } }
        // The store changes the profile too («Панель», an import, normalizing on save): take its version, so the next
        // edit here doesn't write the old copy back (SPEC-refactor §2.3).
        .onChange(of: stored) { if let stored, stored != mode { mode = stored } }
    }

    /// «Общие правила»: one rules file for all the profile's git projects, which keep a journal in docs/STATUS.md.
    private func sharedRulesSection(projects: String) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { mode.sharedRules != nil },
                set: { mode.sharedRules = $0 ? projects + "/CLAUDE.md" : nil }
            )) {
                Label("Общие правила для всех проектов", systemImage: "list.bullet.rectangle")
            }
            if let rules = mode.sharedRules {
                TildeFolderField(title: String(localized: "Файл правил"), path: rules, file: true) { mode.sharedRules = $0 }
            }
        } header: {
            Text("Правила для Claude")
        } footer: {
            Footnote(text: String(localized: "Включено — «Следующий шаг», «Своя задача» и «Завершить сессию» просят Claude работать по одному файлу правил для всех проектов и вести в каждом проекте журнал docs/STATUS.md: шапка с Next и Needs, записи сверху. Выключено — Claude следует CLAUDE.md или AGENTS.md самого проекта."))
        }
    }

    /// The profile's blocks are edited in Settings → «Что показывать» (SPEC-settings §3); here only what it shows and a way there.
    private var panelSection: some View {
        let shown = modes.panelModules(shown: mode.moduleList.filter(\.shown).map(\.kind))
        let blocks = Label(shown.isEmpty ? String(localized: "Панель пуста") : shown.map(\.title).joined(separator: " · "),
                           systemImage: "rectangle.stack")
        // Its name whole at every text size and in every language: it never shrinks, the row gives way instead.
        let edit = Button("Изменить в «Что показывать»…") {
            UserDefaults.standard.set(mode.id, forKey: StorageKey.panelProfile)
            SettingsRoute.open(.show)
        }
        .fixedSize()
        return Section {
            // Side by side while the blocks fit on one line beside the whole button; otherwise the button goes under them.
            ViewThatFits(in: .horizontal) {
                LabeledContent { edit } label: { blocks.lineLimit(1) }
                VStack(alignment: .leading, spacing: 8) {
                    blocks.lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    edit
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } header: {
            Text("Панель")
        } footer: {
            Footnote(text: String(localized: "Блоки панели этого профиля сверху вниз. «Ближайшее» и «Проекты» появляются, когда у профиля включён календарь или есть источник проектов."))
        }
    }
}

/// A `~`-path with «Выбрать…»; red when the folder does not exist on this Mac (e.g. after an import).
private struct TildeFolderField: View {
    let title: String
    let path: String
    /// A Markdown file instead of a folder («Общие правила»).
    var file = false
    let onChange: (String) -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                Text(path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(FileManager.default.fileExists(atPath: PathText.expand(path)) ? .primary : Color.failure)
                    .help(FileManager.default.fileExists(atPath: PathText.expand(path)) ? PathText.expand(path)
                          : file ? String(localized: "Файла нет на этом Mac — выберите свой") : String(localized: "Папки нет на этом Mac — выберите свою"))
                Button("Выбрать…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = !file
                    panel.canChooseFiles = file
                    if file, let markdown = UTType(filenameExtension: "md") { panel.allowedContentTypes = [markdown] }
                    let expanded = URL(fileURLWithPath: PathText.expand(path))
                    panel.directoryURL = file ? expanded.deletingLastPathComponent() : expanded
                    NSApp.activate()
                    if panel.runModal() == .OK, let url = panel.url { onChange(PathText.tilde(url.path)) }
                }
            }
        } label: {
            Label(title, systemImage: file ? "doc.text" : "folder")
        }
    }
}

/// «Заменить всё / Добавить режимы / Отмена» for a file waiting to be imported.
struct ImportConfirmation: View {
    @Environment(ProfileStore.self) private var modes

    var body: some View {
        if let pending = modes.pendingImport {
            // Design D: a quiet band with a hairline under it, one main button; no accent ground.
            VStack(alignment: .leading, spacing: 8) {
                Text("Импорт «\(pending.url.lastPathComponent)»").scaledFont(.headline).foregroundStyle(Design.Base.text.color)
                Text(Self.summary(pending.bundle)).scaledFont(.callout).foregroundStyle(Design.Base.secondary.color)
                // Names whole: in the assistant's narrow column the buttons go to a second line instead.
                FlowLayout(spacing: 8) {
                    if pending.bundle.format == SettingsBundle.settingsFormat {
                        Button("Заменить все настройки") { modes.importBundle(pending.bundle, style: .replace) }.fixedSize()
                    }
                    PrimaryBarButton(title: "Добавить профили", keys: []) { modes.importBundle(pending.bundle, style: .add) }.fixedSize()
                    Button("Отмена") { modes.cancelImport() }.fixedSize()
                }
                .buttonStyle(QuietButtonStyle())
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Design.Base.text.color.opacity(0.05))
            .overlay(alignment: .bottom) { Rectangle().fill(Design.Base.text.color.opacity(0.08)).frame(height: 1) }
        } else if let message = modes.lastMessage {
            Text(message).scaledFont(.callout).foregroundStyle(Design.Base.secondary.color).padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    static func summary(_ bundle: SettingsBundle) -> String {
        let names = bundle.modes.map(\.name).joined(separator: ", ")
        let what = bundle.format == SettingsBundle.settingsFormat ? String(localized: "Все настройки и профили") : String(localized: "Профиль")
        let missing = bundle.modes.flatMap(ProfileStore.missingFolders)
        return "\(what): \(names)." + (missing.isEmpty ? "" : String(localized: " Нет на этом Mac: \(missing.joined(separator: ", ")) — после импорта выберите свои папки."))
    }
}

/// Save / open panels for `*.aihubbar` files.
@MainActor
enum SettingsFiles {
    static let type = UTType(exportedAs: "com.demishev.aihubbar.settings", conformingTo: .json)
    /// `*.claudepult`, exported before 1.0.
    static let legacyType = UTType(importedAs: "com.demishev.claudepult.settings", conformingTo: .json)

    static func save(_ bundle: SettingsBundle, suggestedName: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = suggestedName + ".aihubbar"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ProfileStore.encode(bundle).write(to: url, options: .atomic)
            AppLog.action("Exported \(bundle.format) to \(url.lastPathComponent)", says: String(localized: "Экспортировано в \(url.lastPathComponent)"))
        } catch {
            AppLog.error("Export failed: \(error.localizedDescription)")
            NSAlert(error: error).runModal()
        }
    }

    static func chooseImport(into modes: ProfileStore) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [type, legacyType, .json]
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        modes.prepareImport(from: url)
    }
}

/// The project sources a mode can be switched between in Settings.
private enum SourceKind: CaseIterable, Hashable {
    case git, folders, inbox, none

    init(_ source: ProjectSource) {
        switch source {
        case .gitBuiltin: self = .git
        case .folders: self = .folders
        case .inbox: self = .inbox
        case .none: self = .none
        }
    }

    var title: String {
        switch self {
        case .git: String(localized: "git-репозитории")
        case .folders: String(localized: "папки (каждая подпапка — проект)")
        case .inbox: String(localized: "одна папка")
        case .none: String(localized: "без проектов")
        }
    }

    /// The new source, keeping the folder the mode already had.
    func source(keeping old: ProjectSource) -> ProjectSource {
        let folder = old.folder ?? "~/Documents"
        switch self {
        case .git: return .gitBuiltin(projects: folder)
        case .folders: return .folders(folder)
        case .inbox: return .inbox(folder)
        case .none: return .none
        }
    }
}

/// One command of a folder mode, folded into a line until opened.
struct CommandEditor: View {
    @Binding var command: CommandTemplate
    /// The demo copy's picture of an opened command.
    var startsOpen = false
    let onDelete: () -> Void
    @Environment(AIServiceStore.self) private var services

    @State private var isOpen = false

    /// Design D (macOS 15, where the form is drawn in D): the command's name is a row that opens the rest as rows of
    /// the same group, each field with its name on the left. On macOS 14 the system's disclosure group stays.
    var body: some View {
        if #available(macOS 15.0, *) {
            // The system's disclosure with nothing inside: its triangle and its «expanded» / «collapsed» for VoiceOver
            // stay the system's; what it opens are the rows below. A click on the name opens it too.
            DisclosureGroup(isExpanded: $isOpen) { EmptyView() } label: {
                Text(verbatim: command.title)
                    .fontWeight(isOpen ? .semibold : .regular)
                    .foregroundStyle(Design.Base.text.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { isOpen.toggle() }
            }
            .onAppear { if startsOpen { isOpen = true } }
            if isOpen { fields }
        } else {
            DisclosureGroup(command.title) { fields }
        }
    }

    /// «Спросить перед запуском»: its hint is a sentence, so on macOS 15 the field has the row's whole width under
    /// its name, as «Задача».
    @ViewBuilder private var asks: some View {
        let field = TextField("Спросить перед запуском", text: Binding(
            get: { command.asks ?? "" },
            set: { command.asks = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        ), prompt: Text("пусто — запускать сразу; «Язык», «Тон»…"))
        if #available(macOS 15.0, *) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Спросить перед запуском").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                field.labelsHidden()
            }
        } else {
            field
        }
    }

    /// A field as a row of its own says what it is: its name on the left, as the profile's «Название» above.
    @ViewBuilder private func named(_ title: LocalizedStringKey, @ViewBuilder field: () -> some View) -> some View {
        if #available(macOS 15.0, *) {
            LabeledContent(title) { field().labelsHidden().multilineTextAlignment(.trailing) }
        } else {
            field()
        }
    }

    @ViewBuilder private var fields: some View {
            named("Название") { TextField("Название", text: $command.title) }
            named("Файл результата") { TextField("Файл результата", text: $command.output, prompt: Text("хуки.md")) }
            Picker("На чём", systemImage: "doc", selection: $command.input) {
                ForEach(CommandTemplate.Input.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            asks
            Picker("Сервис", systemImage: "sparkles", selection: $command.service) {
                Text("Сервис профиля").tag(String?.none)
                ForEach(services.available, id: \.id) { Text($0.title).tag(String?.some($0.id)) }
                // The saved one stays chosen where it is not there any more.
                if let id = command.service, !services.available.contains(where: { $0.id == id }) {
                    Text((AIService(id: id)?.title ?? id) + String(localized: " — не найден на этом Mac")).tag(String?.some(id))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Задача").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                TextEditor(text: $command.task)
                    .scaledFont(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 70)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.08)))
            }
            ConfirmedButton(title: "Удалить команду", message: command.title, action: onDelete) { Text("Удалить команду") }
    }
}
