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

/// «Лимиты» in the main window (the agreed mock-up): every service as a card of bars in the limit colours, with
/// resets and forecasts, and a banner on top for a window nearly used.
struct MainLimitsView: View {
    @Environment(UsageStore.self) private var usage
    @Environment(HubLimitsStore.self) private var hub
    @Environment(\.openWindow) private var openWindow
    @State private var refreshing = false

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

    /// The forecast the panel shows for Claude's session and week.
    private func runsOut(_ window: UsageWindow) -> Date? {
        if window.key == "five_hour", case let .runsOutAt(date) = usage.forecast { return date }
        if window.key == "seven_day", case let .runsOutAt(date)? = usage.weekUsage?.forecast { return date }
        return nil
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 0) {
                header(now: context.date)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        let all = services
                        let warnings = MainLimits.warnings(all)
                        if !warnings.isEmpty { banner(warnings, now: context.date) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)], spacing: 16) {
                            ForEach(all) { ServiceLimitsCard(service: $0, now: context.date) }
                        }
                        if all.isEmpty {
                            ContentUnavailableView(String(localized: "Лимитов пока нет"), systemImage: "gauge.with.dots.needle.33percent")
                                .padding(.top, 60)
                        }
                        Text("Цвет полосы: зелёный до 50 %, оранжевый до 80 %, красный выше — как в строке меню и на телефоне.")
                            .scaledFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
            }
        }
        .background(Design.Base.background.color)
    }

    private func header(now: Date) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Лимиты").scaledFont(.title2, weight: .semibold)
                if let fetched = usage.snapshot?.fetchedAt {
                    Text("Обновлено \(RelativeTime.ago(fetched, now: now))").scaledFont(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("История…") {
                NSApp.activate()
                openWindow(.usageHistory)
            }
            Button {
                refreshing = true
                Task {
                    async let claude: Void = usage.refresh()
                    async let others: Void = hub.refresh()
                    _ = await (claude, others)
                    refreshing = false
                }
            } label: {
                if refreshing { ProgressView().controlSize(.small) } else { Text("Обновить") }
            }
            .disabled(refreshing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func banner(_ warnings: [(service: String, line: MainLimitLine)], now: Date) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Design.State.error.tint.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Лимит почти исчерпан").fontWeight(.semibold).foregroundStyle(Design.State.error.chipText.color)
                ForEach(warnings, id: \.line.id) { warning in
                    let reset = UsageText.resetText(warning.line.resetsAt, now: now) ?? ""
                    Text(verbatim: "\(warning.service) · \(warning.line.title) — \(Int((warning.line.percent ?? 0).rounded())) %"
                        + (reset.isEmpty ? "" : ", \(reset)"))
                        .scaledFont(.callout)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.State.error.chip.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.State.error.tint.color.opacity(0.35)))
    }
}

private struct ServiceLimitsCard: View {
    let service: MainLimitService
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: service.title).scaledFont(.headline)
            ForEach(service.lines) { line in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: line.title)
                        Spacer()
                        if let percent = line.percent {
                            Text(verbatim: "\(Int(percent.rounded())) %")
                                .fontWeight(.semibold)
                                .foregroundStyle(percent > 80 ? Design.State.error.chipText.color : percent > 50 ? Design.State.waiting.chipText.color : Design.Base.text.color)
                        } else if let detail = line.detail {
                            Text(verbatim: detail).fontWeight(.semibold)
                        }
                    }
                    if let percent = line.percent {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Design.Base.separator.color)
                                Capsule().fill(Design.limit(percent).color)
                                    .frame(width: proxy.size.width * min(max(percent, 0), 100) / 100)
                            }
                        }
                        .frame(height: 8)
                        .accessibilityHidden(true)
                    }
                    let notes = notes(line)
                    if !notes.isEmpty {
                        Text(verbatim: notes).scaledFont(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let error = service.error {
                Text(verbatim: error).scaledFont(.caption).foregroundStyle(Design.State.error.tint.color)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.large).fill(Design.Base.card.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large).strokeBorder(Design.Base.separator.color.opacity(0.6)))
    }

    private func notes(_ line: MainLimitLine) -> String {
        var parts: [String] = []
        if line.percent != nil, let detail = line.detail { parts.append(detail) }
        if let reset = UsageText.resetText(line.resetsAt, now: now) { parts.append(reset) }
        if let runsOut = line.runsOutAt, runsOut > now {
            parts.append(String(localized: "кончится \(runsOut.formatted(.dateTime.weekday(.abbreviated).hour().minute())) при таком темпе"))
        }
        return parts.joined(separator: " · ")
    }
}
