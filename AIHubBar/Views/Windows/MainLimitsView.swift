import Charts
import SwiftUI

/// One window of one service, as «Лимиты» in the main window shows it.
struct MainLimitLine: Equatable, Identifiable {
    let service: String
    let title: String
    /// nil for a service that reports an amount instead (OpenRouter's balance).
    let percent: Double?
    let detail: String?
    let resetsAt: Date?
    let runsOutAt: Date?

    var id: String { service + "|" + title }
}

struct MainLimitService: Identifiable {
    let id: String
    let title: String
    let lines: [MainLimitLine]
    let error: String?
}

enum MainLimits {
    /// At or above this a window is told about in the banner on top.
    static let warnAt: Double = 90

    /// The windows nearly or fully used, fullest first.
    static func warnings(_ services: [MainLimitService]) -> [(service: String, line: MainLimitLine)] {
        services.flatMap { service in
            service.lines.filter { ($0.percent ?? 0) >= warnAt }.map { (service: service.title, line: $0) }
        }
        .sorted { ($0.line.percent ?? 0) > ($1.line.percent ?? 0) }
    }
}


extension MainLimits {
    /// The session's points since it began, and where the pace takes it by the reset (capped at 100). The pace is
    /// the forecast's own (`UsageForecast.pace`, the last half hour), so the curve and «Хватит / Кончится» agree;
    /// nil when it can't be told yet.
    static func sessionCurve(history: [UsagePoint], current: Double, resetsAt: Date?, pacePerHour: Double?, now: Date)
        -> (points: [UsagePoint], projected: Double?) {
        let start = resetsAt.map { $0.addingTimeInterval(-5 * 3600) } ?? now.addingTimeInterval(-5 * 3600)
        var points = history.filter { point in
            point.date >= start && point.date <= now
                && (resetsAt == nil || point.sessionResetsAt.map { abs($0.timeIntervalSince(resetsAt!)) < 60 } == true)
        }
        points.append(UsagePoint(date: now, session: current, sessionResetsAt: resetsAt))
        guard let pacePerHour, let resetsAt, resetsAt > now else { return (points, nil) }
        return (points, min(100, current + pacePerHour * resetsAt.timeIntervalSince(now) / 3600))
    }

    /// The colours of a service's tile.
    static func tint(_ id: String) -> (Color, Color) {
        switch id {
        case "claude", HubLimit.Source.anthropicCosts.rawValue: (Color(red: 0.89, green: 0.54, blue: 0.42), Color(red: 0.76, green: 0.34, blue: 0.23))
        case HubLimit.Source.copilot.rawValue: (Color(red: 0.48, green: 0.85, blue: 0.56), Color(red: 0.12, green: 0.48, blue: 0.23))
        case HubLimit.Source.gemini.rawValue, HubLimit.Source.antigravity.rawValue: (Color(red: 0.62, green: 0.61, blue: 1), Color(red: 0.29, green: 0.29, blue: 0.79))
        case HubLimit.Source.openRouter.rawValue: (Color(red: 0.43, green: 0.55, blue: 1), Color(red: 0.23, green: 0.31, blue: 0.79))
        case HubLimit.Source.cursor.rawValue: (Color(red: 0.79, green: 0.6, blue: 0.4), Color(red: 0.63, green: 0.44, blue: 0.24))
        default: (Color(white: 0.3), Color(white: 0.16))
        }
    }

    static func symbol(_ id: String) -> String {
        switch id {
        case "claude": "sparkle"
        case HubLimit.Source.openRouter.rawValue: "arrow.triangle.branch"
        case HubLimit.Source.copilot.rawValue: "person.2.fill"
        case HubLimit.Source.gemini.rawValue, HubLimit.Source.antigravity.rawValue: "diamond.fill"
        case HubLimit.Source.openAICosts.rawValue, HubLimit.Source.anthropicCosts.rawValue: "dollarsign"
        default: "gauge.with.dots.needle.33percent"
        }
    }
}

/// «Лимиты» in variant D: the services as a list with their fullest bar, the chosen one on the right — each window
/// as a tile, Claude's session as a curve with the pace's projection — and «История» / «Обновить» with keys.
struct MainLimitsView: View {
    @Environment(UsageStore.self) private var usage
    @Environment(HubLimitsStore.self) private var hub
    @Environment(\.openWindow) private var openWindow
    @Environment(\.panelTextScale) private var scale
    @State private var refreshing = false
    @State private var search = ""
    @State private var picked: String?
    @State private var now = Date()
    @FocusState private var searchFocused: Bool

    private var services: [MainLimitService] {
        var list: [MainLimitService] = []
        if let snapshot = usage.snapshot {
            let lines = snapshot.windows.map { window in
                MainLimitLine(
                    service: "claude", title: window.title, percent: window.utilization, detail: nil,
                    resetsAt: window.resetsAt, runsOutAt: runsOut(window))
            }
            list.append(MainLimitService(id: "claude", title: "Claude", lines: lines, error: usage.lastError))
        } else if let error = usage.lastError {
            list.append(MainLimitService(id: "claude", title: "Claude", lines: [], error: error))
        }
        for limit in hub.limits {
            let lines = limit.windows.map { window in
                MainLimitLine(
                    service: limit.source.rawValue, title: window.title, percent: window.percent, detail: window.detail,
                    resetsAt: window.resetsAt, runsOutAt: window.runsOutAt)
            }
            list.append(MainLimitService(id: limit.source.rawValue, title: limit.source.title, lines: lines, error: limit.error))
        }
        return list
    }

    private func runsOut(_ window: UsageWindow) -> Date? {
        if window.key == "five_hour", case let .runsOutAt(date) = usage.forecast { return date }
        if window.key == "seven_day", case let .runsOutAt(date)? = usage.weekUsage?.forecast { return date }
        return nil
    }

    private func matches(_ service: MainLimitService) -> Bool {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return true }
        let text = ([service.title] + service.lines.map(\.title)).joined(separator: " ").lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    var body: some View {
        let all = services
        let shown = all.filter(matches)
        let warnings = MainLimits.warnings(all)
        let chosen = shown.first { $0.id == picked } ?? shown.first
        return VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти сервис или лимит…", text: $search, focus: $searchFocused) {
                if !warnings.isEmpty {
                    BarStat(title: "Почти исчерпано", value: "\(warnings.count)", tint: Design.State.error.tint.color)
                }
                if let fetched = usage.snapshot?.fetchedAt {
                    BarStat(title: "Обновлено", value: RelativeTime.ago(fetched, now: now))
                }
            }
            HStack(spacing: 0) {
                list(shown, chosen: chosen)
                    .frame(width: 400 * min(scale, 1.15))
                Rectangle().fill(Design.Base.separator.color).frame(width: 1)
                ScrollView {
                    Group {
                        if let chosen {
                            ServiceDetail(service: chosen, warnings: warnings.filter { $0.service == chosen.title }.map(\.line), now: now)
                        } else {
                            ContentUnavailableView(String(localized: "Лимитов пока нет"), systemImage: "gauge.with.dots.needle.33percent")
                                .padding(.top, 80)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Design.Base.text.color.opacity(0.015))
            }
            ActionBar(note: String(localized: "Цвет полосы: зелёный до 50 %, оранжевый до 80 %, красный выше — как в строке меню и на телефоне."), actions: [
                BarAction(id: "history", title: String(localized: "История"), keys: ["⌘", "Y"], shortcut: KeyboardShortcut("y", modifiers: .command)) {
                    NSApp.activate()
                    openWindow(.usageHistory)
                },
                BarAction(id: "refresh", title: refreshing ? String(localized: "Обновляю…") : String(localized: "Обновить"), keys: ["⌘", "R"],
                          shortcut: KeyboardShortcut("r", modifiers: .command), isMain: true) { refresh() },
            ])
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sectionBackground()
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
            }
        }
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            async let claude: Void = usage.refresh()
            async let others: Void = hub.refresh()
            _ = await (claude, others)
            refreshing = false
            now = Date()
        }
    }

    private func list(_ shown: [MainLimitService], chosen: MainLimitService?) -> some View {
        let quotas = shown.filter { $0.lines.contains { $0.percent != nil } || $0.lines.isEmpty }
        let spend = shown.filter { !$0.lines.isEmpty && $0.lines.allSatisfy { $0.percent == nil } }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !quotas.isEmpty {
                    ListSectionTitle(title: String(localized: "Подписки и квоты"))
                    ForEach(quotas) { row($0, chosen: chosen) }
                }
                if !spend.isEmpty {
                    ListSectionTitle(title: String(localized: "Расход по API"))
                    ForEach(spend) { row($0, chosen: chosen) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private func row(_ service: MainLimitService, chosen: MainLimitService?) -> some View {
        let fullest = service.lines.compactMap(\.percent).max()
        let (top, bottom) = MainLimits.tint(service.id)
        return ListRowFrame(isSelected: service.id == chosen?.id, height: 54) {
            GlassTile(symbol: MainLimits.symbol(service.id), top: top, bottom: bottom, size: 30)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: service.title).fontWeight(.semibold).lineLimit(1)
                if let fullest {
                    ThinBar(fraction: fullest / 100)
                } else if let detail = service.lines.first?.detail {
                    Text(verbatim: detail).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
                } else if service.error != nil {
                    Text("нет данных").scaledFont(size: 12).foregroundStyle(Design.State.waiting.tint.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let fullest {
                Text(verbatim: "\(Int(fullest.rounded())) %")
                    .scaledFont(size: 13, weight: .semibold).monospacedDigit()
                    .foregroundStyle(fullest > 50 ? Design.limit(fullest).color : Design.Base.secondary.color)
                    .frame(minWidth: 44 * scale, alignment: .trailing)
            }
        }
        .onTapGesture { picked = service.id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(service.id == chosen?.id ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { picked = service.id }
    }
}

/// The chosen service: a line on how it stands, its windows as tiles, Claude's session as a curve.
private struct ServiceDetail: View {
    let service: MainLimitService
    let warnings: [MainLimitLine]
    let now: Date
    @Environment(UsageStore.self) private var usage

    private var headline: String {
        if let soonest = service.lines.compactMap(\.runsOutAt).filter({ $0 > now }).min() {
            return String(localized: "Кончится в \(soonest.formatted(date: .omitted, time: .shortened)) при таком темпе")
        }
        if !warnings.isEmpty { return String(localized: "Лимит почти исчерпан") }
        if service.lines.contains(where: { $0.percent != nil }) { return String(localized: "Хватит до сброса при таком темпе") }
        return service.title
    }

    private var headlineColor: Color {
        if service.lines.contains(where: { ($0.runsOutAt ?? .distantPast) > now }) || !warnings.isEmpty { return Design.State.error.tint.color }
        return Design.Base.text.color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: service.title).scaledFont(size: 11, weight: .semibold).textCase(.uppercase).tracking(0.6)
                    .foregroundStyle(Design.Base.secondary.color)
                Text(verbatim: headline).scaledFont(size: 24, weight: .semibold).tracking(-0.5).foregroundStyle(headlineColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = service.error {
                Text(verbatim: error).scaledFont(.callout).foregroundStyle(Design.State.waiting.tint.color).textSelection(.enabled)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(service.lines) { line in
                    DetailTile(title: LocalizedStringKey(line.title)) {
                        if let percent = line.percent {
                            Text(verbatim: "\(Int(percent.rounded())) %").scaledFont(size: 22, weight: .semibold).monospacedDigit()
                                .foregroundStyle(percent > 50 ? Design.limit(percent).color : Design.Base.text.color)
                            ThinBar(fraction: percent / 100, height: 5)
                        } else if let detail = line.detail {
                            Text(verbatim: detail).scaledFont(size: 18, weight: .semibold).lineLimit(2).minimumScaleFactor(0.7)
                        }
                        let notes = notes(line)
                        if !notes.isEmpty {
                            Text(verbatim: notes).scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if service.id == "claude", let session = usage.snapshot?.session {
                SessionCurve(history: usage.history, current: session.utilization, resetsAt: session.resetsAt,
                             pacePerHour: UsageForecast.pace(history: usage.history, current: session, now: now), now: now)
            }
        }
    }

    private func notes(_ line: MainLimitLine) -> String {
        var parts: [String] = []
        if line.percent != nil, let detail = line.detail { parts.append(detail) }
        if let reset = UsageText.resetText(line.resetsAt, now: now) { parts.append(reset) }
        return parts.joined(separator: " · ")
    }
}

/// Claude's session over its five hours: the line so far, the pace's projection to the reset dashed.
private struct SessionCurve: View {
    let history: [UsagePoint]
    let current: Double
    let resetsAt: Date?
    let pacePerHour: Double?
    let now: Date

    var body: some View {
        let curve = MainLimits.sessionCurve(history: history, current: current, resetsAt: resetsAt, pacePerHour: pacePerHour, now: now)
        let color = Design.limit(current).color
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Сессия за 5 часов").scaledFont(size: 11, weight: .semibold).textCase(.uppercase).tracking(0.6)
                    .foregroundStyle(Design.Base.secondary.color)
                Spacer()
                if let projected = curve.projected, let resetsAt {
                    Text("к сбросу в \(resetsAt.formatted(date: .omitted, time: .shortened)) ≈ \(Int(projected.rounded())) %")
                        .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                }
            }
            Chart {
                ForEach(Array(curve.points.enumerated()), id: \.offset) { _, point in
                    AreaMark(x: .value("Время", point.date), y: .value("%", point.session))
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.25), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Время", point.date), y: .value("%", point.session), series: .value("Ряд", "сейчас"))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round))
                }
                if let projected = curve.projected, let resetsAt {
                    LineMark(x: .value("Время", now), y: .value("%", current), series: .value("Ряд", "прогноз"))
                        .foregroundStyle(color.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 6]))
                    LineMark(x: .value("Время", resetsAt), y: .value("%", projected), series: .value("Ряд", "прогноз"))
                        .foregroundStyle(color.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 6]))
                }
                PointMark(x: .value("Время", now), y: .value("%", current)).foregroundStyle(color).symbolSize(60)
                RuleMark(y: .value("%", 100)).foregroundStyle(Design.Base.text.color.opacity(0.12)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 5]))
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { value in
                    AxisGridLine().foregroundStyle(Design.Base.text.color.opacity(0.06))
                    AxisValueLabel { Text(verbatim: "\(value.as(Int.self) ?? 0) %").scaledFont(size: 10.5) }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour)) { _ in
                    AxisGridLine().foregroundStyle(Design.Base.text.color.opacity(0.04))
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .frame(height: 150)
            .accessibilityLabel(String(localized: "Сессия Claude: \(Int(current.rounded())) %"))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Design.Base.text.color.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.06)))
    }
}
