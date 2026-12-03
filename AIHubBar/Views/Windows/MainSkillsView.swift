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

    /// The row's tile: the source's colour and a glyph, a danger in red.
    static func tile(_ row: MainSkillRow) -> (symbol: String, top: Color, bottom: Color) {
        if row.chip == .dangerous {
            let red = Design.State.error.tint.color
            return ("exclamationmark.shield.fill", red.opacity(0.92), red)
        }
        let (symbol, color): (String, Color) = switch row.source {
        case .own: ("person.fill", Design.Base.action.color)
        case .account: ("cloud.fill", Design.computerToken(0).pair.color)
        case .project: ("folder.fill", Design.computerToken(1).pair.color)
        case .builtIn: ("shippingbox.fill", Color(white: 0.45))
        case .other: ("sparkles", Design.computerToken(2).pair.color)
        }
        return (symbol, color.opacity(0.9), color)
    }

    /// Tokens the never-called skills take from every session: what switching them off gives back.
    static func unusedTokens(unused: [SkillCatalog.Group], context: [SkillCatalog.ContextCost]) -> Int {
        let names = Set(unused.map(\.name))
        return context.filter { names.contains($0.name) }.reduce(0) { $0 + $1.tokens }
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

    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.panelTextScale) private var scale

    private func matches(_ texts: String?...) -> Bool {
        SearchWords.matches(search, in: texts)
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти скилл…", text: $search, focus: $searchFocused) {
                if catalog == nil {
                    ChoiceBar(selection: $tab, items: MainSkillsTab.allCases.map { ChoiceBar.Item(id: $0, title: $0.title) })
                }
                BarStat(title: "Установлено", value: skills.isRefreshing ? "…" : "\(skills.summary.total)")
                PrimaryBarButton(title: "Создать скилл", keys: ["⌘", "N"]) {
                    skills.opensCreate = true
                    catalog = .skills(nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                .padding(.leading, 4)
            }
            Group {
                if catalog != nil {
                    ScrollView {
                        SkillsSectionView(section: $catalog)
                            .frame(maxWidth: 760, alignment: .leading)
                            .card()
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    switch tab {
                    case .installed: installed
                    case .order: scrolled(orderTab(.withoutOverlaps))
                    case .similar: scrolled(orderTab(.overlaps))
                    case .project: scrolled(projectTab)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if catalog == nil {
                ActionBar(note: message ?? String(localized: "Скиллы Claude Code, Codex, Cursor и Gemini CLI в одном списке, с проверкой"), actions: barActions)
            }
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sectionBackground()
        .task(id: "\(skills.lastUpdated?.timeIntervalSince1970 ?? 0)-\(skills.marksVersion)") {
            used = await skills.used(since: .now.addingTimeInterval(-7 * 86400))
            order = await skills.order()
        }
        .task { projects = await SkillsSectionView.projectFolders(in: settings.projectsDirectory) }
        .onAppear { skills.refreshIfStale() }
    }

    private func scrolled(_ content: some View) -> some View {
        ScrollView {
            content.padding(16).frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var barActions: [BarAction] {
        var list: [BarAction] = []
        let groups = order.unused.filter { $0.copies.contains { $0.scope == "user" } }
        let own = groups.flatMap { $0.copies.filter { $0.scope == "user" } }
        if tab == .installed, !own.isEmpty {
            list.append(BarAction(id: "off", title: String(localized: "Выключить невызываемые: \(groups.count)"), isDestructive: true) {
                Task { await switchOff(own) }
            })
        }
        list.append(BarAction(id: "catalog", title: String(localized: "Найти в каталоге"), keys: ["⌘", "F"],
                              shortcut: KeyboardShortcut("f", modifiers: .command), isMain: true) { catalog = .skills(nil) })
        return list
    }

    // MARK: Установлены

    private var installed: some View {
        let rows = MainSkills.rows(used: used, context: order.context, conflicts: order.conflicts, updates: skills.summary.updates)
            .filter { matches($0.name, $0.description) }
        let unused = order.unused.filter { matches($0.name) }
        return HStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    attention
                    ListSectionTitle(title: String(localized: "Используются за 7 дней · \(rows.count)"))
                    if rows.isEmpty {
                        Text("За неделю агенты не запускали скиллы.").scaledFont(.callout).foregroundStyle(Design.Base.secondary.color)
                            .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                    ForEach(rows) { usedRow($0) }
                    ListSectionTitle(title: String(localized: "Не вызывались 30 дней · \(unused.count)"))
                    if unused.isEmpty {
                        Text("Таких нет: все включённые скиллы в деле.").scaledFont(.callout).foregroundStyle(Design.Base.secondary.color)
                            .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                    ForEach(unused) { unusedRow($0) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity)
            Rectangle().fill(Design.Base.separator.color).frame(width: 1)
            ScrollView {
                contextCard
                    .padding(.horizontal, 24)
                    .padding(.vertical, 22)
            }
            .sidePaneFrame()
            .background(Design.Base.text.color.opacity(0.015))
        }
        .sidePaneRow()
    }

    /// «Требует внимания» on top of the list: dangerous, blocked, name conflicts, changes outside the catalog, updates.
    @ViewBuilder private var attention: some View {
        let summary = skills.summary
        let all: [(count: Int, title: String, state: Design.State, action: () -> Void)] = [
            (summary.dangerous.count, String(localized: "Опасные: \(summary.dangerous.count)"), .error, { catalog = .skills(nil) }),
            (summary.blocked.count, String(localized: "В чёрном списке: \(summary.blocked.count)"), .error, { catalog = .skills(nil) }),
            (summary.conflicts, String(localized: "Конфликт имён: \(summary.conflicts)"), .waiting, { tab = .order }),
            (summary.unseenChanges, String(localized: "Изменены вне каталога: \(summary.unseenChanges)"), .waiting, {
                skills.opensChanges = true
                catalog = .skills(nil)
            }),
            (summary.updates.count, String(localized: "Обновления: \(summary.updates.count)"), .running, { catalog = .skills(nil) }),
        ]
        let items = all.filter { $0.count > 0 }
        if !items.isEmpty {
            ListSectionTitle(title: String(localized: "Требует внимания"))
            ForEach(items, id: \.title) { item in
                ListRowFrame(isSelected: false) {
                    GlassTile.state(item.state)
                    Text(verbatim: item.title).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").scaledFont(size: 11, weight: .semibold).foregroundStyle(Design.Base.secondary.color)
                        .accessibilityHidden(true)
                }
                .onTapGesture(perform: item.action)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { item.action() }
            }
        }
    }

    @ViewBuilder private func usedRow(_ row: MainSkillRow) -> some View {
        let line = ListRowFrame(isSelected: false) {
            let tile = MainSkills.tile(row)
            GlassTile(symbol: tile.symbol, top: tile.top, bottom: tile.bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: detail(row)).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("запусков: \(row.uses)").scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).monospacedDigit().fixedSize()
            if let chip = row.chip { chipView(chip) }
        }
        if let id = row.skillID {
            line.onTapGesture { catalog = .skills(id) }
                .help(String(localized: "Открыть скилл"))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { catalog = .skills(id) }
        } else {
            // Built into Claude Code: no folder, no card to open.
            line
        }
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
        return ListRowFrame(isSelected: false) {
            GlassTile(symbol: "moon.zzz", top: Color(white: 0.5).opacity(0.5), bottom: Color(white: 0.35).opacity(0.6))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: group.name).fontWeight(.semibold).foregroundStyle(Design.Base.text.color.opacity(0.8)).lineLimit(1)
                Text(verbatim: Set(group.copies.flatMap(\.agents)).sorted { $0.rawValue < $1.rawValue }.map(\.title).joined(separator: ", "))
                    .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !own.isEmpty {
                Button("Выключить") { Task { await switchOff(own) } }.controlSize(.small)
            }
            if let first = group.copies.first {
                Button { catalog = .skills(first.skillID) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Открыть скилл"))
                    .accessibilityLabel(String(localized: "Открыть скилл"))
            }
        }
    }

    private func switchOff(_ copies: [SkillCatalog.Copy]) async {
        var done = 0
        for copy in copies {
            if case .success = await skills.setEnabled(copy.installPath, false) { done += 1 }
        }
        message = String(localized: "Выключено: \(done). Вернуть можно в карточке или в журнале.")
    }

    // MARK: The right side: what the switched-on skills cost every session

    private static let shareColors = [Design.Base.action, Design.computerToken(0).pair, Design.computerToken(1).pair]

    @ViewBuilder private var tabLinks: some View {
        Button("Похожие…") { tab = .similar }.fixedSize()
        Button("Порядок…") { tab = .order }.fixedSize()
        Button("Для проекта…") { tab = .project }.fixedSize()
    }

    private var contextCard: some View {
        let total = order.context.reduce(0) { $0 + $1.tokens }
        let shares = MainSkills.shares(order.context)
        let canSwitchOff = order.unused.filter { $0.copies.contains { $0.scope == "user" } }
        let unusedTokens = MainSkills.unusedTokens(unused: canSwitchOff, context: order.context)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Контекст каждой сессии").sectionCaption()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "≈\(total)").scaledFont(size: 30, weight: .semibold).monospacedDigit()
                Text("токенов").scaledFont(.callout).foregroundStyle(Design.Base.secondary.color)
            }
            Text("Столько занимают названия и описания включённых скиллов в начале каждой сессии Claude Code.")
                .scaledFont(.callout).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            if total > 0 {
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                            Rectangle()
                                .fill(color(share.name, index))
                                .frame(width: max(2, proxy.size.width * CGFloat(share.tokens) / CGFloat(total) - 2))
                        }
                    }
                }
                .frame(height: 8 * scale)
                .clipShape(Capsule())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(shares.enumerated()), id: \.offset) { index, share in
                        HStack(spacing: 8) {
                            Circle().fill(color(share.name, index)).frame(width: 8 * scale, height: 8 * scale).accessibilityHidden(true)
                            Text(verbatim: share.name ?? String(localized: "остальные")).scaledFont(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(verbatim: "≈\(share.tokens)").scaledFont(.callout).foregroundStyle(Design.Base.secondary.color).monospacedDigit()
                        }
                    }
                }
            }
            if unusedTokens > 0 {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lightbulb").foregroundStyle(Design.State.waiting.tint.color).accessibilityHidden(true)
                    Text("Выключив невызываемые (\(canSwitchOff.count)), вы вернёте ≈\(unusedTokens) токенов в каждую сессию.")
                        .scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Design.Radius.medium).fill(Design.State.waiting.chip.color))
            }
            // One line while the pane has room, else one under another: never a word broken over lines.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { tabLinks }
                VStack(alignment: .leading, spacing: 6) { tabLinks }
            }
            .buttonStyle(.link)
            .scaledFont(.callout)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(_ name: String?, _ index: Int) -> Color {
        name == nil ? Design.Base.secondary.color.opacity(0.5) : Self.shareColors[index % Self.shareColors.count].color
    }

    // MARK: Порядок, Похожие

    private func orderTab(_ parts: SkillOrderView.Parts) -> some View {
        SkillOrderView(openSkill: { catalog = .skills($0) }, showSet: { _ in catalog = .skills(nil) }, parts: parts, filter: search)
            .frame(maxWidth: 720, alignment: .leading)
            .card()
    }

    // MARK: Для проекта

    private var projectTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Скиллы для проекта").scaledFont(.headline)
                Text("Ваша модель подберёт скиллы из каталога под то, из чего сделан проект. В неё уходят только названия: языки, инструменты и пакеты проекта — без содержимого файлов.")
                    .scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            if projects.isEmpty {
                Divider()
                Text("В папке проектов пусто: её можно выбрать в Настройках → «Профили».")
                    .scaledFont(.callout).foregroundStyle(Design.Base.secondary.color).padding(14)
            }
            ForEach(projects.filter { matches($0.name, PathText.tilde($0.path)) }, id: \.path) { project in
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "folder").foregroundStyle(Design.Base.secondary.color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: project.name).scaledFont(.body, weight: .semibold).lineLimit(1)
                        Text(verbatim: PathText.tilde(project.path)).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).lineLimit(1).truncationMode(.middle)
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
