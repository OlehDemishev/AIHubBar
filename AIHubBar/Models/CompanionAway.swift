import Foundation

/// When the person went away and came back (docs/specs/SPEC-companion-acts.md §5). Away is a locked screen or no
/// keyboard and pointer for `CompanionBreakClock.pause`; a check that comes much later than the one before means the
/// Mac slept in between. Pure, for the tests.
nonisolated struct CompanionAwayClock: Equatable, Sendable {
    /// An absence this long is worth a word.
    static let long: TimeInterval = 30 * 60
    static let checkEvery: TimeInterval = 20

    /// Since when the person is away; nil — at the Mac.
    private(set) var left: Date?
    private var checked: Date?

    /// A check. The person is back after a long absence: since when they were away.
    mutating func back(now: Date, idle: TimeInterval, locked: Bool) -> Date? {
        defer { checked = now }
        if left == nil, let checked, now.timeIntervalSince(checked) >= Self.long { left = checked }
        if locked || idle >= CompanionBreakClock.pause {
            if left == nil { left = now.addingTimeInterval(-idle) }
            return nil
        }
        guard let since = left else { return nil }
        left = nil
        return now.timeIntervalSince(since) >= Self.long ? since : nil
    }
}

/// «Пока вас не было» and the morning (SPEC-companion-acts §5): what happened while the person was away, from the
/// app's own records, without the model. Lumen offers it in one card and tells it only on a yes.
nonisolated struct CompanionAway: Equatable, Sendable {
    /// The longest list in the telling, and a line's length.
    static let most = 5
    static let lineLimit = 90
    /// The first return of the day counts as the morning until this hour.
    static let morningUntil = 14
    /// A limit that fell by this many points while the person was away was reset.
    static let resetDrop = 20.0

    var since: Date
    /// The first return of the day, after the night hours: the limits and the queues go with it.
    var morning = false
    /// Background tasks that finished well, and those that failed or ran out of time: «project: title».
    var done: [String] = []
    var failed: [String] = []
    /// Sessions that ended, by project.
    var ended: [String] = []
    /// Sessions waiting for an answer now, and the permission requests open now.
    var waiting = 0
    var requests = 0
    var limitReset = false
    /// The morning's: the limits as the bubble shows them, and what is planned in the queues.
    var limits: [String] = []
    var queued: [String] = []

    /// Nothing to tell: Lumen only waves.
    var isEmpty: Bool {
        done.isEmpty && failed.isEmpty && ended.isEmpty && waiting == 0 && requests == 0 && !limitReset && queued.isEmpty
            && !(morning && !limits.isEmpty)
    }

    /// What the records say happened from `since` on. `others`: other computers' work counts too.
    static func summary(events: [JournalEvent], since: Date, morning: Bool, others: Bool) -> CompanionAway {
        var away = CompanionAway(since: since, morning: morning)
        for event in events where event.at >= since && (others || event.computer == nil) {
            let project = event.project.map { ActionJournal.line($0, limit: 40) }
            switch event.kind {
            case .taskFinished:
                let title = event.title.map { ActionJournal.line(CompanionTalk.scrubbed($0), limit: lineLimit) }
                let line = [project, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
                switch event.result {
                case .succeeded: away.done.append(line)
                case .failed, .timedOut: away.failed.append(line)
                default: break
                }
            case .sessionEnded:
                if let project, !project.isEmpty { away.ended.append(project) }
            default: break
            }
        }
        return away
    }

    /// The first return of the day: the absence began before the night's end and it is still the morning.
    static func isMorning(since: Date, now: Date, nightTo: Int, calendar: Calendar = .current) -> Bool {
        guard let end = calendar.date(bySettingHour: nightTo, minute: 0, second: 0, of: now) else { return false }
        return since < end && now >= end && calendar.component(.hour, from: now) < max(morningUntil, nightTo + 1)
    }

    static func limitReset(before: Double?, now: Double?) -> Bool {
        guard let before, let now else { return false }
        return before - now >= resetDrop
    }

    // MARK: - Words

    struct Row: Equatable, Identifiable, Sendable {
        var title: String
        var count: Int?
        var items: [String] = []
        var id: String { title }
    }

    var title: String { morning ? String(localized: "Доброе утро") : String(localized: "Пока вас не было") }

    /// What there is to tell, a row a kind: the card shows the counts, the telling the names too.
    var rows: [Row] {
        var rows: [Row] = []
        func add(_ title: String, _ items: [String]) {
            if !items.isEmpty { rows.append(Row(title: title, count: items.count, items: items)) }
        }
        add(String(localized: "Задачи готовы"), done)
        add(String(localized: "Задачи не удались"), failed)
        add(String(localized: "Сессии закончились"), ended)
        if waiting > 0 { rows.append(Row(title: String(localized: "Ждут ответа"), count: waiting)) }
        if requests > 0 { rows.append(Row(title: String(localized: "Запросы разрешения"), count: requests)) }
        if limitReset { rows.append(Row(title: String(localized: "Лимит обновился"))) }
        if morning, !limits.isEmpty { rows.append(Row(title: String(localized: "Лимиты"), items: limits)) }
        add(String(localized: "В очереди"), queued)
        return rows
    }

    /// The card's lines: «Задачи готовы: 2».
    var lines: [String] {
        rows.map { row in row.count.map { "\(row.title): \($0)" } ?? row.title }
    }

    /// The telling, a line a kind, the names after the count; the same name once with how many times.
    var story: String {
        rows.map { row in
            guard !row.items.isEmpty else { return row.count.map { "\(row.title): \($0)." } ?? "\(row.title)." }
            var counts: [(name: String, count: Int)] = []
            for item in row.items {
                if let index = counts.firstIndex(where: { $0.name == item }) { counts[index].count += 1 } else { counts.append((item, 1)) }
            }
            var names = counts.prefix(Self.most).map { $0.count > 1 ? "\($0.name) ×\($0.count)" : $0.name }
            if counts.count > Self.most { names.append("…") }
            let head = row.count.map { "\(row.title) (\($0))" } ?? row.title
            return "\(head): \(names.joined(separator: "; "))."
        }.joined(separator: "\n")
    }

    /// The person's side of the telling in the conversation.
    var question: String { morning ? String(localized: "Что нового с утра?") : String(localized: "Что было, пока меня не было?") }
}
