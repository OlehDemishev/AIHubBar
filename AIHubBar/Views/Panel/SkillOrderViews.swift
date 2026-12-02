import AppKit
import SwiftUI

// «Порядок» in the «Скиллы» section (SkillHousekeeping): names an agent could mix up, the same skill copied into
// several folders, skills nobody used, and named sets.

struct SkillOrderView: View {
    enum Parts { case all, withoutOverlaps, overlaps }

    @Environment(SkillStore.self) private var skills
    /// Opens a skill's card.
    var openSkill: (Int) -> Void
    /// Shows the list narrowed to a set.
    var showSet: (String) -> Void
    /// The main window shows «Похожие» on a tab of its own.
    var parts: Parts = .all
    /// The main window's search: only the skills whose names have every word. The actions still see them all.
    var filter = ""
    @State private var order = SkillStore.Order()
    @State private var confirmsAllUnused = false
    @State private var showsAllContext = false
    @State private var modelAvailable: String?
    @State private var overlapFailure: String?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if parts != .overlaps {
                section("Конфликты имён", hint: "Разные скиллы под одним именем включены для одного агента: он может взять любой из них.", groups: order.conflicts.filter { matches($0.name) }, empty: "Конфликтов нет.") { group in
                    groupView(group, showsVersions: true)
                }
                section("Копии", hint: "Один и тот же скилл лежит в нескольких папках: каждую копию придётся обновлять отдельно.", groups: order.duplicates.filter { matches($0.name) }, empty: "Копий нет.") { group in
                    groupView(group, showsVersions: false)
                }
                contextSection
            }
            if parts != .withoutOverlaps { overlapSection }
            if parts != .overlaps {
                unusedSection
                setsSection
            }
            if let message { Text(verbatim: message).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
        }
        .task(id: "\(skills.lastUpdated?.timeIntervalSince1970 ?? 0)-\(skills.marksVersion)") { order = await skills.order() }
        .task { modelAvailable = await SkillReviewer.available() }
    }

    private func matches(_ name: String) -> Bool {
        let words = filter.lowercased().split(separator: " ")
        return words.allSatisfy { name.lowercased().contains($0) }
    }

    private func title(_ text: LocalizedStringKey, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(text).panelCaption()
            if count > 0 { Text(verbatim: "\(count)").scaledFont(.caption2, weight: .semibold).foregroundStyle(Design.Base.secondary.color) }
        }
    }

    private func section(_ name: LocalizedStringKey, hint: LocalizedStringKey, groups: [SkillCatalog.Group], empty: LocalizedStringKey,
                         @ViewBuilder row: @escaping (SkillCatalog.Group) -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            title(name, count: groups.count)
            Text(hint).scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            if groups.isEmpty { Text(empty).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
            ForEach(groups) { row($0) }
        }
    }

    private func groupView(_ group: SkillCatalog.Group, showsVersions: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: group.name).scaledFont(.callout, weight: .medium)
                if showsVersions { Text("версий: \(group.versions)").scaledFont(.caption2).foregroundStyle(.attention) }
            }
            ForEach(group.copies) { copy in copyRow(copy) }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func copyRow(_ copy: SkillCatalog.Copy) -> some View {
        HStack(spacing: 6) {
            SkillVerdictBadge(verdict: copy.verdict)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: copy.agents.map(\.title).joined(separator: ", ")).scaledFont(.caption)
                Text(verbatim: PathText.tilde(copy.installPath)).scaledFont(.caption2).monospaced().foregroundStyle(Design.Base.secondary.color).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if !copy.isEnabled { Text("выключен").scaledFont(.caption2).foregroundStyle(.attention) }
            if copy.scope == "user", copy.isEnabled {
                Button("Выключить") { Task { await switchOff([copy]) } }.controlSize(.small).scaledFont(.caption)
            }
            Button { openSkill(copy.skillID) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .help(String(localized: "Открыть скилл"))
                .accessibilityLabel(String(localized: "Открыть скилл"))
        }
    }

    private var contextSection: some View {
        let total = order.context.reduce(0) { $0 + $1.tokens }
        let context = order.context.filter { matches($0.name) }
        let shown = showsAllContext || !filter.isEmpty ? context : Array(context.prefix(Self.contextRows))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                title("Контекст в каждой сессии", count: 0)
                Spacer(minLength: 4)
                if total > 0 { Text("токенов: ≈\(total)").scaledFont(.caption, weight: .semibold).foregroundStyle(Design.Base.secondary.color) }
            }
            Text("Claude Code кладёт в начало каждой сессии название и описание каждого включённого скилла, даже когда он не нужен. Длинное описание редко нужного скилла тратит контекст впустую: такой можно выключить или укоротить. Скиллы одного проекта здесь не считаются.")
                .scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            if order.context.isEmpty { Text("Включённых скиллов нет.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
            ForEach(shown) { contextRow($0, total: total) }
            if filter.isEmpty, order.context.count > Self.contextRows {
                Button(showsAllContext ? String(localized: "Свернуть") : String(localized: "Показать все: \(order.context.count)")) { showsAllContext.toggle() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.accentColor)
                    .scaledFont(.caption)
            }
        }
    }

    private static let contextRows = 6

    /// The groups found for the skills switched on now; nil when never asked or the set changed since.
    private var overlapGroups: [SkillAsk.OverlapGroup]? {
        guard let found = skills.overlaps, found.key == SkillAsk.overlapKey(order.context) else { return nil }
        return found.groups
    }

    private var overlapSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                title("Похожие скиллы", count: overlapGroups?.count ?? 0)
                Spacer(minLength: 4)
                if skills.findingOverlaps {
                    ProgressView().controlSize(.small)
                } else if order.context.count >= 2 {
                    Button {
                        Task { await findOverlaps() }
                    } label: {
                        Label(overlapGroups == nil ? String(localized: "Найти с AI") : String(localized: "Найти заново"), systemImage: "sparkles")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .scaledFont(.caption)
                    .disabled(modelAvailable == nil)
                    .help(modelAvailable == nil
                          ? String(localized: "Нужен Claude Code на этом Mac или ключ Anthropic в Настройках → «Сервисы AI».")
                          : String(localized: "Названия и описания включённых скиллов уйдут в вашу модель: Claude Code по подписке или Anthropic API с вашим ключом."))
                }
            }
            Text("Скиллы, описания которых обещают одно и то же: агент может взять не тот или загрузить оба для одной задачи. Ищет ваша модель по названиям и описаниям.")
                .scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            if let overlapFailure { Text(verbatim: overlapFailure).scaledFont(.caption2).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true) }
            if let groups = overlapGroups {
                if groups.isEmpty { Text("Пересечений не нашлось.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
                ForEach(groups.filter { $0.skills.contains { matches($0.name) } }) { overlapView($0) }
                if !groups.isEmpty {
                    Text("Ответ модели: проверьте сами, прежде чем выключать.").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                }
            }
        }
    }

    private func overlapView(_ group: SkillAsk.OverlapGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: group.why).scaledFont(.caption).fixedSize(horizontal: false, vertical: true)
            if !group.advice.isEmpty {
                Label { Text(verbatim: group.advice) } icon: { Image(systemName: "lightbulb") }
                    .scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(group.skills) { cost in
                let own = cost.copies.filter { $0.scope == "user" }
                HStack(spacing: 6) {
                    Text(verbatim: cost.name).scaledFont(.callout, weight: .medium).lineLimit(1)
                    Text("токенов: ≈\(cost.tokens)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                    Spacer(minLength: 4)
                    if cost.fromAccount {
                        Text("из аккаунта Claude").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                    } else if !own.isEmpty {
                        Button("Выключить") { Task { await switchOff(own) } }.controlSize(.small).scaledFont(.caption)
                    }
                    Button { openSkill(cost.skillID) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless)
                        .help(String(localized: "Открыть скилл"))
                        .accessibilityLabel(String(localized: "Открыть скилл"))
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func findOverlaps() async {
        overlapFailure = nil
        if case .failure(let refusal) = await skills.findOverlaps(order.context), refusal != .state {
            overlapFailure = SkillAskText.failure(refusal)
        }
    }

    private func contextRow(_ cost: SkillCatalog.ContextCost, total: Int) -> some View {
        let own = cost.copies.filter { $0.scope == "user" }
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: cost.name).scaledFont(.callout, weight: .medium).lineLimit(1)
                    Text("токенов: ≈\(cost.tokens)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                }
                Group {
                    if let used = cost.lastUsed {
                        Text("запускался \(used, format: .relative(presentation: .named))")
                    } else {
                        Text("в журналах не запускался").foregroundStyle(.attention)
                    }
                }
                .scaledFont(.caption2)
                .foregroundStyle(Design.Base.secondary.color)
                // A bar against the dearest one, so the heavy ones stand out at a glance.
                GeometryReader { proxy in
                    let share = Double(cost.tokens) / Double(max(order.context.first?.tokens ?? 1, 1))
                    Capsule().fill(Color.primary.opacity(0.08))
                        .overlay(alignment: .leading) { Capsule().fill(Color.accentColor.opacity(0.6)).frame(width: proxy.size.width * share) }
                }
                .frame(height: 3)
            }
            Spacer(minLength: 4)
            if cost.fromAccount {
                Text("из аккаунта Claude").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                    .help(String(localized: "Скилл приходит из вашего аккаунта Claude: включается и выключается в настройках claude.ai, отсюда его не выключить."))
            } else if !own.isEmpty {
                Button("Выключить") { Task { await switchOff(own) } }.controlSize(.small).scaledFont(.caption)
            }
            Button { openSkill(cost.skillID) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .help(String(localized: "Открыть скилл"))
                .accessibilityLabel(String(localized: "Открыть скилл"))
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private var unusedSection: some View {
        let switchable = order.unused.flatMap(\.copies).filter { $0.scope == "user" }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                title("Не использовались 30 дней", count: order.unused.filter { matches($0.name) }.count)
                Spacer(minLength: 4)
                if !switchable.isEmpty {
                    if confirmsAllUnused {
                        Button("Выключить все: \(switchable.count)", role: .destructive) {
                            confirmsAllUnused = false
                            Task { await switchOff(switchable) }
                        }
                        Button("Отмена") { confirmsAllUnused = false }
                    } else {
                        Button("Выключить все…") { confirmsAllUnused = true }
                    }
                }
            }
            .controlSize(.small)
            .scaledFont(.caption)
            Text("По журналам Claude Code и Codex. Выключенный скилл переезжает в соседнюю папку «.disabled» и возвращается одним нажатием.")
                .scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            if order.unused.isEmpty { Text("Все включённые скиллы запускались.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
            ForEach(order.unused.filter { matches($0.name) }) { groupView($0, showsVersions: false) }
        }
    }

    private var setsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            title("Наборы", count: order.sets.count)
            Text("Набор собирает скиллы под одним именем: показать их вместе, включить или выключить разом. Добавить скилл в набор можно из его карточки.")
                .scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            if order.sets.isEmpty { Text("Наборов пока нет.").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
            ForEach(order.sets.keys.sorted { $0.lowercased() < $1.lowercased() }, id: \.self) { name in
                HStack(spacing: 6) {
                    Image(systemName: "square.stack")
                    Text(verbatim: name).scaledFont(.callout)
                    Text("скиллов: \(order.sets[name] ?? 0)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
                    Spacer(minLength: 4)
                    Button("Показать") { showSet(name) }
                    Menu {
                        Button("Включить все") { Task { await toggle(set: name, true) } }
                        Button("Выключить все") { Task { await toggle(set: name, false) } }
                        Divider()
                        Button("Удалить набор", role: .destructive) { Task { await skills.deleteSet(name) } }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .controlSize(.small)
                .scaledFont(.caption)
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

    private func toggle(set: String, _ on: Bool) async {
        switch await skills.setEnabled(set: set, on) {
        case .success(let moved): message = on ? String(localized: "Включено: \(moved).") : String(localized: "Выключено: \(moved). Вернуть можно в карточке или в журнале.")
        case .failure(let refusal): message = SkillRefusalText.text(refusal)
        }
    }
}

/// The sets a skill is in, on its card, and «В набор…».
struct SkillSetsRow: View {
    @Environment(SkillStore.self) private var skills
    let card: SkillCatalog.Card
    @State private var sets: [String] = []
    @State private var all: [String] = []
    @State private var newName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Наборы").panelCaption()
                FlowRow(spacing: 4) {
                    ForEach(sets, id: \.self) { name in
                        Button { Task { await skills.removeFromSet(name, skill: card.row.id) } } label: {
                            HStack(spacing: 3) {
                                Text(verbatim: name)
                                Image(systemName: "xmark").scaledFont(.caption2)
                            }
                            .scaledFont(.caption2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Убрать из набора"))
                    }
                }
                Spacer(minLength: 4)
                Menu {
                    ForEach(all.filter { !sets.contains($0) }, id: \.self) { name in
                        Button { Task { await skills.addToSet(name, skill: card.row.id) } } label: { Text(verbatim: name) }
                    }
                    if !all.filter({ !sets.contains($0) }).isEmpty { Divider() }
                    Button("Новый набор…") { newName = "" }
                } label: {
                    Label("В набор", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .scaledFont(.caption)
                .fixedSize()
            }
            if let name = newName {
                HStack(spacing: 6) {
                    TextField("Название набора", text: Binding(get: { name }, set: { newName = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(create)
                    Button("Добавить", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Отмена") { newName = nil }
                }
                .controlSize(.small)
                .scaledFont(.caption)
            }
        }
        .task(id: "\(card.row.id)-\(skills.marksVersion)") {
            sets = await skills.setsOf(card.row)
            all = await skills.order().sets.keys.sorted { $0.lowercased() < $1.lowercased() }
        }
    }

    private func create() {
        guard let name = newName?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        newName = nil
        Task { await skills.addToSet(name, skill: card.row.id) }
    }
}

/// «Экспорт с хешами» in Settings → Скиллы: a JSON file of every installed skill with its files' SHA-256, and a check
/// of what is installed now against such a file.
struct SkillsExportSection: View {
    @Environment(SkillStore.self) private var skills
    @State private var result: String?

    var body: some View {
        Section {
            Button("Экспортировать список с хешами…", systemImage: "square.and.arrow.up", action: exportList)
            Button("Сверить с экспортом…", systemImage: "checkmark.shield", action: compare)
            if let result { Text(verbatim: result).foregroundStyle(Design.Base.secondary.color).textSelection(.enabled) }
        } header: {
            Text("Экспорт с хешами")
        } footer: {
            Footnote(text: String(localized: "В файле — каждый установленный скилл: где он, для каких агентов, оценка и SHA-256 каждого файла. Пути в домашней папке записаны как «~», имени учётной записи там нет. Сверка показывает, какие скиллы с тех пор изменились (и какие файлы), пропали или появились."))
        }
    }

    private func exportList() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "skills-\(Date.now.formatted(.iso8601.year().month().day())).json"
        panel.allowedContentTypes = [.json]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            switch await skills.exportData() {
            case .success(let data):
                do {
                    try data.write(to: url, options: .atomic)
                    result = String(localized: "Сохранено: \(PathText.tilde(url.path)).")
                } catch {
                    result = error.localizedDescription
                }
            case .failure(let refusal): result = SkillRefusalText.text(refusal)
            }
        }
    }

    private func compare() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A file far bigger than any export is not read into memory at all.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= SkillCatalog.exportLimit, let data = try? Data(contentsOf: url) else {
            result = String(localized: "Это не файл экспорта скиллов AI Hub Bar.")
            return
        }
        Task {
            switch await skills.compare(with: data) {
            case .success(let comparison): result = Self.describe(comparison)
            case .failure: result = String(localized: "Это не файл экспорта скиллов AI Hub Bar.")
            }
        }
    }

    static func describe(_ comparison: SkillCatalog.Comparison) -> String {
        if comparison.changed.isEmpty && comparison.missing.isEmpty && comparison.added.isEmpty {
            return String(localized: "Всё как в файле: скиллов без изменений — \(comparison.unchanged).")
        }
        var lines = [String(localized: "Без изменений: \(comparison.unchanged).")]
        for item in comparison.changed {
            lines.append(String(localized: "Изменился \(item.name) (\(item.installPath)): \(item.files.joined(separator: ", "))"))
        }
        for item in comparison.missing { lines.append(String(localized: "Пропал \(item.name) (\(item.installPath))")) }
        for item in comparison.added { lines.append(String(localized: "Новый \(item.name) (\(item.installPath))")) }
        return lines.joined(separator: "\n")
    }
}
