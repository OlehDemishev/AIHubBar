import AppKit
import SwiftUI

// The Skills Catalog in the panel (docs/specs/SPEC-skills.md): the «Скиллы» block on the main panel, and the
// «Скиллы» section that the header's button opens in the same panel — a list, filters and a skill's card.
// Everything a skill says about itself — its name, description, files, the lines the scanner quotes — is shown as
// plain text, never as Markdown or a link.

/// A section of the panel that takes the place of the blocks.
enum PanelSection: Equatable {
    /// The Skills Catalog; with a skill's id, its card.
    case skills(Int?)
}

// MARK: - Words

extension SkillVerdict {
    var title: String {
        switch self {
        case .safe: String(localized: "Безопасно")
        case .review: String(localized: "Проверить")
        case .dangerous: String(localized: "Опасно")
        }
    }

    var hint: String {
        switch self {
        case .safe: String(localized: "Только инструкции: без скриптов и обращений в сеть")
        case .review: String(localized: "Есть скрипты, обращения в сеть или настройки. Прочитайте находки, прежде чем полагаться на скилл")
        case .dangerous: String(localized: "Похоже на атаку: отправка данных наружу, скрытый код или инструкции, закрепление в системе")
        }
    }

    var color: Color {
        switch self {
        case .safe: .success
        case .review: .attention
        case .dangerous: .failure
        }
    }
}

extension SkillSeverity {
    var title: String {
        switch self {
        case .critical: String(localized: "Критично")
        case .high: String(localized: "Серьёзно")
        case .medium: String(localized: "Средне")
        case .low: String(localized: "Слабо")
        case .info: String(localized: "Заметка")
        }
    }

    var color: Color {
        switch self {
        case .critical: .failure
        case .high: .attention
        case .medium: .yellow
        case .low, .info: .secondary
        }
    }
}

extension SkillAgent {
    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        }
    }
}

extension SkillCategory {
    var title: String {
        switch self {
        case .scripts: String(localized: "Скрипты и файлы")
        case .network: String(localized: "Сеть")
        case .execution: String(localized: "Запуск кода")
        case .secrets: String(localized: "Ключи и пароли")
        case .system: String(localized: "Изменения в системе")
        case .dependencies: String(localized: "Пакеты")
        case .obfuscation: String(localized: "Скрытый код")
        case .injection: String(localized: "Инструкции против вас")
        case .plugin: String(localized: "Hooks, MCP и разрешения")
        case .metadata: String(localized: "О скилле")
        }
    }
}

extension SkillAssessment.Capability {
    var title: String {
        switch self {
        case .network: String(localized: "Сеть")
        case .sendsData: String(localized: "Отправляет данные")
        case .runsCode: String(localized: "Запускает код")
        case .readsSecrets: String(localized: "Читает ключи")
        case .changesSystem: String(localized: "Меняет систему")
        case .changesAgent: String(localized: "Меняет агента")
        case .installsPackages: String(localized: "Ставит пакеты")
        case .hooks: String(localized: "Hooks")
        case .mcp: String(localized: "MCP")
        case .hidden: String(localized: "Скрытое")
        case .againstUser: String(localized: "Против вас")
        }
    }

    var symbol: String {
        switch self {
        case .network: "network"
        case .sendsData: "arrow.up.forward.app"
        case .runsCode: "terminal"
        case .readsSecrets: "key"
        case .changesSystem: "gearshape.2"
        case .changesAgent: "lock.open"
        case .installsPackages: "shippingbox"
        case .hooks: "bolt"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .hidden: "eye.slash"
        case .againstUser: "exclamationmark.bubble"
        }
    }
}

extension SkillAssessment.Advice {
    var text: String {
        switch self {
        case .doNotInstall: String(localized: "Не устанавливайте: это похоже на атаку, и никакая правка не делает такой скилл безопасным.")
        case .reviewScriptsFirst: String(localized: "Прочитайте скрипты, прежде чем агент их запустит.")
        case .downloadThenReview: String(localized: "Не запускайте скачанное сразу: сначала сохраните файл и прочитайте его.")
        case .pinVersion: String(localized: "Закрепите версию MCP-сервера, чтобы при каждом запуске не скачивалось новое.")
        case .pinPackages: String(localized: "Закрепите версии пакетов или проверьте их отдельно.")
        case .checkPackageName: String(localized: "Проверьте название пакета: оно похоже на опечатку в популярном.")
        case .narrowTools: String(localized: "Сузьте разрешённые инструменты: не давайте скиллу любые команды оболочки.")
        case .noPermissionChanges: String(localized: "Скиллу не нужно менять разрешения агента — уберите эти настройки.")
        case .useHTTPS: String(localized: "Используйте адрес с именем и https вместо голого IP или http.")
        case .shipReadableSource: String(localized: "Нужен читаемый исходный код вместо сжатого, закодированного или скомпилированного.")
        case .scopeKeys: String(localized: "Убедитесь, что ключ уходит только своему сервису.")
        case .noLinks: String(localized: "Ссылки внутри скилла не нужны: их не копируют и не открывают.")
        case .readHooks: String(localized: "Прочитайте, что запускают hooks: они срабатывают сами, без вопросов.")
        case .addLicense: String(localized: "Нет лицензии: неясно, на каких условиях скилл можно использовать.")
        case .fixFrontmatter: String(localized: "SKILL.md не по стандарту: некоторые агенты такой скилл не загрузят.")
        }
    }
}

// MARK: - Small parts

struct SkillVerdictBadge: View {
    let verdict: SkillVerdict

    var body: some View {
        Text(verdict.title)
            .scaledFont(.caption2, weight: .semibold)
            .foregroundStyle(verdict.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(verdict.color.opacity(0.14)))
            .fixedSize()
            .help(verdict.hint)
    }
}

/// How many findings of each severity, as small coloured numbers.
private struct SkillCounts: View {
    let counts: [Int]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(zip([SkillSeverity.critical, .high, .medium, .low], counts)), id: \.0) { severity, count in
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .scaledFont(.caption2, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(severity.color)
                        .padding(.horizontal, 5)
                        .background(Capsule().fill(severity.color.opacity(0.14)))
                        .help(severity.title)
                }
            }
        }
    }
}

// MARK: - The block on the main panel

/// «Скиллы»: what needs attention first, then which skills the agents used this week.
struct SkillsBlockView: View {
    @Environment(SkillStore.self) private var skills
    @AppStorage(StorageKey.collapsedBlocks) private var collapsedRaw = ""
    let openSection: (Int?) -> Void

    var body: some View {
        let summary = skills.summary
        let collapsed = PanelBlock.collapsed(in: collapsedRaw).contains(.skills)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BlockTitle(block: .skills, title: "Скиллы")
                Spacer(minLength: 4)
                if skills.isRefreshing { ProgressView().controlSize(.mini) }
                ForEach(SkillVerdict.allCases.reversed(), id: \.self) { verdict in
                    if let count = summary.byVerdict[verdict], count > 0 {
                        Text(verbatim: "\(count)")
                            .scaledFont(.caption2, weight: .semibold)
                            .monospacedDigit()
                            .foregroundStyle(verdict.color)
                            .padding(.horizontal, 6)
                            .background(Capsule().fill(verdict.color.opacity(0.14)))
                            .help(verdict.title)
                    }
                }
            }
            // An alert stays in sight even when the block is folded.
            ForEach(summary.blocked.prefix(3)) { row in
                Button { openSection(row.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "nosign")
                        Text(verbatim: row.name).fontWeight(.semibold)
                        Text("в блок-листе, но установлен").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .scaledFont(.caption)
                    .foregroundStyle(.failure)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.failure.opacity(0.1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            ForEach(summary.dangerous.prefix(3)) { alert in
                Button { openSection(alert.row.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(verbatim: alert.row.name).fontWeight(.semibold)
                        Text(alert.rule.map(SkillRuleText.title) ?? SkillVerdict.dangerous.hint).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .scaledFont(.caption)
                    .foregroundStyle(.failure)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.failure.opacity(0.1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Открыть скилл"))
            }
            if summary.conflicts > 0 {
                Button {
                    skills.opensOrder = true
                    openSection(nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.2").foregroundStyle(.attention)
                        Text("Конфликты имён: \(summary.conflicts)").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .scaledFont(.caption)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if summary.unseenChanges > 0 {
                Button {
                    skills.opensChanges = true
                    openSection(nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "eye").foregroundStyle(.attention)
                        Text("Замечено вне каталога: \(summary.unseenChanges)").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .scaledFont(.caption)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !summary.updates.isEmpty {
                Button { openSection(summary.updates.count == 1 ? summary.updates[0].skillID : nil) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.circle.fill").foregroundStyle(Color.accentColor)
                        Text(summary.updates.count == 1 ? String(localized: "Новая версия: \(summary.updates[0].name)") : String(localized: "Новые версии: \(summary.updates.count)"))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .scaledFont(.caption)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !collapsed {
                if summary.total == 0 {
                    Text(skills.lastUpdated == nil ? "Ищу скиллы агентов…" : "Скиллов для Claude Code, Codex, Cursor и Gemini CLI не найдено.")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                } else {
                    if !summary.mostUsed.isEmpty {
                        Text("Используются за 7 дней")
                            .scaledFont(.caption)
                            .foregroundStyle(Design.Base.secondary.color)
                        ForEach(summary.mostUsed) { used in
                            Button { openSection(used.skillID) } label: {
                                HStack(spacing: 6) {
                                    if let verdict = used.verdict { SkillVerdictBadge(verdict: verdict) }
                                    Text(verbatim: used.name).lineLimit(1)
                                    if used.isBuiltIn {
                                        Text("встроен в Claude Code")
                                            .foregroundStyle(Design.Base.secondary.color)
                                            .lineLimit(1)
                                            .help(String(localized: "Скилл встроен в сам Claude Code: своей папки у него нет, проверять в каталоге нечего."))
                                    }
                                    Spacer(minLength: 4)
                                    Text(Self.usedLine(used))
                                        .foregroundStyle(Design.Base.secondary.color)
                                        .lineLimit(1)
                                }
                                .scaledFont(.caption)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Button {
                        if summary.unused > 0 { skills.opensOrder = true }
                        openSection(nil)
                    } label: {
                        HStack(spacing: 4) {
                            Text(summary.unused > 0 ? String(localized: "Не использовались 30 дней: \(summary.unused)") : String(localized: "Все скиллы"))
                            Image(systemName: "chevron.right").scaledFont(.caption2, weight: .semibold)
                        }
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    static func usedLine(_ used: SkillCatalog.Used) -> String {
        let agents = used.agents.map(\.title).joined(separator: ", ")
        return String(localized: "запусков: \(used.count) · \(agents)")
    }
}

// MARK: - The section

/// The «Скиллы» section in place of the blocks: a search, filters and the list; a skill's card above it all.
struct SkillsSectionView: View {
    @Environment(SkillStore.self) private var skills
    @Environment(AppSettings.self) private var settings
    @Binding var section: PanelSection?
    @State private var filters = SkillCatalog.Filters()
    @State private var result = SkillCatalog.Result()
    @State private var card: SkillCatalog.Card?
    /// The skill the card showed last: a change on disk or an install gives it a new id, and the card follows it.
    @State private var lastShown: SkillCatalog.Row?
    /// The chosen skill is no longer in the catalog.
    @State private var isGone = false
    @State private var facets = SkillCatalog.Facets()
    @State private var saved: [SkillCatalog.SavedFilter] = []
    @State private var showsFilters = false
    @State private var showsJournal = false
    @State private var showsOrder = false
    @State private var showsCreate = false
    @State private var createRequest = ""
    /// «Открытые источники»: the index of repositories the open lists name.
    @State private var showsIndex = false
    @State private var indexQuery = ""
    @State private var indexMatches = 0
    /// What the person's model picked for the typed words (SkillAsk); nil for the ordinary search.
    @State private var askPicks: [SkillAsk.Pick]?
    @State private var askedQuestion = ""
    /// Set when the picks are for a project («Скиллы для проекта»): its name and what was read from it.
    @State private var askedProject: String?
    /// The project being asked about now.
    @State private var askingProject: String?
    @State private var askedStack: SkillProjectStack?
    @State private var askedProjectRef: ProjectRef?
    @State private var askedAt: String?
    @State private var askRemembered = false
    @State private var askFailure: String?
    /// Claude Code or an API key is there to ask: `claude-code`, `api` or nil.
    @State private var askAvailable: String?
    /// The folders in the projects folder, for «Для проекта…»: picks work without the Projects block.
    @State private var projectFolders: [ProjectRef] = []
    /// The name being typed for «Сохранить фильтр»; nil while the field is hidden.
    @State private var savingName: String?

    private var chosen: Int? {
        if case .skills(let id) = section { return id }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let chosen {
                if let card, card.row.id == chosen {
                    SkillCardView(card: card)
                } else if isGone {
                    Text("Этого скилла больше нет: его убрали или он изменился.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if showsCreate {
                SkillCreateView(request: $createRequest, openSkill: { id in
                    showsCreate = false
                    section = .skills(id)
                }, close: { showsCreate = false })
            } else if showsOrder {
                SkillOrderView(openSkill: { id in
                    showsOrder = false
                    section = .skills(id)
                }, showSet: { name in
                    showsOrder = false
                    filters = SkillCatalog.Filters()
                    filters.set = name
                })
            } else if showsIndex {
                SkillIndexView(query: $indexQuery) { slug in
                    showsIndex = false
                    filters = SkillCatalog.Filters()
                    filters.sourceRepo = slug
                }
            } else if showsJournal {
                SkillJournalView { id in
                    showsJournal = false
                    section = .skills(id)
                }
            } else {
                filtersBar
                if let askPicks {
                    SkillAskResultsView(question: askedQuestion, project: askedProject, stack: askedStack, pickedAt: askedAt, remembered: askRemembered,
                                        redo: askedProjectRef.map { project in { Task { await askForProject(project, fresh: true) } } }, picks: askPicks, openSkill: { id in section = .skills(id) }, openRepo: { slug in
                        indexQuery = slug
                        showsIndex = true
                    }, close: { self.askPicks = nil })
                } else {
                    updatesList
                    SkillTranslateBar(texts: result.rows.prefix(SkillAsk.maxTexts).map(\.description))
                    list
                }
                if askPicks == nil, !filters.query.trimmingCharacters(in: .whitespaces).isEmpty && indexMatches > 0 {
                    Button {
                        indexQuery = filters.query
                        showsIndex = true
                    } label: {
                        Label(String(localized: "В открытых источниках ещё: \(indexMatches)"), systemImage: "globe")
                            .scaledFont(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
            Text("Проверка снижает риск, но не гарантирует безопасность. При проверке ничего из скилла не запускается.")
                .scaledFont(.caption2)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .task {
            askAvailable = await SkillReviewer.available()
            projectFolders = await Self.projectFolders(in: settings.projectsDirectory)
        }
        .task(id: filters) {
            result = await skills.search(filters)
            let words = filters.query.trimmingCharacters(in: .whitespaces)
            indexMatches = words.isEmpty ? 0 : await skills.index(query: words, limit: 1).matches
        }
        .task(id: skills.pendingProject) {
            guard let project = skills.pendingProject else { return }
            skills.pendingProject = nil
            showsIndex = false
            showsOrder = false
            showsJournal = false
            await askForProject(project)
        }
        .onAppear {
            if skills.opensChanges {
                skills.opensChanges = false
                showsJournal = true
            }
            if skills.opensOrder {
                skills.opensOrder = false
                showsOrder = true
            }
            if skills.opensCreate {
                skills.opensCreate = false
                showsCreate = true
            }
        }
        // The main window's «Создать скилл…» while the section is already shown.
        .onChange(of: skills.opensCreate) {
            guard skills.opensCreate else { return }
            skills.opensCreate = false
            showsOrder = false
            showsIndex = false
            showsJournal = false
            showsCreate = true
        }
        .task(id: chosen) {
            card = nil
            isGone = false
            if let chosen { await loadCard(chosen) }
        }
        .task(id: skills.lastUpdated) {
            facets = await skills.facets()
            saved = await skills.savedFilters()
        }
        .onChange(of: skills.lastUpdated) { reload() }
        .onChange(of: skills.marksVersion) { reload() }
    }

    private func reload() {
        Task {
            result = await skills.search(filters)
            saved = await skills.savedFilters()
            if let chosen { await loadCard(chosen) }
        }
    }

    private func loadCard(_ id: Int) async {
        if let found = await skills.card(id) {
            card = found
            lastShown = found.row
            isGone = false
        } else if let last = lastShown, let next = await skills.locate(last), next != id {
            section = .skills(next)
        } else {
            card = nil
            isGone = true
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                section = chosen == nil ? nil : .skills(nil)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left").scaledFont(.caption, weight: .semibold)
                    Text(chosen == nil ? "Назад" : "Все скиллы")
                }
                .scaledFont(.callout)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            Spacer(minLength: 4)
            Text("Скиллы").scaledFont(.callout, weight: .semibold)
            Spacer(minLength: 4)
            if chosen == nil {
                Button {
                    showsIndex.toggle()
                    if showsIndex { showsOrder = false; showsJournal = false; showsCreate = false }
                } label: {
                    Image(systemName: "globe").foregroundStyle(showsIndex ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.borderless)
                .frame(width: 18, height: 18)
                .help(String(localized: "Открытые источники: репозитории из открытых списков"))
                .accessibilityLabel(String(localized: "Открытые источники: репозитории из открытых списков"))
                Button {
                    showsOrder.toggle()
                    if showsOrder { showsJournal = false; showsIndex = false; showsCreate = false }
                } label: {
                    Image(systemName: "checklist").foregroundStyle(showsOrder ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.borderless)
                .frame(width: 18, height: 18)
                .help(String(localized: "Порядок: конфликты, копии, неиспользуемые, наборы"))
                .accessibilityLabel(String(localized: "Порядок: конфликты, копии, неиспользуемые, наборы"))
                Button {
                    showsJournal.toggle()
                    if showsJournal { showsOrder = false; showsIndex = false; showsCreate = false }
                } label: {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(showsJournal ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.borderless)
                .frame(width: 18, height: 18)
                .help(String(localized: "Журнал изменений"))
                .accessibilityLabel(String(localized: "Журнал изменений"))
            }
            Button {
                Task { await skills.refresh() }
            } label: {
                if skills.isRefreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless)
            .frame(width: 18, height: 18)
            .disabled(skills.isRefreshing)
            .help(String(localized: "Проверить заново"))
        }
    }

    /// The search in plain words: the person's model picks from the catalog and the index (SkillAsk).
    private func ask() async {
        let question = filters.query.trimmingCharacters(in: .whitespaces)
        guard !question.isEmpty else { return }
        askFailure = nil
        switch await skills.ask(question) {
        case .success(let picks):
            askedQuestion = question
            askedProject = nil
            askedProjectRef = nil
            askedStack = nil
            askRemembered = false
            askPicks = picks
        case .failure(let refusal):
            if refusal != .state { askFailure = SkillAskText.failure(refusal) }
        }
    }

    /// «Скиллы для проекта»: what the project is made of is read on this Mac, the model picks from the catalog and the index.
    private func askForProject(_ project: ProjectRef, fresh: Bool = false) async {
        askFailure = nil
        askingProject = project.name
        defer { askingProject = nil }
        switch await skills.askForProject(project.path, fresh: fresh) {
        case .success(let result):
            askedQuestion = ""
            askedProject = project.name
            askedProjectRef = project
            askedStack = result.stack
            askedAt = result.pickedAt
            askRemembered = result.remembered
            askPicks = result.picks
        case .failure(let refusal):
            if refusal != .state { askFailure = SkillAskText.failure(refusal) }
        }
    }

    private var filtersBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Поиск по названию, описанию и заметке", text: $filters.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if askPicks != nil { Task { await ask() } } }
            if askAvailable != nil || !filters.query.trimmingCharacters(in: .whitespaces).isEmpty || askingProject != nil || askFailure != nil {
                HStack(spacing: 6) {
                    if let askingProject {
                        ProgressView().controlSize(.small)
                        Text(verbatim: String(localized: "Подбираю скиллы для «\(askingProject)»…")).scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                    } else if skills.asking {
                        ProgressView().controlSize(.small)
                        Text("Спрашиваю модель…").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                    } else if !filters.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button {
                            Task { await ask() }
                        } label: {
                            Label("Найти по смыслу с AI", systemImage: "sparkles").scaledFont(.caption)
                        }
                        .buttonStyle(.borderless)
                        .disabled(askAvailable == nil)
                        .help(askAvailable == nil
                              ? String(localized: "Нужен Claude Code на этом Mac или ключ Anthropic в Настройках → «Сервисы AI».")
                              : String(localized: "Опишите задачу своими словами: ваша модель подберёт скиллы из каталога и открытых источников. Запрос уйдёт в Claude Code по подписке или в Anthropic API с вашим ключом."))
                    }
                    Spacer(minLength: 0)
                    if askAvailable != nil && askingProject == nil && !skills.asking {
                        Button {
                            if createRequest.isEmpty { createRequest = filters.query.trimmingCharacters(in: .whitespaces) }
                            showsCreate = true
                        } label: {
                            Label("Создать…", systemImage: "plus.square")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .scaledFont(.caption)
                        .fixedSize()
                        .help(String(localized: "Создать скилл своими словами: его напишет ваша модель, а каталог проверит."))
                        projectMenu
                    }
                }
                if let askFailure { Text(verbatim: askFailure).scaledFont(.caption2).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true) }
            }
            if askPicks == nil {
                HStack(spacing: 4) {
                    verdictChip(nil, title: String(localized: "Все \(result.total)"))
                    ForEach(SkillVerdict.allCases.reversed(), id: \.self) { verdict in
                        verdictChip(verdict, title: "\(verdict.title) \(result.byVerdict[verdict] ?? 0)")
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 8) {
                SkillChip(title: String(localized: "Избранное"), symbol: filters.favoritesOnly ? "star.fill" : "star", isOn: filters.favoritesOnly) {
                    filters.favoritesOnly.toggle()
                }
                Menu {
                    Picker("Порядок", selection: $filters.sort) {
                        ForEach(SkillCatalog.Filters.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(filters.sort.title, systemImage: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .scaledFont(.caption)
                .fixedSize()
                .help(String(localized: "Порядок"))
                Spacer(minLength: 4)
                savedMenu
                Button { withAnimation(.snappy(duration: 0.2)) { showsFilters.toggle() } } label: {
                    HStack(spacing: 3) {
                        Image(systemName: filters.activeCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        Text("Фильтры")
                        if filters.activeCount > 0 { Text(verbatim: "\(filters.activeCount)").monospacedDigit().fontWeight(.semibold) }
                    }
                    .scaledFont(.caption)
                    .foregroundStyle(filters.activeCount > 0 || showsFilters ? Color.accentColor : Color.primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let repo = filters.sourceRepo {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle")
                    Text(verbatim: String(localized: "Источник: \(repo)"))
                    Button { filters.sourceRepo = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                }
                .scaledFont(.caption)
                .foregroundStyle(Color.accentColor)
            }
            if let set = filters.set {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack")
                    Text(verbatim: String(localized: "Набор: \(set)"))
                    Button { filters.set = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                }
                .scaledFont(.caption)
                .foregroundStyle(Color.accentColor)
            }
            if let name = savingName {
                HStack(spacing: 6) {
                    TextField("Название фильтра", text: Binding(get: { name }, set: { savingName = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveCurrent)
                    Button("Сохранить", action: saveCurrent).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Отмена") { savingName = nil }
                }
                .scaledFont(.caption)
            }
            if showsFilters { SkillFilterPanel(filters: $filters, facets: facets) }
        }
    }

    /// «Для проекта…»: the model picks skills for a project read from its folder, the same as the project row's «Скиллы».
    private var projectMenu: some View {
        Menu {
            ForEach(projectFolders, id: \.path) { project in
                Button(project.name) { skills.pendingProject = project }
            }
            if !projectFolders.isEmpty { Divider() }
            Button("Другая папка…", action: chooseProjectFolder)
        } label: {
            Label("Для проекта…", systemImage: "folder")
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .scaledFont(.caption)
        .fixedSize()
        .help(String(localized: "Подобрать скиллы для проекта: на этом Mac читается, из чего он сделан, и ваша модель выбирает из каталога и открытых источников."))
    }

    private func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(filePath: PathText.expand(settings.projectsDirectory))
        panel.prompt = String(localized: "Подобрать")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        skills.pendingProject = ProjectRef(name: url.lastPathComponent, path: url.path)
    }

    /// The visible folders in the projects folder, by name, at most 40.
    nonisolated static func projectFolders(in directory: String) async -> [ProjectRef] {
        let root = URL(filePath: PathText.expand(directory))
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(40)
            .map { ProjectRef(name: $0.lastPathComponent, path: $0.path) }
    }

    private var savedMenu: some View {
        Menu {
            if saved.isEmpty {
                Text("Сохранённых фильтров пока нет")
            } else {
                ForEach(saved) { item in
                    Button { filters = item.filters } label: { Text(verbatim: item.name) }
                }
            }
            Divider()
            Button("Сохранить текущий фильтр…") { savingName = "" }
            if !saved.isEmpty {
                Menu("Удалить") {
                    ForEach(saved) { item in
                        Button { Task { await skills.deleteFilter(item.id) } } label: { Text(verbatim: item.name) }
                    }
                }
            }
        } label: {
            Image(systemName: "bookmark")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Сохранённые фильтры"))
    }

    private func saveCurrent() {
        guard let name = savingName?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        savingName = nil
        let current = filters
        Task { await skills.saveFilter(name, current) }
    }

    private func verdictChip(_ verdict: SkillVerdict?, title: String) -> some View {
        let on = filters.verdict == verdict
        return Button { filters.verdict = verdict } label: {
            Text(verbatim: title)
                .scaledFont(.caption2, weight: on ? .semibold : .regular)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(on ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Copies the catalog installed whose source has a newer version: each opens its card, where the change is shown.
    @ViewBuilder
    private var updatesList: some View {
        let updates = skills.summary.updates
        if !updates.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Новые версии: \(updates.count)").scaledFont(.caption, weight: .semibold)
                ForEach(updates) { update in
                    Button { if let id = update.skillID { section = .skills(id) } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle.fill").foregroundStyle(Color.accentColor)
                            Text(verbatim: update.name).scaledFont(.caption)
                            SkillVerdictBadge(verdict: update.verdict)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.08)))
        }
    }

    @ViewBuilder
    private var list: some View {
        if result.rows.isEmpty {
            Text(result.total == 0 && filters == SkillCatalog.Filters() ? "Скиллов для Claude Code, Codex, Cursor и Gemini CLI не найдено." : "Ничего не подходит.")
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(result.rows) { row in
                    SkillRowView(row: row, showsUses: filters.sort == .mostUsed) { section = .skills(row.id) }
                }
            }
        }
    }
}

private struct SkillRowView: View {
    @Environment(SkillStore.self) private var skills
    let row: SkillCatalog.Row
    var showsUses = false
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        SkillVerdictBadge(verdict: row.verdict)
                        Text(verbatim: row.name).scaledFont(.callout, weight: .medium).lineLimit(1)
                        if row.kind == "plugin" { Text("плагин").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color) }
                        if row.isOff { Text("выключен").scaledFont(.caption2).foregroundStyle(.attention) }
                        if row.isTrusted { Image(systemName: "checkmark.seal").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).help(String(localized: "Доверенный автор")) }
                        if row.isBlocked { Text("в блок-листе").scaledFont(.caption2, weight: .semibold).foregroundStyle(.failure) }
                        if row.reports > 0 { Image(systemName: "exclamationmark.bubble").scaledFont(.caption2).foregroundStyle(.attention).help(String(localized: "Есть ваша жалоба")) }
                        if !row.note.isEmpty {
                            Image(systemName: "note.text").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).help(Text(verbatim: row.note))
                        }
                        Spacer(minLength: 4)
                        if showsUses, row.uses > 0 {
                            Text("запусков: \(row.uses)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                        }
                        SkillCounts(counts: row.counts)
                    }
                    if !row.description.isEmpty {
                        Text(verbatim: skills.shown(row.description))
                            .scaledFont(.caption)
                            .foregroundStyle(Design.Base.secondary.color)
                            .lineLimit(1)
                    }
                    SkillOriginBadge(row: row)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            SkillStarButton(id: row.id, isFavorite: row.isFavorite)
                // Faint until the row is hovered, never hidden: VoiceOver and the keyboard must reach it.
                .opacity(row.isFavorite || hovered ? 1 : 0.35)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? Color.primary.opacity(0.075) : .clear))
        .onHover { hovered = $0 }
    }
}

/// The star that adds a skill to the favourites or takes it out.
private struct SkillStarButton: View {
    @Environment(SkillStore.self) private var skills
    let id: Int
    let isFavorite: Bool

    var body: some View {
        Button { Task { await skills.setFavorite(id, !isFavorite) } } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? Color.yellow : Design.Base.secondary.color)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isFavorite ? String(localized: "Убрать из избранного") : String(localized: "В избранное"))
    }
}

/// A small switch in the filters: a word with an optional icon, highlighted while on.
private struct SkillChip: View {
    let title: String
    var symbol: String?
    var isOn: Bool
    /// Shown struck through in red: «не может».
    var isExcluded = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol) }
                Text(verbatim: title).strikethrough(isExcluded)
            }
            .scaledFont(.caption2, weight: isOn || isExcluded ? .semibold : .regular)
            .foregroundStyle(isExcluded ? Color.failure : isOn ? Color.accentColor : Color.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(isExcluded ? Color.failure.opacity(0.12) : isOn ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Every filter the catalog knows, in groups of chips.
private struct SkillFilterPanel: View {
    @Binding var filters: SkillCatalog.Filters
    let facets: SkillCatalog.Facets

    /// The risk bands offered, matching the verdict thresholds' feel: low, middling, high.
    private static let riskBands: [(Int, Int)] = [(0, 100), (0, 19), (20, 59), (60, 100)]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            group("Риск") {
                ForEach(Array(Self.riskBands.enumerated()), id: \.offset) { _, band in
                    SkillChip(title: Self.riskTitle(band), isOn: filters.minRisk == band.0 && filters.maxRisk == band.1) {
                        filters.minRisk = band.0
                        filters.maxRisk = band.1
                    }
                }
            }
            group("Агент") {
                ForEach(SkillAgent.allCases, id: \.self) { agent in
                    SkillChip(title: agent.title, isOn: filters.agents.contains(agent)) { filters.agents.toggle(agent) }
                }
            }
            if facets.scopes.count > 1 {
                group("Где установлен") {
                    ForEach(facets.scopes, id: \.self) { scope in
                        SkillChip(title: Self.scopeTitle(scope), isOn: filters.scopes.contains(scope)) { filters.scopes.toggle(scope) }
                    }
                }
            }
            group("Откуда") {
                SkillChip(title: String(localized: "Установленные"), isOn: filters.origin == .installed) { filters.origin = filters.origin == .installed ? .any : .installed }
                SkillChip(title: String(localized: "Из источников, не установленные"), isOn: filters.origin == .available) { filters.origin = filters.origin == .available ? .any : .available }
                SkillChip(title: String(localized: "Официальные"), symbol: "checkmark.seal", isOn: filters.officialOnly) { filters.officialOnly.toggle() }
                SkillChip(title: "★ 100+", isOn: filters.minStars == 100) { filters.minStars = filters.minStars == 100 ? nil : 100 }
                SkillChip(title: "★ 1000+", isOn: filters.minStars == 1000) { filters.minStars = filters.minStars == 1000 ? nil : 1000 }
            }
            group("Тип и состояние") {
                SkillChip(title: String(localized: "Скиллы"), isOn: filters.kind == "skill") { filters.kind = filters.kind == "skill" ? nil : "skill" }
                SkillChip(title: String(localized: "Плагины"), isOn: filters.kind == "plugin") { filters.kind = filters.kind == "plugin" ? nil : "plugin" }
                SkillChip(title: String(localized: "Включены"), isOn: filters.state == .on) { filters.state = filters.state == .on ? .any : .on }
                SkillChip(title: String(localized: "Выключены"), isOn: filters.state == .off) { filters.state = filters.state == .off ? .any : .off }
                SkillChip(title: String(localized: "Без скриптов"), isOn: filters.noScripts) { filters.noScripts.toggle() }
                SkillChip(title: String(localized: "С заметкой"), symbol: "note.text", isOn: filters.withNote) { filters.withNote.toggle() }
                SkillChip(title: String(localized: "С жалобой"), symbol: "exclamationmark.bubble", isOn: filters.withReport) { filters.withReport.toggle() }
                SkillChip(title: String(localized: "В блок-листе"), symbol: "nosign", isOn: filters.blockedOnly) { filters.blockedOnly.toggle() }
                SkillChip(title: String(localized: "Доверенные авторы"), symbol: "checkmark.seal", isOn: filters.trustedOnly) { filters.trustedOnly.toggle() }
                SkillChip(title: String(localized: "AI-проверен"), symbol: "sparkles", isOn: filters.aiReviewed) { filters.aiReviewed.toggle() }
            }
            group("Использование") {
                SkillChip(title: String(localized: "Запускались за 30 дней"), isOn: filters.usage == .used) { filters.usage = filters.usage == .used ? .any : .used }
                SkillChip(title: String(localized: "Не запускались 30 дней"), isOn: filters.usage == .unused) { filters.usage = filters.usage == .unused ? .any : .unused }
                SkillChip(title: String(localized: "Новые за 7 дней"), isOn: filters.newWithinDays == 7) { filters.newWithinDays = filters.newWithinDays == 7 ? nil : 7 }
                SkillChip(title: String(localized: "Новые за 30 дней"), isOn: filters.newWithinDays == 30) { filters.newWithinDays = filters.newWithinDays == 30 ? nil : 30 }
            }
            group("Находки") {
                ForEach(SkillCategory.allCases.filter { $0 != .metadata }, id: \.self) { category in
                    SkillChip(title: category.title, isOn: filters.findings.contains(category)) { filters.findings.toggle(category) }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                group("Что может скилл") {
                    ForEach(SkillAssessment.Capability.allCases, id: \.self) { capability in
                        SkillChip(title: capability.title, symbol: capability.symbol, isOn: filters.can.contains(capability), isExcluded: filters.cannot.contains(capability)) {
                            // Off → can → can't → off.
                            if filters.can.contains(capability) {
                                filters.can.remove(capability)
                                filters.cannot.insert(capability)
                            } else if filters.cannot.contains(capability) {
                                filters.cannot.remove(capability)
                            } else {
                                filters.can.insert(capability)
                            }
                        }
                    }
                }
                Text("Нажмите раз — может, ещё раз — не может.").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
            }
            HStack(spacing: 10) {
                Menu {
                    Picker("Лицензия", selection: $filters.license) {
                        Text("Любая лицензия").tag(String?.none)
                        if facets.hasUnlicensed { Text("Без лицензии").tag(String?.some("")) }
                        ForEach(facets.licenses, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(Self.licenseTitle(filters.license))
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .scaledFont(.caption)
                .fixedSize()
                if !facets.authors.isEmpty {
                    Menu {
                        Picker("Автор", selection: $filters.author) {
                            Text("Любой автор").tag(String?.none)
                            ForEach(facets.authors, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(filters.author.map { String(localized: "Автор: \($0)") } ?? String(localized: "Любой автор"))
                    }
                    .menuStyle(.borderlessButton)
                    .controlSize(.small)
                    .scaledFont(.caption)
                    .fixedSize()
                }
                Spacer(minLength: 4)
                if filters.activeCount > 0 {
                    Button("Сбросить") {
                        var plain = SkillCatalog.Filters()
                        plain.query = filters.query
                        plain.verdict = filters.verdict
                        plain.sort = filters.sort
                        plain.favoritesOnly = filters.favoritesOnly
                        filters = plain
                    }
                    .buttonStyle(.borderless)
                    .scaledFont(.caption)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func group(_ title: LocalizedStringKey, @ViewBuilder _ chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).scaledFont(.caption2, weight: .semibold).foregroundStyle(Design.Base.secondary.color)
            FlowRow(spacing: 4) { chips() }
        }
    }

    static func riskTitle(_ band: (Int, Int)) -> String {
        switch band {
        case (0, 100): String(localized: "Любой")
        case (0, _): String(localized: "до \(band.1 + 1)")
        case (_, 100): String(localized: "от \(band.0)")
        default: String(localized: "\(band.0)–\(band.1)")
        }
    }

    static func scopeTitle(_ scope: String) -> String {
        scope == "project" ? String(localized: "в проекте") : SkillCardView.scope(scope)
    }

    static func licenseTitle(_ license: String?) -> String {
        switch license {
        case nil: String(localized: "Любая лицензия")
        case ""?: String(localized: "Без лицензии")
        case let name?: String(localized: "Лицензия: \(name)")
        }
    }
}

extension SkillCatalog.Filters.Sort {
    var title: String {
        switch self {
        case .risk: String(localized: "Сначала опасные")
        case .name: String(localized: "По названию")
        case .mostUsed: String(localized: "Чаще запускаемые")
        case .newest: String(localized: "Новые и изменённые")
        }
    }
}

extension Set {
    mutating func toggle(_ member: Element) {
        if contains(member) { remove(member) } else { insert(member) }
    }
}

// MARK: - A skill's card

struct SkillCardView: View {
    @Environment(SkillStore.self) private var skills
    let card: SkillCatalog.Card
    @State private var preview: SkillCatalog.Preview?
    /// The line a finding pointed at: the preview scrolls to it.
    @State private var focusLine: Int?
    @State private var showsAllFindings = false
    @State private var note = ""
    /// The note as last saved: typing is saved a moment after it stops.
    @State private var savedNote = ""

    var body: some View {
        let assessment = card.assessment
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: card.row.name).scaledFont(.headline).lineLimit(2)
                    SkillVerdictBadge(verdict: assessment.verdict)
                    SkillStarButton(id: card.row.id, isFavorite: card.row.isFavorite)
                    Spacer(minLength: 0)
                    Text("Риск \(assessment.riskScore) из 100").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                }
                if !card.row.description.isEmpty {
                    Text(verbatim: skills.shown(card.row.description)).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
                    SkillTranslateBar(texts: [card.row.description])
                }
                SkillOriginLine(row: card.row)
                if let about = Self.about(card.row) {
                    HStack(spacing: 6) {
                        Text(verbatim: about).scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                        SkillTrustButton(row: card.row)
                    }
                } else if SkillCatalog.authorToTrust(card.row) != nil {
                    SkillTrustButton(row: card.row)
                }
                if card.isMissing {
                    Text("Папки нет или её не удаётся прочитать.").scaledFont(.caption).foregroundStyle(.failure)
                } else if card.isChanged {
                    Text("Папка изменилась после проверки. Вердикт относится к прежней версии.").scaledFont(.caption).foregroundStyle(.attention)
                }
            }
            SkillBlockBanner(card: card)
            why(assessment)
            SkillAIReviewBox(card: card)
            noteEditor
            SkillSetsRow(card: card)
            capabilities(assessment)
            if !assessment.advice.isEmpty { advice(assessment) }
            SkillManageBox(card: card)
            SkillReportBox(card: card)
            findings
            files
            if let preview {
                let document = preview.path == "SKILL.md" ? preview.lines.joined(separator: "\n") : ""
                if !document.isEmpty { SkillDocumentTranslateBar(text: document) }
                if !document.isEmpty, !skills.showsOriginals, let translation = skills.translated[SkillAsk.documentPart(document)] {
                    SkillTranslatedDocumentView(text: translation, isPart: document.count > SkillAsk.documentChars)
                } else {
                    SkillPreviewView(preview: preview, focusLine: focusLine)
                }
            }
        }
        .task(id: card.row.id) {
            note = card.row.note
            savedNote = card.row.note
            preview = nil
            if card.files.contains(where: { $0.path == "SKILL.md" && $0.isReadable }) { preview = await skills.preview(card.row.id, file: "SKILL.md") }
        }
    }

    /// Who made it and under which license, when the skill says.
    static func about(_ row: SkillCatalog.Row) -> String? {
        let parts = [row.author.map { String(localized: "Автор: \($0)") }, row.license.map { String(localized: "Лицензия: \($0)") }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var noteEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            section("Заметка")
            TextField("Только для вас: зачем скилл, что проверили…", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .scaledFont(.caption)
                .onSubmit { saveNote() }
        }
        .task(id: note) {
            guard note != savedNote else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            saveNote()
        }
        .onDisappear { saveNote() }
    }

    private func saveNote() {
        guard note != savedNote else { return }
        savedNote = note
        let (id, text) = (card.row.id, note)
        Task { await skills.setNote(id, text) }
    }

    private func section(_ title: LocalizedStringKey) -> some View {
        Text(title).panelCaption()
    }

    /// «Почему такая оценка»: the verdict in a sentence, the findings that decided it, the rest counted.
    private func why(_ assessment: SkillAssessment) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(Self.headline(assessment)).scaledFont(.callout, weight: .medium)
            if assessment.official {
                Label("Официальный скилл разработчика агента: без AI-проверки оценка не выше «Проверить». Находки ниже — то, что он делает.", systemImage: "checkmark.seal.fill")
                    .scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(assessment.reasons.enumerated()), id: \.offset) { _, reason in
                Button { Task { await show(reason.finding.file, line: reason.finding.line) } } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Circle().fill(reason.finding.severity.color).frame(width: 6, height: 6)
                            Text(SkillRuleText.title(reason.finding.rule)).scaledFont(.caption, weight: .semibold)
                            if reason.alsoFound > 0 { Text("и ещё \(reason.alsoFound)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color) }
                        }
                        Text(SkillRuleText.why(reason.finding.rule)).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
                        if !reason.finding.file.isEmpty {
                            Text(verbatim: Self.place(reason.finding)).scaledFont(.caption2).monospaced().foregroundStyle(Design.Base.secondary.color)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if assessment.otherFindings > 0 {
                Text("Ещё находок: \(assessment.otherFindings) — ниже").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(assessment.verdict.color.opacity(0.1)))
    }

    static func headline(_ assessment: SkillAssessment) -> String {
        switch assessment.verdict {
        case .safe: String(localized: "Безопасно: только инструкции, ничего не найдено.")
        case .review: String(localized: "Проверить, потому что:")
        case .dangerous: String(localized: "Опасно, потому что:")
        }
    }

    static func place(_ finding: SkillFinding) -> String {
        finding.line > 0 ? String(localized: "\(finding.file), строка \(finding.line)") : finding.file
    }

    /// What the skill can do, as icons: a quiet one for present, a coloured one for risky.
    private func capabilities(_ assessment: SkillAssessment) -> some View {
        let present = SkillAssessment.Capability.allCases.filter { assessment.level($0) != .none }
        return VStack(alignment: .leading, spacing: 4) {
            section("Что может скилл")
            if present.isEmpty {
                Text("Только читает инструкции: ни сети, ни команд, ни настроек.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
            } else {
                FlowRow(spacing: 6) {
                    ForEach(present, id: \.self) { capability in
                        let risky = assessment.level(capability) == .risky
                        Label(capability.title, systemImage: capability.symbol)
                            .scaledFont(.caption2, weight: risky ? .semibold : .regular)
                            .foregroundStyle(risky ? Color.failure : Design.Base.secondary.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill((risky ? Color.failure : Color.primary).opacity(0.08)))
                    }
                }
            }
        }
    }

    private func advice(_ assessment: SkillAssessment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            section("Что сделало бы безопаснее")
            ForEach(assessment.advice, id: \.self) { item in
                Text(verbatim: "• " + item.text).scaledFont(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func scope(_ scope: String) -> String {
        switch scope {
        case "plugin": String(localized: "плагин")
        case "extension": String(localized: "расширение")
        case "synced": String(localized: "из аккаунта Claude")
        default: String(localized: "для вас")
        }
    }

    @ViewBuilder
    private var findings: some View {
        let worth = card.report.findings.filter { $0.severity >= .low }
        if !worth.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    showsAllFindings.toggle()
                } label: {
                    HStack(spacing: 4) {
                        section("Все находки")
                        Text(verbatim: "\(worth.count)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                        Image(systemName: showsAllFindings ? "chevron.up" : "chevron.down").scaledFont(.caption2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showsAllFindings {
                    ForEach(Array(worth.enumerated()), id: \.offset) { _, finding in
                        Button { Task { await show(finding.file, line: finding.line) } } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(finding.severity.title).scaledFont(.caption2, weight: .semibold).foregroundStyle(finding.severity.color)
                                    Text(SkillRuleText.title(finding.rule)).scaledFont(.caption, weight: .medium)
                                }
                                if !finding.file.isEmpty { Text(verbatim: Self.place(finding)).scaledFont(.caption2).monospaced().foregroundStyle(Design.Base.secondary.color) }
                                Text(verbatim: finding.excerpt)
                                    .scaledFont(.caption2)
                                    .monospaced()
                                    .lineLimit(3)
                                    .padding(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var files: some View {
        if !card.files.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                section("Файлы")
                ForEach(card.files) { file in
                    Button { Task { await show(file.path, line: 0) } } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: file.path).scaledFont(.caption).monospaced().lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            if file.findings > 0 {
                                Text(verbatim: "\(file.findings)").scaledFont(.caption2, weight: .semibold).foregroundStyle(.attention)
                            }
                            Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)).scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                        }
                        .foregroundStyle(preview?.path == file.path ? Color.accentColor : Color.primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!file.isReadable)
                }
            }
        }
    }

    private func show(_ file: String, line: Int) async {
        guard card.files.contains(where: { $0.path == file && $0.isReadable }) else { return }
        if preview?.path != file { preview = await skills.preview(card.row.id, file: file) }
        focusLine = line > 0 ? line : nil
    }
}

/// A file's text with line numbers, the lines the scanner pointed at marked by the finding's colour.
private struct SkillPreviewView: View {
    let preview: SkillCatalog.Preview
    var focusLine: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: preview.path)
                .scaledFont(.caption, weight: .semibold)
                .monospaced()
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.08))
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(preview.lines.enumerated()), id: \.offset) { index, line in
                        let mark = preview.marks[index + 1]
                        HStack(alignment: .top, spacing: 6) {
                            Text(verbatim: "\(index + 1)").foregroundStyle(Design.Base.secondary.color).frame(width: 28, alignment: .trailing)
                            Text(verbatim: line.isEmpty ? " " : line).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scaledFont(.caption2)
                        .monospaced()
                        .padding(.vertical, 1)
                        .background(mark.map { $0.severity.color.opacity(0.15) } ?? .clear)
                        .help(mark.map { SkillRuleText.title($0.rule) } ?? "")
                        .id(index + 1)
                    }
                }
                .textSelection(.enabled)
            }
            .frame(maxHeight: 260)
            .onAppear { if let focusLine { reader.scrollTo(focusLine, anchor: .center) } }
            .onChange(of: focusLine) { if let focusLine { withAnimation { reader.scrollTo(focusLine, anchor: .center) } } }
            }
            if preview.isCut {
                Text("Файл длиннее: показано только начало.").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).padding(4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
    }
}

/// Views in a row that wraps to the next line when the width runs out.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var (x, y, line) = (CGFloat(0), CGFloat(0), CGFloat(0))
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: proposal.width ?? x, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var (x, y, line) = (bounds.minX, bounds.minY, CGFloat(0))
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
