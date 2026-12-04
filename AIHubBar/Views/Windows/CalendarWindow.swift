import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The «Календарь» window (SPEC-modes §6): month or week, all enabled modes or the current one, colour per mode.
/// Dragging an entry to another day writes the new date into its file; a double click on a day adds a date.
struct CalendarWindow: View {
    enum Scope: String, CaseIterable { case month, week }

    @Environment(CalendarStore.self) private var store
    @Environment(ProfileStore.self) private var modes
    @AppStorage(StorageKey.calendarScope) private var scope: Scope = .month
    @AppStorage(StorageKey.calendarCurrentModeOnly) private var currentOnly = false
    @State private var anchor = Date.now
    @State private var newEntryDay: Date?
    @State private var exportError: String?

    private var calendar: Calendar { Calendar.current }

    private var entries: [CalendarEntry] {
        currentOnly ? store.entries.filter { $0.modeID == modes.currentID } : store.entries
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if !store.isActive {
                Text("Календарь включается у профиля с проектами-папками: Настройки → «Профили» → «Календарь».")
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                weekdayHeader
                grid
            }
            if let error = exportError ?? store.lastError {
                Text(error).scaledFont(.caption).foregroundStyle(.attention).padding(6)
            }
        }
        .frame(minWidth: 700, minHeight: 480)
        .task { await store.refresh() }
        .sheet(item: Binding(get: { newEntryDay.map(DayID.init) }, set: { newEntryDay = $0?.date })) { day in
            NewEntrySheet(day: day.date) { newEntryDay = nil }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button { shift(-1) } label: {
                Label(scope == .month ? String(localized: "Предыдущий месяц") : String(localized: "Предыдущая неделя"), systemImage: "chevron.backward")
                    .labelStyle(.iconOnly)
            }
            .help(scope == .month ? String(localized: "Предыдущий месяц") : String(localized: "Предыдущая неделя"))
            Button("Сегодня") { anchor = .now }
            Button { shift(1) } label: {
                Label(scope == .month ? String(localized: "Следующий месяц") : String(localized: "Следующая неделя"), systemImage: "chevron.forward")
                    .labelStyle(.iconOnly)
            }
            .help(scope == .month ? String(localized: "Следующий месяц") : String(localized: "Следующая неделя"))
            Text(title).scaledFont(.title3, weight: .semibold)
            Spacer()
            Toggle("Только текущий профиль", isOn: $currentOnly)
                .toggleStyle(.checkbox)
            Picker("", selection: $scope) {
                Text("Месяц").tag(Scope.month)
                Text("Неделя").tag(Scope.week)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button { Task { await store.refresh() } } label: { Label("Перечитать файлы", systemImage: "arrow.clockwise").labelStyle(.iconOnly) }
                .help("Перечитать файлы")
            Button(action: exportICS) { Label("Экспорт в .ics…", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) }
                .help("Экспорт в .ics… — файл с датами для «Календаря» macOS, Google Calendar и других")
                .disabled(entries.isEmpty)
        }
        .buttonStyle(.borderless)
        .padding(10)
    }

    /// The dates the window shows under its filter, for every month: a file the person saves where they choose.
    private func exportICS() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "AI Hub Bar.ics"
        panel.allowedContentTypes = [.calendarEvent]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportError = nil
        do {
            try CalendarICS.text(entries).write(to: url, atomically: true, encoding: .utf8)
            AppLog.action("Calendar exported: \(entries.count) dates to \(url.lastPathComponent)", says: String(localized: "Календарь экспортирован в \(url.lastPathComponent)"))
        } catch {
            exportError = String(localized: "Не удалось записать \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private var title: String {
        switch scope {
        case .month: return anchor.formatted(.dateTime.month(.wide).year())
        case .week:
            let days = self.days
            guard let first = days.first, let last = days.last else { return "" }
            return first.formatted(.dateTime.day().month(.abbreviated)) + " – " + last.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }

    private func shift(_ step: Int) {
        anchor = calendar.date(byAdding: scope == .month ? .month : .weekOfYear, value: step, to: anchor) ?? anchor
    }

    /// Whole weeks covering the month, or the anchor's week.
    private var days: [Date] {
        let start: Date
        let count: Int
        switch scope {
        case .month:
            let month = calendar.dateInterval(of: .month, for: anchor)
            let first = month?.start ?? anchor
            start = calendar.dateInterval(of: .weekOfYear, for: first)?.start ?? first
            let last = calendar.date(byAdding: .day, value: -1, to: month?.end ?? first) ?? first
            let end = calendar.dateInterval(of: .weekOfYear, for: last)?.end ?? last
            count = calendar.dateComponents([.day], from: start, to: end).day ?? 35
        case .week:
            start = calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor
            count = 7
        }
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(days.prefix(7), id: \.self) { day in
                Text(day.formatted(.dateTime.weekday(.abbreviated)))
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 4)
    }

    private var grid: some View {
        let days = self.days
        let rows = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
        let byDay = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
        return VStack(spacing: 0) {
            ForEach(rows, id: \.first) { week in
                HStack(spacing: 0) {
                    ForEach(week, id: \.self) { day in
                        DayCell(
                            day: day,
                            entries: byDay[calendar.startOfDay(for: day)] ?? [],
                            inMonth: scope == .week || calendar.isDate(day, equalTo: anchor, toGranularity: .month),
                            tall: scope == .week,
                            colorIndex: { modeIndex($0) }
                        )
                        .onTapGesture(count: 2) { newEntryDay = day }
                        .dropDestination(for: String.self) { ids, _ in
                            guard let id = ids.first, let entry = store.entries.first(where: { $0.id == id }) else { return false }
                            store.move(entry, to: day)
                            return true
                        }
                    }
                }
            }
        }
    }

    private func modeIndex(_ entry: CalendarEntry) -> Int {
        modes.modes.firstIndex { $0.id == entry.modeID } ?? 0
    }
}

private struct DayID: Identifiable {
    var date: Date
    var id: Date { date }
}

private struct DayCell: View {
    let day: Date
    let entries: [CalendarEntry]
    let inMonth: Bool
    let tall: Bool
    let colorIndex: (CalendarEntry) -> Int

    private static let palette: [Color] = [.activity, .purple, .attention, .teal, .pink, .success, .indigo, .brown]

    var body: some View {
        let isToday = Calendar.current.isDateInToday(day)
        VStack(alignment: .leading, spacing: 3) {
            Text(day.formatted(.dateTime.day()))
                .scaledFont(.caption, weight: isToday ? .bold : .regular)
                .foregroundStyle(isToday ? Color.white : inMonth ? Color.primary : Design.Base.secondary.color)
                .padding(.horizontal, 5)
                .background(Capsule().fill(isToday ? Color.accentColor : .clear))
            let limit = tall ? 20 : 4
            ForEach(entries.prefix(limit)) { entry in
                EntryChip(entry: entry, color: Self.palette[colorIndex(entry) % Self.palette.count])
            }
            if entries.count > limit {
                Text("ещё \(entries.count - limit)").scaledFont(.caption2).foregroundStyle(Design.Base.secondary.color)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(inMonth ? Color.clear : Color.primary.opacity(0.03))
        .overlay(Rectangle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        .contentShape(Rectangle())
        .help("Двойной клик — новая дата")
    }
}

private struct EntryChip: View {
    let entry: CalendarEntry
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: entry.kind.symbol).scaledFont(size: 9)
            if entry.hasTime {
                Text(entry.date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
            }
            Text(entry.title).lineLimit(1)
        }
        .scaledFont(.caption2)
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(entry.isOverdue() && entry.kind == .deadline ? 0.45 : 0.2)))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
        .help([entry.kind.title, entry.title, entry.detail, entry.modeName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        .onTapGesture(count: 2) { NSWorkspace.shared.open(URL(fileURLWithPath: entry.openPath)) }
        .draggable(entry.id)
    }
}

/// A new date on a day: a content-plan row, or a deadline / publication of a project.
private struct NewEntrySheet: View {
    let day: Date
    let done: () -> Void

    enum Kind: String, CaseIterable { case plan, deadline, publish }

    @Environment(CalendarStore.self) private var store
    @Environment(ProfileStore.self) private var modes
    @State private var kind: Kind = .plan
    @State private var modeID = ""
    @State private var projectPath = ""
    @State private var time = ""
    @State private var platform = ""
    @State private var topic = ""
    @State private var projects: [FolderProject] = []

    private var calendarModes: [Profile] { modes.enabledModes.filter { $0.calendar != .off && $0.source.isFolders } }
    private var mode: Profile? { calendarModes.first { $0.id == modeID } }

    var body: some View {
        Form {
            Text(day.formatted(date: .complete, time: .omitted)).scaledFont(.headline)
            Picker("Профиль", selection: $modeID) {
                ForEach(calendarModes) { Text($0.name).tag($0.id) }
            }
            Picker("Что", selection: $kind) {
                if mode?.calendar == .contentPlan { Text("Запись контент-плана").tag(Kind.plan) }
                Text("Дедлайн проекта").tag(Kind.deadline)
                Text("Публикация проекта").tag(Kind.publish)
            }
            TextField("Время", text: $time, prompt: Text("18:00 — можно пусто"))
            if kind == .plan {
                TextField("Площадка", text: $platform, prompt: Text("Instagram"))
                TextField("Тема публикации", text: $topic)
            } else {
                Picker("Проект", selection: $projectPath) {
                    ForEach(projects) { Text($0.name).tag($0.path) }
                }
            }
            HStack {
                Spacer()
                Button("Отмена", action: done)
                    .keyboardShortcut(.cancelAction)
                Button("Добавить", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(kind == .plan ? topic.trimmingCharacters(in: .whitespaces).isEmpty : projectPath.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .onAppear {
            modeID = calendarModes.first(where: { $0.id == modes.currentID })?.id ?? calendarModes.first?.id ?? ""
            loadProjects()
        }
        .onChange(of: modeID) { loadProjects() }
    }

    private func loadProjects() {
        guard let mode else { projects = []; return }
        if mode.calendar != .contentPlan, kind == .plan { kind = .deadline }
        let source = mode.source
        projects = FolderScanner.scan(source: source)
        projectPath = projects.first?.path ?? ""
    }

    private func add() {
        guard let mode else { return }
        let clock = time.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .plan:
            store.addPlanRow(mode: mode, date: day, time: clock, platform: platform, topic: topic)
        case .deadline, .publish:
            let date = ProjectCardFile.date(CalendarScanner.text(day, withTime: false) + (clock.isEmpty ? "" : " " + clock)) ?? day
            store.setProjectDate(projectPath: projectPath, key: kind == .deadline ? .deadline : .publish, date: date, withTime: !clock.isEmpty)
        }
        done()
    }
}
