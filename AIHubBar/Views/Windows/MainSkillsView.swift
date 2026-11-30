import SwiftUI

// «Скиллы» in the main window, by the mock-up agreed 2026-11-30: «Установлены» — what the agents used this week and
// what nobody used for 30 days, what the switched-on skills cost every session and what needs attention — then
// «Порядок», «Похожие» and «Для проекта». The catalog, a skill's card and «Создать» are the panel's own views,
// shown here in place of the tabs. Everything a skill says about itself is shown as plain text.

/// A tab of «Скиллы».
enum MainSkillsTab: String, CaseIterable, Identifiable {
    case installed, order, similar, project

    var id: String { rawValue }

    var title: String {
        switch self {
        case .installed: String(localized: "Установлены")
        case .order: String(localized: "Порядок")
        case .similar: String(localized: "Похожие")
        case .project: String(localized: "Для проекта")
        }
    }
}

/// One row of «Используются за 7 дней».
struct MainSkillRow: Identifiable, Equatable {
    enum Chip: Equatable {
        case dangerous, update, conflict, builtIn
        case tokens(Int)
    }

    enum Source: Equatable {
        case own, account, project, builtIn, other
    }

    let name: String
    let description: String
    let source: Source
    let uses: Int
    let skillID: Int?
    let chip: Chip?

    var id: String { name }
}

/// What «Установлены» shows, from the catalog's data. Kept apart from the view for the tests.
enum MainSkills {
    static func rows(used: [SkillCatalog.Used], context: [SkillCatalog.ContextCost], conflicts: [SkillCatalog.Group],
                     updates: [SkillCatalog.Update]) -> [MainSkillRow] {
        let costs = Dictionary(context.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let conflicted = Set(conflicts.map(\.name))
        let updated = Set(updates.map(\.name))
        return used.map { used in
            let cost = costs[used.name]
            let chip: MainSkillRow.Chip? =
                if used.verdict == .dangerous { .dangerous }
                else if updated.contains(used.name) { .update }
                else if conflicted.contains(used.name) { .conflict }
                else if used.isBuiltIn { .builtIn }
                else if let cost { .tokens(cost.tokens) }
                else { nil }
            return MainSkillRow(name: used.name, description: cost?.description ?? "", source: source(used, cost: cost),
                                uses: used.count, skillID: used.skillID, chip: chip)
        }
    }

    private static func source(_ used: SkillCatalog.Used, cost: SkillCatalog.ContextCost?) -> MainSkillRow.Source {
        if used.isBuiltIn { return .builtIn }
        guard let cost else { return used.skillID == nil ? .other : .project }
        if cost.fromAccount { return .account }
        return cost.copies.contains { $0.scope == "user" } ? .own : .other
    }

    /// The bar under «Контекст каждой сессии»: the `top` dearest skills, then the rest together.
    static func shares(_ context: [SkillCatalog.ContextCost], top: Int = 3) -> [(name: String?, tokens: Int)] {
        let first = context.prefix(top).map { (name: Optional($0.name), tokens: $0.tokens) }
        let rest = context.dropFirst(top).reduce(0) { $0 + $1.tokens }
        return rest > 0 ? first + [(name: nil, tokens: rest)] : first
    }
}

struct MainSkillsView: View {
    @Environment(SkillStore.self) private var skills
    @Environment(AppSettings.self) private var settings
    @AppStorage("mainSkillsTab") private var tab: MainSkillsTab = .installed
    /// The panel's catalog shown in place of the tabs: a skill's card, the list, «Создать» or a project's picks.
    @State private var catalog: PanelSection?
    @State private var used: [SkillCatalog.Used] = []
    @State private var order = SkillStore.Order()
    @State private var projects: [ProjectRef] = []
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                Group {
                    if catalog != nil {
                        SkillsSectionView(section: $catalog)
                            .frame(maxWidth: 720, alignment: .leading)
                            .card()
                    } else {
                        switch tab {
                        case .installed: installed
                        case .order: orderTab(.withoutOverlaps)
                        case .similar: orderTab(.overlaps)
                        case .project: projectTab
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(16)
            }
        }
        .background(Design.Base.background.color)
        .task(id: "\(skills.lastUpdated?.timeIntervalSince1970 ?? 0)-\(skills.marksVersion)") {
            used = await skills.used(since: .now.addingTimeInterval(-7 * 86400))
            order = await skills.order()
        }
        .task { projects = await SkillsSectionView.projectFolders(in: settings.projectsDirectory) }
        .onAppear { skills.refreshIfStale() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Скиллы").scaledFont(.title2, weight: .semibold)
                    Text(subtitle).scaledFont(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Найти в каталоге…") { catalog = .skills(nil) }
                Button("Создать скилл…") {
                    skills.opensCreate = true
                    catalog = .skills(nil)
                }
                .buttonStyle(.borderedProminent)
            }
            if catalog == nil {
                Picker("Вид", selection: $tab) {
                    ForEach(MainSkillsTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var subtitle: String {
        if skills.isRefreshing { return String(localized: "Проверяю папки скиллов…") }
        return String(localized: "Установлено: \(skills.summary.total)")
    }

    // MARK: Установлены

    private var installed: some View {
        let rows = MainSkills.rows(used: used, context: order.context, conflicts: order.conflicts, updates: skills.summary.updates)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                // The descriptions are long: without an ideal width the list never fits beside the side column.
                list(rows).frame(minWidth: 0, idealWidth: 420, maxWidth: .infinity)
                side.frame(width: 300)
            }
            VStack(alignment: .leading, spacing: 16) {
                list(rows)
                side
            }
        }
    }

    private func list(_ rows: [MainSkillRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            listTitle(String(localized: "Используются за 7 дней · \(rows.count)"))
            if rows.isEmpty {
                Text("За неделю агенты не запускали скиллы.").scaledFont(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            ForEach(rows) { row in
                Divider()
                usedRow(row)
            }
            Divider()
            listTitle(String(localized: "Не вызывались 30 дней · \(order.unused.count)"))
            if order.unused.isEmpty {
                Text("Таких нет: все включённые скиллы в деле.").scaledFont(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            ForEach(order.unused) { group in
                Divider()
                unusedRow(group)
            }
            if let message {
                Divider()
                Text(verbatim: message).scaledFont(.caption).foregroundStyle(.secondary).padding(14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 0)
    }

    private func listTitle(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(.caption, weight: .semibold).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
    }

    @ViewBuilder private func usedRow(_ row: MainSkillRow) -> some View {
        if let id = row.skillID {
            Button { catalog = .skills(id) } label: { usedLine(row) }
                .buttonStyle(.plain)
                .help(String(localized: "Открыть скилл"))
        } else {
            // Built into Claude Code: no folder, no card to open.
            usedLine(row)
        }
    }

    private func usedLine(_ row: MainSkillRow) -> some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.name).scaledFont(.body, weight: .semibold).lineLimit(1)
                    Text(verbatim: detail(row)).scaledFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("запусков: \(row.uses)").scaledFont(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let chip = row.chip { chipView(chip) }
                if row.skillID != nil {
                    Image(systemName: "chevron.right").scaledFont(.caption, weight: .semibold).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
    }

    private func detail(_ row: MainSkillRow) -> String {
        let source = switch row.source {
        case .own: String(localized: "ваш")
        case .account: String(localized: "из аккаунта Claude")
        case .project: String(localized: "в проекте")
        case .builtIn: String(localized: "встроен в Claude Code")
        case .other: ""
        }
        let text = row.description.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return [text, source].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func chipView(_ chip: MainSkillRow.Chip) -> some View {
        let (text, state): (String, Design.State?) = switch chip {
        case .dangerous: (SkillVerdict.dangerous.title, .error)
        case .update: (String(localized: "есть обновление"), .running)
        case .conflict: (String(localized: "конфликт имён"), .waiting)
        case .builtIn: (String(localized: "встроен"), nil)
        case .tokens(let tokens): (String(localized: "≈\(tokens) токенов"), nil)
        }
        return Text(verbatim: text)
            .scaledFont(.caption2, weight: .semibold)
            .foregroundStyle(state?.chipText.color ?? Design.Base.secondary.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(state?.chip.color ?? Design.Base.separator.color.opacity(0.45)))
            .fixedSize()
    }

    private func unusedRow(_ group: SkillCatalog.Group) -> some View {
        let own = group.copies.filter { $0.scope == "user" }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: group.name).scaledFont(.body, weight: .semibold).lineLimit(1)
                Text(verbatim: Set(group.copies.flatMap(\.agents)).sorted { $0.rawValue < $1.rawValue }.map(\.title).joined(separator: ", "))
                    .scaledFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if !own.isEmpty {
                Button("Выключить") { Task { await switchOff(own) } }
            }
            if let first = group.copies.first {
                Button { catalog = .skills(first.skillID) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Открыть скилл"))
                    .accessibilityLabel(String(localized: "Открыть скилл"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func switchOff(_ copies: [SkillCatalog.Copy]) async {
        var done = 0
        for copy in copies {
            if case .success = await skills.setEnabled(copy.installPath, false) { done += 1 }
        }
        message = String(localized: "Выключено: \(done). Вернуть можно в карточке или в журнале.")
    }

    // MARK: The side: context and attention

    private var side: some View {
        VStack(alignment: .leading, spacing: 16) {
            contextCard
            attentionCard
        }
    }

    private static let shareColors = [Design.Base.action, Design.computerToken(0).pair, Design.computerToken(1).pair]

    private var contextCard: some View {
        let total = order.context.reduce(0) { $0 + $1.tokens }
        let shares = MainSkills.shares(order.context)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Контекст каждой сессии").scaledFont(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "≈\(total)").scaledFont(size: 26, weight: .semibold).monospacedDigit()
                Text("токенов").scaledFont(.callout).foregroundStyle(.secondary)
            }
            Text("Столько занимают названия и описания включённых скиллов в начале каждой сессии Claude Code.")
                .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if total > 0 {
                GeometryReader { proxy in
                    HStack(spacing: 1) {
                        ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                            Rectangle()
                                .fill(share.name == nil ? Design.Base.secondary.color.opacity(0.5) : Self.shareColors[index % Self.shareColors.count].color)
                                .frame(width: max(2, proxy.size.width * CGFloat(share.tokens) / CGFloat(total) - 1))
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(Capsule())
                .accessibilityHidden(true)
                ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(share.name == nil ? Design.Base.secondary.color.opacity(0.5) : Self.shareColors[index % Self.shareColors.count].color)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(verbatim: share.name ?? String(localized: "остальные"))
                            .scaledFont(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(verbatim: "≈\(share.tokens)").scaledFont(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Button("Что выключить…") { tab = .order }
                    .buttonStyle(.link)
                    .scaledFont(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var attentionCard: some View {
        let summary = skills.summary
        let all: [(count: Int, title: String, action: () -> Void)] = [
            (summary.dangerous.count, String(localized: "Опасные: \(summary.dangerous.count)"), { catalog = .skills(nil) }),
            (summary.blocked.count, String(localized: "В чёрном списке: \(summary.blocked.count)"), { catalog = .skills(nil) }),
            (summary.conflicts, String(localized: "Конфликт имён: \(summary.conflicts)"), { tab = .order }),
            (summary.unseenChanges, String(localized: "Изменены вне каталога: \(summary.unseenChanges)"), {
                skills.opensChanges = true
                catalog = .skills(nil)
            }),
            (summary.updates.count, String(localized: "Обновления: \(summary.updates.count)"), { catalog = .skills(nil) }),
        ]
        let items = all.filter { $0.count > 0 }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Требует внимания").scaledFont(.headline)
            if items.isEmpty {
                Text("Всё в порядке.").scaledFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(items, id: \.title) { item in
                Button(item.title, action: item.action)
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Порядок, Похожие

    private func orderTab(_ parts: SkillOrderView.Parts) -> some View {
        SkillOrderView(openSkill: { catalog = .skills($0) }, showSet: { _ in catalog = .skills(nil) }, parts: parts)
            .frame(maxWidth: 720, alignment: .leading)
            .card()
    }

    // MARK: Для проекта

    private var projectTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Скиллы для проекта").scaledFont(.headline)
                Text("Ваша модель подберёт скиллы из каталога под то, из чего сделан проект. В неё уходят только названия: языки, инструменты и пакеты проекта — без содержимого файлов.")
                    .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            if projects.isEmpty {
                Divider()
                Text("В папке проектов пусто: её можно выбрать в Настройках → «Профили».")
                    .scaledFont(.callout).foregroundStyle(.secondary).padding(14)
            }
            ForEach(projects, id: \.path) { project in
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: project.name).scaledFont(.body, weight: .semibold).lineLimit(1)
                        Text(verbatim: PathText.tilde(project.path)).scaledFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button("Подобрать") {
                        skills.pendingProject = project
                        catalog = .skills(nil)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .card(padding: 0)
    }
}

private extension View {
    /// A card of the main window: the base card colour, a hairline, the large radius.
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
            .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
    }
}
