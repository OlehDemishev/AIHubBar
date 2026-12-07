import Foundation

/// «Напомни через 20 минут проверить деплой» (SPEC-companion-acts §2): the person's own words, said back at the
/// time. Kept on this Mac only, in the app's settings; a reminder that comes due with nobody at the Mac waits there.
nonisolated struct CompanionReminder: Codable, Equatable, Sendable, Identifiable {
    var id = UUID().uuidString
    var at: Date
    var text: String
}

nonisolated enum CompanionReminders {
    /// How many are kept, how long one's text is, and how far ahead one may be set (a week).
    static let most = 20
    static let longest = 200
    static let farthest = 7 * 24 * 60

    static func load(from defaults: UserDefaults, key: String = StorageKey.companionReminders) -> [CompanionReminder] {
        guard let data = defaults.data(forKey: key), let list = try? JSONDecoder().decode([CompanionReminder].self, from: data) else { return [] }
        return Array(list.sorted { $0.at < $1.at }.prefix(most))
    }

    static func save(_ list: [CompanionReminder], to defaults: UserDefaults, key: String = StorageKey.companionReminders) {
        if list.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: key)
        }
    }

    /// The text as kept: one line, cut, keys taken out. Nil — nothing to remind about.
    static func clean(_ text: String) -> String? {
        let line = CompanionTalk.scrubbed(text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces))
        guard !line.isEmpty else { return nil }
        return line.count > longest ? String(line.prefix(longest - 1)) + "…" : line
    }

    /// The list with one more, in the order they come due. Nil — full, no text, or a time out of bounds.
    static func adding(_ text: String, inMinutes minutes: Int, to list: [CompanionReminder], now: Date) -> (list: [CompanionReminder], added: CompanionReminder)? {
        guard list.count < most, (1...farthest).contains(minutes), let text = clean(text) else { return nil }
        let added = CompanionReminder(at: now.addingTimeInterval(TimeInterval(minutes * 60)), text: text)
        return ((list + [added]).sorted { $0.at < $1.at }, added)
    }

    /// Those whose time has come, and the rest.
    static func split(_ list: [CompanionReminder], now: Date) -> (due: [CompanionReminder], rest: [CompanionReminder]) {
        (list.filter { $0.at <= now }, list.filter { $0.at > now })
    }

    /// «18:40 — проверить деплой»; with the day when it is not today.
    static func line(_ reminder: CompanionReminder, now: Date, calendar: Calendar = .current) -> String {
        let time = calendar.isDate(reminder.at, inSameDayAs: now) ? reminder.at.formatted(date: .omitted, time: .shortened)
            : reminder.at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return "\(time) — \(reminder.text)"
    }

    /// What it says when one is set, and at the time.
    static func set(_ reminder: CompanionReminder, now: Date) -> String { String(localized: "Напомню: \(line(reminder, now: now)).") }
    static func said(_ reminder: CompanionReminder) -> String { String(localized: "Напоминание: \(reminder.text)") }
}
