import SwiftUI

/// What «Журнал» says about a record, in the person's language.
enum JournalText {
    enum Filter: String, CaseIterable, Identifiable {
        case all, tasks, access, other

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "Всё")
            case .tasks: String(localized: "Задачи")
            case .access: String(localized: "Доступ")
            case .other: String(localized: "Прочее")
            }
        }

        func takes(_ kind: JournalEvent.Kind) -> Bool {
            switch (self, kind) {
            case (.all, _): true
            case (.tasks, .taskStarted), (.tasks, .taskFinished), (.tasks, .taskStopAsked), (.tasks, .agentAsked), (.tasks, .agentDecided),
                 (.tasks, .taskQueued), (.tasks, .batchStarted), (.tasks, .sessionStarted), (.tasks, .sessionEnded): true
            case (.tasks, _): false
            case (.other, _): kind == .other || kind == .companionTalk
            case (.access, _): !Filter.tasks.takes(kind) && !Filter.other.takes(kind)
            }
        }
    }

    static func title(_ event: JournalEvent) -> String {
        let name = event.title ?? ""
        switch (event.kind, event.result) {
        case (.taskStarted, .failed): return name.isEmpty ? String(localized: "Задача не запустилась") : String(localized: "Задача не запустилась: «\(name)»")
        case (.taskStarted, _): return name.isEmpty ? String(localized: "Запущена задача") : String(localized: "Запущена задача «\(name)»")
        case (.taskFinished, .succeeded): return String(localized: "Задача завершена")
        case (.taskFinished, .failed): return String(localized: "Задача завершилась с ошибкой")
        case (.taskFinished, .timedOut): return String(localized: "Задача остановлена по времени")
        case (.taskFinished, _): return String(localized: "Задача остановлена")
        case (.taskStopAsked, .timedOut): return String(localized: "Время задачи вышло")
        case (.taskStopAsked, _): return String(localized: "Задачу попросили остановить")
        case (.taskQueued, _): return name.isEmpty ? String(localized: "Задача поставлена в очередь") : String(localized: "Задача «\(name)» поставлена в очередь")
        case (.batchStarted, _): return String(localized: "Запущен пакет «\(name)»")
        case (.sessionStarted, _): return String(localized: "Началась сессия")
        case (.sessionEnded, _): return String(localized: "Сессия завершена")
        case (.other, _): return event.detail ?? String(localized: "Действие в приложении")
        case (.agentAsked, _): return String(localized: "Агент попросил запустить задачу")
        case (.agentDecided, .allowed): return String(localized: "Запуск подтверждён")
        case (.agentDecided, .notCancelled): return String(localized: "Никто не отменил за \(Int(AgentTaskFiles.cancelSeconds)) с")
        case (.agentDecided, _): return String(localized: "Запуск отклонён")
        case (.permissionAsked, _): return name.isEmpty ? String(localized: "Запрошено разрешение") : String(localized: "Запрошено разрешение: \(name)")
        case (.permissionAnswered, .allowed): return String(localized: "Разрешено")
        case (.permissionAnswered, .answered): return String(localized: "Ответ на вопрос")
        case (.permissionAnswered, _): return String(localized: "Отклонено")
        case (.phonePaired, _): return String(localized: "Привязан телефон «\(name)»")
        case (.phoneUnpaired, _): return String(localized: "Телефон «\(name)» отвязан")
        case (.computerLinked, _): return String(localized: "Привязан компьютер")
        case (.computerUnlinked, _): return String(localized: "Компьютер отвязался")
        case (.hostKeyTrusted, _): return String(localized: "Ключ компьютера подтверждён")
        case (.hooksChanged, .off): return String(localized: "Хуки удалены")
        case (.hooksChanged, _): return String(localized: "Хуки установлены")
        case (.settingsImported, _): return String(localized: "Настройки импортированы")
        case (.keyChanged, .off): return String(localized: "Ключ удалён из Связки ключей")
        case (.keyChanged, _): return String(localized: "Ключ сохранён в Связке ключей")
        case (.companionTalk, _): return name.isEmpty ? String(localized: "Разговор с компаньоном") : String(localized: "Разговор с компаньоном: «\(name)»")
        }
    }

    /// Who did it, in a few words.
    static func origin(_ origin: JournalEvent.Origin) -> String {
        switch origin.place {
        case .mac: String(localized: "вы, на этом Mac")
        case .agent: String(localized: "агент")
        case .telegram: String(localized: "вы, из Telegram")
        case .app: "AI Hub Bar"
        case .phone: origin.name.map { String(localized: "вы, с «\($0)»") } ?? String(localized: "вы, с телефона")
        }
    }

    /// Where: the project and the other computer.
    static func place(_ event: JournalEvent) -> String? {
        let parts = [event.project, event.computer].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// How a step follows from the one above it in a thread.
    static func link(_ kind: JournalEvent.Kind) -> String {
        switch kind {
        case .taskStarted: String(localized: "поэтому")
        case .permissionAsked: String(localized: "понадобилось")
        case .taskFinished, .sessionEnded: String(localized: "итог")
        default: String(localized: "затем")
        }
    }

    static func symbol(_ event: JournalEvent) -> String {
        switch event.result {
        case .allowed, .answered: return "checkmark"
        case .denied: return "xmark"
        case .notCancelled: return "timer"
        default: return symbol(event.kind)
        }
    }

    static func symbol(_ kind: JournalEvent.Kind) -> String {
        switch kind {
        case .taskStarted: "play.fill"
        case .taskFinished: "flag.checkered"
        case .taskStopAsked: "stop.fill"
        case .agentAsked: "sparkles"
        case .taskQueued: "clock"
        case .batchStarted: "square.stack.3d.up.fill"
        case .sessionStarted, .sessionEnded: "terminal.fill"
        case .other: "circle.dashed"
        case .agentDecided, .permissionAnswered: "hand.raised.fill"
        case .permissionAsked: "questionmark"
        case .phonePaired, .phoneUnpaired: "iphone"
        case .computerLinked, .computerUnlinked: "desktopcomputer"
        case .hostKeyTrusted, .keyChanged: "key.fill"
        case .hooksChanged: "link"
        case .settingsImported: "square.and.arrow.down"
        case .companionTalk: "bubble.left.and.bubble.right"
        }
    }

    static func state(_ event: JournalEvent) -> Design.State {
        switch event.result {
        case .failed, .denied: return .error
        case .succeeded, .allowed, .answered: return .done
        case .timedOut, .stopped, .off: return .ended
        case .notCancelled: return .waiting
        case .on, nil: break
        }
        switch event.kind {
        case .permissionAsked, .agentAsked: return .waiting
        case .taskStarted, .sessionStarted, .batchStarted: return .running
        case .taskQueued: return .waiting
        default: return .ended
        }
    }

    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Сегодня") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: "Вчера") }
        return date.formatted(.dateTime.day().month(.wide).year())
    }

    static func matches(_ search: String, _ event: JournalEvent) -> Bool {
        SearchWords.matches(search, in: [title(event), event.project, event.computer, event.title, event.detail, origin(event.origin)].compactMap { $0 })
    }
}

extension ActionJournal {
    /// What the demo copy shows instead of the person's journal: one story from an agent's request to a pull request.
    static func sample(now: Date = .now) -> [JournalEvent] {
        let run = "demo-run", agent = agentKey("demo"), ask = askKey("demo")
        let title = String(localized: "Обновить зависимости")
        func event(_ minutes: Double, _ kind: JournalEvent.Kind, _ origin: JournalEvent.Origin, keys: [String], title: String? = title,
                   detail: String? = nil, result: JournalEvent.Result? = nil, computer: String? = "MacBook Air", project: String? = "website") -> JournalEvent {
            JournalEvent(id: "demo-\(kind.rawValue)-\(Int(minutes))", at: now.addingTimeInterval(-minutes * 60), kind: kind, origin: origin, keys: keys,
                         project: project, computer: computer, title: title, detail: detail, result: result)
        }
        return [
            event(190, .phonePaired, .mac, keys: [], title: "iPhone", detail: "ios", computer: nil, project: nil),
            event(31, .agentAsked, .agent, keys: [agent]),
            event(30.7, .agentDecided, .app, keys: [agent], result: .notCancelled),
            event(30.6, .taskStarted, .agent, keys: [agent, sessionKey(run)]),
            event(12, .permissionAsked, .agent, keys: [ask, sessionKey(run)], title: "Bash", detail: "git push origin chore/update-deps"),
            event(11, .permissionAnswered, .phone("iPhone"), keys: [ask, sessionKey(run)], title: "Bash", result: .allowed),
            event(9, .taskFinished, .app, keys: [sessionKey(run)], detail: "https://github.com/example/website/pull/42", result: .succeeded),
        ]
    }
}

/// «Журнал» («Нить», agreed 2026-12-02): the records as a feed, newest first, and beside it the chosen record's
/// thread — what led to it, who decided, how it ended.
struct MainJournalView: View {
    /// Records to show instead of the file's: the demo copy's story, a picture for a check.
    var fixed: [JournalEvent]?
    @Environment(\.panelTextScale) private var scale
    @State private var events: [JournalEvent] = []
    @State private var stamp: Date?
    @State private var search = ""
    @State private var filter = JournalText.Filter.all
    @State private var picked: String?
    @State private var now = Date()
    @State private var confirmingClear = false
    @FocusState private var searchFocused: Bool

    /// The feed shows this many of the newest records; the search looks through all of them.
    private static let shownLimit = 1500

    private var shown: [JournalEvent] {
        Array(events.reversed().lazy.filter { filter.takes($0.kind) && JournalText.matches(search, $0) }.prefix(Self.shownLimit))
    }

    var body: some View {
        let shown = shown
        let chosen = shown.first { $0.id == picked } ?? shown.first
        return VStack(spacing: 0) {
            SectionSearchBar(prompt: "Найти в журнале…", text: $search, focus: $searchFocused) {
                Picker("Что показывать", selection: $filter) {
                    ForEach(JournalText.Filter.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                BarStat(title: "Записей", value: "\(events.count)")
            }
            HStack(spacing: 0) {
                feed(shown, chosen: chosen)
                    .sidePaneFrame()
                PaneDivider(side: .leading)
                ScrollView {
                    Group {
                        if let chosen {
                            JournalThread(steps: ActionJournal.steps(ActionJournal.thread(of: chosen, in: events)), chosen: chosen.id) { picked = $0 }
                        } else {
                            ContentUnavailableView(
                                events.isEmpty ? String(localized: "Журнал пока пуст") : String(localized: "Ничего не найдено"),
                                systemImage: "point.3.connected.trianglepath.dotted",
                                description: Text(events.isEmpty ? "Здесь появится всё, что делалось через AI Hub Bar: задачи, разрешения, привязанные устройства." : ""))
                                .padding(.top, 80)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Design.Base.text.color.opacity(0.015))
            }
            .sidePaneRow()
            ActionBar(note: String(localized: "Журнал хранится только на этом Mac: названия задач, кто и что разрешил. Ответов агентов в нём нет."), actions: [
                BarAction(id: "clear", title: String(localized: "Очистить журнал…"), isDestructive: true) { confirmingClear = true },
            ])
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("k", modifiers: .command).hidden()
        }
        .sectionBackground()
        .confirmationDialog("Очистить журнал?", isPresented: $confirmingClear) {
            Button("Очистить", role: .destructive) {
                ActionJournal.clear()
                reload(force: true)
            }
        } message: {
            Text("Все записи будут удалены с этого Mac. Сами задачи, сессии и настройки останутся.")
        }
        .task {
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func reload(force: Bool = false) {
        now = Date()
        if let fixed = fixed ?? (DemoMode.isActive ? ActionJournal.sample(now: now) : nil) {
            if events.isEmpty { events = fixed }
            return
        }
        let current = ActionJournal.stamp()
        guard force || current != stamp || (current == nil && !events.isEmpty) else { return }
        stamp = current
        events = ActionJournal.load()
    }

    private func feed(_ shown: [JournalEvent], chosen: JournalEvent?) -> some View {
        var days: [(title: String, events: [JournalEvent])] = []
        for event in shown {
            let title = JournalText.day(event.at, now: now)
            if days.last?.title == title { days[days.count - 1].events.append(event) } else { days.append((title, [event])) }
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days, id: \.title) { day in
                    ListSectionTitle(title: day.title)
                    ForEach(day.events) { row($0, chosen: chosen) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private func row(_ event: JournalEvent, chosen: JournalEvent?) -> some View {
        let note = [event.at.formatted(date: .omitted, time: .shortened), JournalText.place(event), JournalText.origin(event.origin)]
            .compactMap { $0 }.joined(separator: " · ")
        return ListRowFrame(isSelected: event.id == chosen?.id, height: 50) {
            JournalTile(event: event, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: JournalText.title(event)).fontWeight(.medium).lineLimit(1)
                Text(verbatim: note).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { picked = event.id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(event.id == chosen?.id ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { picked = event.id }
    }
}

private struct JournalTile: View {
    let event: JournalEvent
    var size: CGFloat = 26

    var body: some View {
        let state = JournalText.state(event)
        let tint = state.tint.color
        GlassTile(symbol: JournalText.symbol(event), top: tint.opacity(0.92), bottom: tint,
                  glyph: state == .waiting || state == .done ? .black.opacity(0.78) : .white, size: size)
    }
}

/// The chosen record's thread, top to bottom: each step a card, how it follows from the one above on the line
/// between them, and the decisions about a step beside it.
private struct JournalThread: View {
    let steps: [ActionJournal.Step]
    let chosen: String
    let pick: (String) -> Void
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(steps.count > 1 || steps.first?.decisions.isEmpty == false ? "Почему это произошло" : "Эта запись ни с чем не связана")
                .sectionCaption()
                .padding(.bottom, 14)
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                if index > 0 { connector(JournalText.link(step.event.kind)) }
                HStack(alignment: .top, spacing: 10) {
                    card(step.event)
                        .frame(minWidth: 200 * scale, idealWidth: 330 * scale, maxWidth: 330 * scale, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(step.decisions) { decision($0) }
                    }
                }
            }
        }
    }

    private func connector(_ label: String) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(Design.Base.secondary.color.opacity(0.45)).frame(width: 1.5, height: 26 * scale)
                .padding(.leading, 27 * scale)
            Text(verbatim: label).scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color)
        }
        .accessibilityElement(children: .combine)
    }

    private func lines(_ event: JournalEvent) -> [String] {
        [[event.at.formatted(date: .abbreviated, time: .shortened), JournalText.origin(event.origin)].joined(separator: " · "),
         JournalText.place(event), event.kind == .other ? nil : event.detail].compactMap { $0 }
    }

    private func card(_ event: JournalEvent) -> some View {
        let isChosen = event.id == chosen
        return HStack(alignment: .top, spacing: 11) {
            JournalTile(event: event, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: JournalText.title(event)).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                ForEach(lines(event), id: \.self) {
                    Text(verbatim: $0).scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous).fill(Design.Base.card.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous)
            .strokeBorder(isChosen ? Design.Base.action.color : Design.Base.text.color.opacity(0.08), lineWidth: isChosen ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { pick(event.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { pick(event.id) }
    }

    /// Who decided, beside the step it was about: in the colours of «ждёт вас» when it let the step go, of an error
    /// when it stopped it.
    private func decision(_ event: JournalEvent) -> some View {
        let state: Design.State = event.result == .denied ? .error : .waiting
        let isChosen = event.id == chosen
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: JournalText.title(event)).scaledFont(size: 12.5, weight: .semibold).foregroundStyle(state.chipText.color)
            Text(verbatim: [JournalText.origin(event.origin), event.at.formatted(date: .omitted, time: .shortened)].joined(separator: " · "))
                .scaledFont(size: 11.5).foregroundStyle(state.chipText.color.opacity(0.85))
            if let detail = event.detail {
                Text(verbatim: detail).scaledFont(size: 11.5).foregroundStyle(state.chipText.color.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: 240 * scale, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.medium, style: .continuous).fill(state.chip.color))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.medium, style: .continuous)
            .strokeBorder(isChosen ? Design.Base.action.color : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { pick(event.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { pick(event.id) }
    }
}
