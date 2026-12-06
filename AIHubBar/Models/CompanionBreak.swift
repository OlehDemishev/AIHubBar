import Foundation

/// «Напоминать о перерыве» (docs/specs/SPEC-companion-life.md §10): get up and walk a little, as a fitness tracker
/// reminds. Work is time with keyboard or pointer use and no pause of `pause` or more; a pause that long starts the
/// count again. Checked once a minute with the seconds since the last input; pure, for the tests.
struct CompanionBreakClock: Equatable, Sendable {
    /// A pause this long is a break.
    static let pause: TimeInterval = 5 * 60
    /// «Позже»: asked again this much later.
    static let later: TimeInterval = 15 * 60
    /// How often the clock is checked while the reminder is on.
    static let checkEvery: TimeInterval = 60
    /// Reminds only while the person is at the Mac: an input within this long.
    static let present: TimeInterval = 60

    /// When the work without a break began; nil — on a break now (or not seen working yet).
    private(set) var since: Date?

    /// A check: whether it is time to remind, after `every` of work.
    mutating func due(now: Date, idle: TimeInterval, every: TimeInterval) -> Bool {
        if idle >= Self.pause {
            since = nil
            return false
        }
        guard let since else {
            self.since = now.addingTimeInterval(-idle)
            return false
        }
        return every > 0 && now.timeIntervalSince(since) >= every && idle < Self.present
    }

    /// The minutes of work so far.
    func minutes(now: Date) -> Int {
        since.map { Int(now.timeIntervalSince($0) / 60) } ?? 0
    }

    /// The reminder was shown: the next one after another `every` of work, unless a break comes first.
    mutating func reminded(now: Date) { since = now }

    /// «Позже»: again in `later`.
    mutating func postpone(now: Date, every: TimeInterval) { since = now.addingTimeInterval(Self.later - every) }

    /// «Готово»: the count starts again when the work does.
    mutating func rested() { since = nil }
}

extension CompanionBreakClock {
    /// «Напоминать о перерыве»'s choices: off, or every so many minutes.
    static func title(every minutes: Int) -> String {
        switch minutes {
        case 0: String(localized: "Не напоминать")
        case 60: String(localized: "Каждый час")
        case 90: String(localized: "Каждые полтора часа")
        default: String(localized: "Каждые \(minutes / 60) ч")
        }
    }

    /// The reminder's line: how long the work has gone without a break.
    static func note(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        let time = hours == 0 ? String(localized: "\(rest) мин")
            : rest == 0 ? String(localized: "\(hours) ч") : String(localized: "\(hours) ч \(rest) мин")
        return String(localized: "Вы работаете без перерыва уже \(time). Встаньте, разомнитесь, пройдитесь пару минут.")
    }
}
