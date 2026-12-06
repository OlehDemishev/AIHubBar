import Foundation

// What Lumen notices by itself between events (docs/specs/SPEC-companion-life.md §12, stages 6, 10 and 11): what
// «Ретро»'s screen has to say about the work, the time of day, and the Mac running on its battery. Plain values, tested.

/// «Ретро»'s screen says more (stage 10): how full a working session's context is, how many requests wait, how far
/// through its time a background task is. Each is shown when it passes a mark or grows, and now and then while it lasts.
struct CompanionScreen: Equatable, Sendable {
    /// The marks a context's fill and a task's way are told at, as they are passed upwards.
    static let contextMarks: [Double] = [0.5, 0.75, 0.9]
    static let taskMarks: [Double] = [0.25, 0.5, 0.75, 0.9]

    private(set) var contextMark = 0
    private(set) var taskMark = 0
    private(set) var requests = 0

    /// The sign due now, if any: a second request and each one after it, a context or a task past its next mark.
    /// Several at once: the request first, then the context.
    mutating func due(_ inputs: CompanionInputs) -> String? {
        var sign: String?
        let task = Self.mark(inputs.taskWay, Self.taskMarks)
        if task > taskMark, let way = inputs.taskWay { sign = FigureSign.task(way) }
        taskMark = task
        let context = Self.mark(inputs.fullestContext, Self.contextMarks)
        if context > contextMark, let share = inputs.fullestContext { sign = FigureSign.context(share) }
        contextMark = context
        if inputs.requests > requests, inputs.requests >= 2 { sign = FigureSign.requests(inputs.requests) }
        requests = inputs.requests
        return sign
    }

    /// Something to show at an idle moment — the requests that wait, a context at least half full, a task on its way —
    /// `chance` (0…1) picking among them; nil when there is nothing to say.
    static func idle(_ inputs: CompanionInputs, chance: Double) -> String? {
        var signs: [String] = []
        if inputs.requests >= 2 { signs.append(FigureSign.requests(inputs.requests)) }
        if let share = inputs.fullestContext, share >= contextMarks[0] { signs.append(FigureSign.context(share)) }
        if let way = inputs.taskWay { signs.append(FigureSign.task(way)) }
        guard !signs.isEmpty else { return nil }
        return signs[min(Int(min(max(chance, 0), 1) * Double(signs.count)), signs.count - 1)]
    }

    private static func mark(_ share: Double?, _ marks: [Double]) -> Int {
        guard let share else { return 0 }
        return marks.filter { share >= $0 }.count
    }
}

/// The time of day (stage 11): a stretch the first time it is seen in the morning, a yawn when the evening comes and
/// now and then through it.
struct CompanionDay: Equatable, Sendable {
    enum Part: Equatable, Sendable { case morning, day, evening, night }

    /// Morning from 6 to 11; the evening is the last two hours before the night the person set (`CompanionSettings`).
    static func part(hour: Int, settings: CompanionSettings) -> Part {
        if settings.isNight(hour: hour) { return .night }
        if (6..<11).contains(hour) { return .morning }
        let toNight = (settings.nightFrom - hour + 24) % 24
        if settings.sleepsAtNight, settings.nightFrom != settings.nightTo, toNight >= 1, toNight <= 2 { return .evening }
        return .day
    }

    /// The day (`yyyy-MM-dd`) it last stretched in the morning and yawned in the evening.
    private(set) var stretched = ""
    private(set) var yawned = ""

    /// What it does for the time of day, once a morning and once an evening.
    mutating func due(part: Part, day: String) -> FigureAction? {
        switch part {
        case .morning where stretched != day:
            stretched = day
            return .stretch
        case .evening where yawned != day:
            yawned = day
            return .yawn
        default:
            return nil
        }
    }

    /// How often an idle moment of the evening is a yawn.
    static let eveningYawns = 0.35
}

/// The Mac on its battery (stage 6): Lumen is calmer — drawn less often, acting and walking by itself half as often.
enum CompanionEnergy {
    /// How much longer its waits are on the battery.
    static let slower = 2.0
    /// How much longer a frame lasts on the battery: 30 a second become 20.
    static let frames = 1.5

    static func wait(_ seconds: TimeInterval, saving: Bool) -> TimeInterval { saving ? seconds * slower : seconds }
    static func frameInterval(_ interval: TimeInterval, saving: Bool) -> TimeInterval { saving ? interval * frames : interval }

    /// The system's name of the power source that means the battery (`IOPSGetProvidingPowerSourceType`), and whether
    /// Lumen saves energy: on the battery, or with «Режим энергосбережения» on.
    static let battery = "Battery Power"
    static func saves(source: String?, lowPower: Bool) -> Bool { source == battery || lowPower }
}
