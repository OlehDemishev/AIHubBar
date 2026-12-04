import AppKit
import SwiftUI

/// «Экономика AI»: the models behind an API side by side — list prices, what one task would cost with each, and what
/// the person's own month of Claude Code tokens would cost. The prices come from models.dev (`ModelPriceStore`).
struct EconomicsWindow: View {
    /// Inside the main window: no window-sized minimum, the main window decides (a wider minimum pushed its sidebar
    /// off the left edge).
    var embedded = false
    @Environment(ModelPriceStore.self) private var prices
    @Environment(UsageStore.self) private var usage
    @Environment(MobileLinks.self) private var links
    /// Each linked computer's own month of Claude Code, by link, as it answered (SPEC-computers-relay stage 3).
    @State private var linkedMonths: [String: Mobile.LinkedMonth] = [:]
    @Environment(\.openSettingsPage) private var openSettings
    @State private var size = TaskSize.task
    @State private var provider = ""
    @State private var search = ""
    /// Off shows everything the providers still sell, a few years back.
    @State private var recentOnly = true
    @State private var sortOrder = [KeyPathComparator(\ModelPriceRow.taskCost)]
    /// The model chosen in the table (the main window shows it on the right).
    @State private var selectedID: ModelPriceRow.ID?
    @FocusState private var searchFocused: Bool
    @Environment(\.panelTextScale) private var scale

    private var month: TaskTokens { TaskTokens.of(UsageDays.recent(usage.days, count: 30)) }

    private var rows: [ModelPriceRow] {
        ModelPriceRow.rows(prices.list?.models ?? [], task: size.tokens, month: month,
                           provider: provider.isEmpty ? nil : provider, search: search,
                           since: recentOnly ? ModelPriceRow.yearAgo(from: .now) : nil,
                           speeds: prices.speeds?.speeds ?? [:], steps: size.steps)
            .sorted(using: sortOrder)
    }

    var body: some View {
        if embedded {
            pult
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            Toggle("Только за последний год", isOn: $recentOnly)
                .help("Скрыть модели, выпущенные больше года назад")
            Text(sizeNote)
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if prices.list == nil {
                empty
            } else {
                table
                footer
            }
        }
        .padding(20)
        .frame(minWidth: embedded ? 0 : 990, minHeight: embedded ? 0 : 420)
        .task { await prices.refreshIfStale() }
    }

    // MARK: Variant D (the main window)

    /// «Экономика» in the main window, variant D: the search bar with the task's size and the provider, the sortable
    /// table, the chosen model on the right, «Обновить цены» with its key at the bottom.
    private var pult: some View {
        let all = rows
        let chosen = all.first { $0.id == selectedID } ?? all.first
        return VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти модель или провайдера…", text: $search, focus: $searchFocused) {
                ChoiceBar(selection: $size, items: TaskSize.allCases.map { ChoiceBar.Item(id: $0, title: $0.title) })
                Picker("Провайдер", selection: $provider) {
                    Text("Все провайдеры").tag("")
                    Divider()
                    ForEach(ModelPriceParser.sources, id: \.id) { Text(verbatim: $0.provider.title).tag($0.provider.rawValue) }
                }
                .labelsHidden()
                .fixedSize()
            }
            HStack(spacing: 0) {
                Group {
                    if prices.list == nil { empty } else { table.scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                PaneDivider(side: .trailing)
                ScrollView {
                    modelDetail(chosen)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .sidePaneFrame()
                .background(Design.Base.text.color.opacity(0.015))
            }
            .sidePaneRow()
            ActionBar(note: barNote, actions: [
                BarAction(id: "years", title: recentOnly ? String(localized: "Показать все годы") : String(localized: "Только за последний год"),
                          keys: ["⌘", "Y"], shortcut: KeyboardShortcut("y", modifiers: .command)) { recentOnly.toggle() },
                BarAction(id: "refresh", title: prices.isLoading || prices.isLoadingSpeeds ? String(localized: "Обновляю…") : String(localized: "Обновить цены"),
                          keys: ["⌘", "R"], shortcut: KeyboardShortcut("r", modifiers: .command), isMain: true) {
                    guard !(prices.isLoading || prices.isLoadingSpeeds) else { return }
                    Task { await prices.refresh(); await prices.refreshSpeeds() }
                },
            ])
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sectionBackground()
        .task { await prices.refreshIfStale() }
        // Again whenever a linked computer comes on line: right after a launch the links aren't up yet.
        .task(id: onlineLinks) { await readLinkedMonths() }
    }

    private var onlineLinks: [String] { links.links.filter(\.online).map(\.id) }

    /// Asks every linked computer that is on line now for its month; one that doesn't answer is left out.
    private func readLinkedMonths() async {
        for link in links.links where link.online && linkedMonths[link.id] == nil {
            if let month = await links.month(on: link.id) { linkedMonths[link.id] = month }
        }
    }

    /// The linked computers' own 30 days, under the month here: Claude Code's tokens there and their cost at the
    /// chosen model's price, as the card above; a computer on an older version — at the Anthropic API price set there.
    @ViewBuilder private func otherComputers(_ row: ModelPriceRow) -> some View {
        let shown = links.links.compactMap { link in linkedMonths[link.id].map { (link, $0) } }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("На других компьютерах, 30 дней").sectionCaption()
                // Name and figure one under the other: in the side pane both are cut off on one line.
                ForEach(shown, id: \.0.id) { link, month in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: link.name).scaledFont(size: 12.5, weight: .medium)
                        Text(verbatim: Self.monthText(month, at: row.price)).scaledFont(size: 12.5).monospacedDigit()
                            .foregroundStyle(Design.Base.secondary.color)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Group {
                    if shown.contains(where: { $0.1.byKind != nil }) { Text("Claude Code там за 30 дней, по прейскуранту этой модели") }
                    if shown.contains(where: { $0.1.byKind == nil }) { Text("Claude Code там, по цене Anthropic API, заданной на том компьютере") }
                }
                .scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func monthText(_ month: Mobile.LinkedMonth, at model: ModelPrice) -> String {
        let cost = month.byKind.map { model.cost($0) } ?? month.cost
        guard let cost else { return String(localized: "цена API там не задана") }
        return String(localized: "\(TokenBreakdown.tokensText(Int(month.tokens))) токенов") + " · " + ModelPriceRow.money(cost)
    }

    private var barNote: String {
        let models = String(localized: "моделей: \(rows.count)")
        guard let list = prices.list else { return models }
        return models + " · " + String(localized: "цены models.dev, \(list.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
    }

    @ViewBuilder private func modelDetail(_ row: ModelPriceRow?) -> some View {
        if let row {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: row.providerTitle).sectionCaption()
                    Text(verbatim: row.price.name).scaledFont(size: 22, weight: .semibold).tracking(-0.4)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: row.price.model).scaledFont(size: 12, design: .monospaced).foregroundStyle(Design.Base.secondary.color)
                        .textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ваши 30 дней по цене API").sectionCaption()
                    Text(verbatim: row.monthCost > 0 ? ModelPriceRow.money(row.monthCost) : "—")
                        .scaledFont(size: 32, weight: .semibold).tracking(-0.8).monospacedDigit()
                    Text("та же работа, что вы сделали в Claude Code за месяц, по прейскуранту этой модели")
                        .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Design.Base.text.color.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
                otherComputers(row)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    DetailTile(title: "Цена задачи") { figure(ModelPriceRow.money(row.taskCost)) }
                    DetailTile(title: "Время задачи") { figure(ModelPriceRow.durationText(row.taskSeconds)) }
                    DetailTile(title: "Ввод, $/млн") { figure(ModelPriceRow.perMillion(row.input)) }
                    DetailTile(title: "Вывод, $/млн") { figure(ModelPriceRow.perMillion(row.output)) }
                    DetailTile(title: "Контекст") { figure(ModelPriceRow.contextText(row.context)) }
                    DetailTile(title: "Выпущена") { figure(row.released.isEmpty ? "—" : row.released) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Как считали").sectionCaption()
                    Text(sizeNote)
                    footer
                }
                .scaledFont(size: 11.5)
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass").padding(.top, 80)
        }
    }

    private func figure(_ text: String) -> some View {
        Text(verbatim: text).scaledFont(size: 17, weight: .semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Размер задачи", selection: $size) {
                ForEach(TaskSize.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Picker("Провайдер", selection: $provider) {
                Text("Все провайдеры").tag("")
                Divider()
                ForEach(ModelPriceParser.sources, id: \.id) { Text(verbatim: $0.provider.title).tag($0.provider.rawValue) }
            }
            .labelsHidden()
            .fixedSize()
            TextField("Поиск модели", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
            Spacer(minLength: 0)
            if prices.isLoading || prices.isLoadingSpeeds { ProgressView().controlSize(.small) }
            Button("Обновить цены") { Task { await prices.refresh(); await prices.refreshSpeeds() } }
                .disabled(prices.isLoading || prices.isLoadingSpeeds)
                .fixedSize()
        }
    }

    /// The tokens behind the chosen size, so the sum in the table can be checked by hand.
    private var sizeNote: String {
        let tokens = size.tokens
        let input = TokenBreakdown.tokensText(tokens.input)
        let output = TokenBreakdown.tokensText(tokens.output)
        guard tokens.cacheRead > 0 else {
            return String(localized: "«\(size.title)» — это \(input) токенов ввода и \(output) вывода. Оценка, а не замер.")
        }
        let read = TokenBreakdown.tokensText(tokens.cacheRead)
        let write = TokenBreakdown.tokensText(tokens.cacheWrite)
        return String(localized: "«\(size.title)» — это \(input) токенов нового ввода, \(read) чтения кэша, \(write) записи кэша и \(output) вывода. Оценка, а не замер: агент перечитывает контекст на каждом шаге.")
    }

    @ViewBuilder private var empty: some View {
        if prices.isLoading {
            ContentUnavailableView("Загружаю цены…", systemImage: "arrow.down.circle")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Цены не загружены", systemImage: "wifi.exclamationmark",
                description: Text(verbatim: prices.failure ?? String(localized: "Проверьте соединение и нажмите «Обновить цены»."))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var table: some View {
        Table(rows, selection: $selectedID, sortOrder: $sortOrder) {
            TableColumn("Модель", value: \.name) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.price.name)
                    Text(verbatim: row.price.model).scaledFont(.caption).monospaced().foregroundStyle(Design.Base.secondary.color)
                }
                .lineLimit(1)
                .help(row.price.model)
            }
            .width(min: 150 * scale, ideal: 180 * scale)
            TableColumn("Провайдер", value: \.providerTitle) { row in
                Text(verbatim: row.providerTitle)
            }
            .width(min: 90 * scale, ideal: 100 * scale, max: 150 * scale)
            TableColumn("Ввод, $/млн", value: \.input) { row in
                Text(verbatim: ModelPriceRow.perMillion(row.input)).monospacedDigit()
            }
            .width(min: 96 * scale, ideal: 96 * scale, max: 120 * scale)
            TableColumn("Вывод, $/млн", value: \.output) { row in
                Text(verbatim: ModelPriceRow.perMillion(row.output)).monospacedDigit()
            }
            .width(min: 104 * scale, ideal: 104 * scale, max: 120 * scale)
            TableColumn("Контекст", value: \.context) { row in
                Text(verbatim: ModelPriceRow.contextText(row.context)).monospacedDigit()
            }
            .width(min: 84 * scale, ideal: 84 * scale, max: 100 * scale)
            TableColumn("Цена задачи", value: \.taskCost) { row in
                Text(verbatim: ModelPriceRow.money(row.taskCost)).monospacedDigit().fontWeight(.semibold)
            }
            .width(min: 96 * scale, ideal: 96 * scale, max: 124 * scale)
            TableColumn("Время задачи", value: \.taskSeconds) { row in
                HStack(spacing: 2) {
                    Text(verbatim: ModelPriceRow.durationText(row.taskSeconds)).monospacedDigit()
                    if let speed = row.speed, !speed.ownProvider { Text(verbatim: "*").foregroundStyle(Design.Base.secondary.color) }
                }
                .help(row.speed.map { speed in
                    String(localized: "Токенов в секунду: \(Int(speed.tokensPerSecond.rounded())), первый токен через \(speed.latency.formatted(.number.precision(.fractionLength(1)))) с")
                } ?? "")
            }
            .width(min: 96 * scale, ideal: 96 * scale, max: 124 * scale)
            TableColumn("Ваши 30 дней", value: \.monthCost) { row in
                Text(verbatim: row.monthCost > 0 ? ModelPriceRow.money(row.monthCost) : "—").monospacedDigit()
            }
            .width(min: 108 * scale, ideal: 108 * scale, max: 130 * scale)
        }
        .overlay {
            if rows.isEmpty { ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass") }
        }
    }

    /// Where «Время задачи» comes from, or how to get it.
    @ViewBuilder private var speedNote: some View {
        if let speeds = prices.speeds {
            let date = speeds.fetchedAt.formatted(date: .abbreviated, time: .shortened)
            Text("«Время задачи» — сколько модель отвечает на все запросы этой задачи (запросов: \(size.steps)): по медианной скорости и задержке её собственного API в OpenRouter за последние 30 минут, загружено \(date). Работа инструментов и ваши паузы не учтены. * — своего API в OpenRouter нет, медиана других хостингов.")
        } else if prices.hasSpeedKey == false {
            HStack(spacing: 6) {
                Text("Чтобы увидеть «Время задачи», добавьте свой ключ OpenRouter: он нужен только для чтения статистики скорости и денег не тратит.")
                Button("Добавить ключ…") { openSettings(.service(.other)) }
                    .buttonStyle(.link)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let failure = prices.failure {
                Text(verbatim: failure).scaledFont(.caption).foregroundStyle(.attention)
            }
            if let list = prices.list {
                let date = list.fetchedAt.formatted(date: .abbreviated, time: .shortened)
                Text("Цены — из открытого списка models.dev, загружены \(date). Это прейскурант прямого доступа к API провайдера: скидки, пакетный режим и наценка за длинный контекст не учтены.")
            }
            Text("«Ваши 30 дней» — ваши токены Claude Code за последние 30 дней по ценам каждой модели: сколько стоил бы тот же объём работы.")
            speedNote
            Link(destination: ModelPriceParser.sourcePage) { Text(verbatim: "models.dev") }
        }
        .scaledFont(.caption)
        .foregroundStyle(Design.Base.secondary.color)
        .fixedSize(horizontal: false, vertical: true)
    }
}
