import CoreGraphics
import Foundation

// Walking (docs/specs/SPEC-companion-life.md §4.Б, §10): where the character's frame is at each moment of a walk,
// worked out from the time since it started. Plain values, tested; the window is moved by `CompanionController`.

/// «Гуляет по экрану».
enum CompanionWander: String, Codable, CaseIterable, Sendable {
    /// Stays where it was put.
    case off
    /// Only when something happens.
    case calm
    /// Also by itself now and then.
    case lively

    var title: String {
        switch self {
        case .off: String(localized: "Нет")
        case .calm: String(localized: "Спокойно")
        case .lively: String(localized: "Живо")
        }
    }
}

/// «Как часто» it walks by itself with «Живо».
enum CompanionWalkPace: String, Codable, CaseIterable, Sendable {
    case rarely, sometimes, often

    var title: String {
        switch self {
        case .rarely: String(localized: "Редко")
        case .sometimes: String(localized: "Иногда")
        case .often: String(localized: "Часто")
        }
    }

    /// About this many minutes between its own walks (§11).
    var minutes: Double {
        switch self {
        case .rarely: 15
        case .sometimes: 5
        case .often: 2
        }
    }

    /// The wait before the next walk: the pace's minutes, a third more or less, so it is not a clock.
    func wait(chance: Double) -> TimeInterval {
        minutes * 60 * (0.7 + 0.6 * min(max(chance, 0), 1))
    }
}

/// How a figure gets about (§4.Б): «Ретро» waddles, «Официант» and «Искра» fly, «Пиксель» and the white robots run,
/// the flat ones slide with small hops.
enum CompanionGait: Equatable, Sendable {
    case waddle, fly, run, hop

    init(figure: CompanionFigure) {
        self = switch figure {
        case .retro: .waddle
        case .waiter, .spark: .fly
        case .pixel, .bit, .scout, .chip: .run
        case .glyph, .robot, .drop: .hop
        }
    }

    /// Points a second.
    var speed: CGFloat {
        switch self {
        case .waddle: 110
        case .fly: 190
        case .run: 250
        case .hop: 150
        }
    }

    /// Steps a second, for the legs.
    var cadence: Double {
        switch self {
        case .waddle: 1.8
        case .fly: 0.6
        case .run: 2.8
        case .hop: 2.4
        }
    }
}

/// A walk from one spot to another: down to the floor, along it, up to the spot — or straight through the air for
/// those that fly, or in pixels for «Пиксель» over a long way. Points are the character's origin on the screen
/// (AppKit's: y grows upwards).
struct CompanionWalk: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// On the floor (or flying, for that gait).
        case step
        /// In the air: a jump down or up, a throw.
        case air
        /// «Пиксель» fallen into pixels: gone from the start during the first half, gathering at the end in the second.
        case scatter
        /// Up a window's side, hand over hand (§4.В).
        case climb
        /// Over a window's corner (§4.В): from hanging under the edge by its hands it pulls itself up, throws a leg
        /// over and stands on the top — or, with `descends`, the same backwards, from the top down onto its hands.
        case mantle
        /// Into the elevator where it stands, and out of another where it goes (`CompanionRide`, §12 stage 7): it
        /// stays at the leg's spot, the cabin comes and leaves.
        case board, alight
        /// Getting a tool ready where it stands (`CompanionTool`, §12 stage 8): the ladder stood up, the grapnel
        /// thrown. `rise` — how far above it the edge is.
        case setUp
    }

    struct Leg: Equatable, Sendable {
        var kind: Kind
        var from: CGPoint
        var to: CGPoint
        var duration: TimeInterval
        /// An arc's rise above the straight line between its ends, at the middle.
        var rise: CGFloat = 0
        /// A climb: which way the wall is (-1 — to its left, 1 — to its right).
        var toward: CGFloat = 0
        /// A fall: it turns over on the way down.
        var tumbles = false
        /// What it gets ready, or climbs with; nil — bare hands.
        var tool: CompanionTool?
        /// A climb or a corner taken downwards.
        var descends = false
    }

    /// Where it is and what it is doing at a moment.
    struct Moment: Equatable, Sendable {
        var origin: CGPoint
        var kind: Kind
        /// −1 — moving left, 1 — right, 0 — neither.
        var facing: CGFloat
        /// 0…1 through this leg.
        var progress: Double
        /// Seconds into this leg.
        var time: TimeInterval
        /// Seconds since it landed from the air; nil when the leg before was not in the air.
        var landed: TimeInterval?
        /// In the air, it turns over (a fall).
        var tumbles = false
        /// Getting into or out of the elevator: the cabin, its doors and how far in it is.
        var ride: CompanionRide?
        /// What it gets ready or climbs with.
        var tool: CompanionTool?
        /// A corner taken downwards.
        var descends = false
    }

    var gait: CompanionGait
    var legs: [Leg]

    var duration: TimeInterval { legs.reduce(0) { $0 + $1.duration } }
    var start: CGPoint { legs.first?.from ?? .zero }
    var end: CGPoint { legs.last?.to ?? .zero }

    /// A walk is never longer than this on the floor (§11): a long way is taken faster.
    static let longest: TimeInterval = 5
    /// How long it takes over a corner, and the part of that spent pulling itself up before it goes over.
    static let mantleTime: TimeInterval = 1.0
    static let mantlePull = 0.45
    /// How fast it comes down a window's side, points a second.
    static let descentSpeed: CGFloat = 300
    /// Further than this «Пиксель» goes in pixels.
    static let scatterBeyond: CGFloat = 520
    /// How far along the floor a jump down or up carries it.
    static let leap: CGFloat = 56
    /// Further than this along the floor «Ретро» takes the elevator.
    static let rideBeyond: CGFloat = 700

    /// It takes the elevator on the way.
    var rides: Bool { legs.contains { $0.kind == .board || $0.kind == .alight } }

    func moment(at t: TimeInterval) -> Moment {
        guard let last = legs.last else { return Moment(origin: .zero, kind: .step, facing: 0, progress: 1, time: 0) }
        var passed: TimeInterval = 0
        for (index, leg) in legs.enumerated() {
            if t < passed + leg.duration || index == legs.count - 1 {
                let time = min(max(t - passed, 0), leg.duration)
                let k = leg.duration > 0 ? time / leg.duration : 1
                let landed: TimeInterval? = index > 0 && legs[index - 1].kind == .air && leg.kind == .step ? time : nil
                let ride: CompanionRide? = switch leg.kind {
                case .board: .boarding(at: time)
                case .alight: .alighting(at: time)
                default: nil
                }
                return Moment(origin: Self.point(of: leg, at: k, time: time, gait: gait), kind: leg.kind,
                              facing: Self.facing(leg), progress: k, time: time, landed: landed, tumbles: leg.tumbles, ride: ride, tool: leg.tool,
                              descends: leg.descends)
            }
            passed += leg.duration
        }
        return Moment(origin: last.to, kind: last.kind, facing: 0, progress: 1, time: last.duration)
    }

    private static func facing(_ leg: Leg) -> CGFloat {
        if leg.kind == .climb || leg.kind == .setUp || leg.kind == .mantle { return leg.toward }
        if leg.kind == .board || leg.kind == .alight { return 0 }
        let dx = leg.to.x - leg.from.x
        return abs(dx) < 1 ? 0 : (dx > 0 ? 1 : -1)
    }

    private static func point(of leg: Leg, at k: Double, time: TimeInterval, gait: CompanionGait) -> CGPoint {
        let k = CGFloat(k)
        switch leg.kind {
        case .scatter:
            return k < 0.5 ? leg.from : leg.to
        case .air:
            // A fall speeds up on the way down; a jump goes evenly along its arc.
            let fall = leg.tumbles ? k * k : k
            return CGPoint(x: leg.from.x + (leg.to.x - leg.from.x) * k,
                           y: leg.from.y + (leg.to.y - leg.from.y) * fall + 4 * leg.rise * k * (1 - k))
        case .climb:
            return CGPoint(x: leg.from.x, y: leg.from.y + (leg.to.y - leg.from.y) * k)
        case .mantle:
            // Upwards: straight up by its arms first, then over the edge and along onto the top. Downwards the same
            // path the other way.
            let low = leg.descends ? leg.to : leg.from, high = leg.descends ? leg.from : leg.to
            let way = leg.descends ? 1 - k : k
            let pull = CGFloat(FigureAction.smooth(Double(way) / mantlePull))
            let over = CGFloat(FigureAction.smooth(Double(way - CGFloat(mantlePull)) / (1 - mantlePull)))
            let lift = (high.y - low.y) * (0.8 * pull + 0.2 * over)
            return CGPoint(x: low.x + (high.x - low.x) * over, y: low.y + lift + 0.12 * (high.y - low.y) * sin(over * .pi))
        case .board, .alight, .setUp:
            return leg.to
        case .step:
            // Those that fly ease out of and into their spots; on the floor the steps are even.
            let e = gait == .fly ? k * k * (3 - 2 * k) : k
            var point = CGPoint(x: leg.from.x + (leg.to.x - leg.from.x) * e, y: leg.from.y + (leg.to.y - leg.from.y) * e)
            if gait == .hop {
                point.y += 7 * abs(CGFloat(sin(time * gait.cadence * .pi))) * min(1, 4 * k * (1 - k) * 4)
            }
            return point
        }
    }

    /// From `from` to `to`, with the floor (the bottom of the screen's visible frame: the Dock's edge) at `floor`.
    static func plan(from: CGPoint, to: CGPoint, floor: CGFloat, gait: CompanionGait) -> CompanionWalk {
        let distance = hypot(to.x - from.x, to.y - from.y)
        guard distance >= 1 else { return CompanionWalk(gait: gait, legs: []) }
        if gait == .fly {
            let time = min(max(Double(distance / gait.speed), 0.6), longest)
            return CompanionWalk(gait: gait, legs: [Leg(kind: .step, from: from, to: to, duration: time)])
        }
        if gait == .run, distance > scatterBeyond {
            return CompanionWalk(gait: gait, legs: [Leg(kind: .scatter, from: from, to: to, duration: 0.9)])
        }
        let direction: CGFloat = to.x >= from.x ? 1 : -1
        let across = abs(to.x - from.x)
        // Off the floor — on its place above it, or on a Dock icon below it: a jump onto the floor first.
        let down = abs(from.y - floor) > 1, up = to.y > floor + 1
        // Each jump takes a part of the way across, and no more than a third of it, so a walk is left between them.
        let carry = min(leap, across / 3)
        var legs: [Leg] = []
        var here = from
        if down {
            let landing = CGPoint(x: from.x + direction * carry, y: floor)
            legs.append(Leg(kind: .air, from: here, to: landing, duration: airTime(from: here, to: landing, rise: 14), rise: 14))
            here = landing
        }
        let takeOff = up ? CGPoint(x: to.x - direction * carry, y: floor) : CGPoint(x: to.x, y: floor)
        let along = abs(takeOff.x - here.x)
        if gait == .waddle, along > rideBeyond {
            // A long way: into the elevator here, out of it there.
            legs.append(Leg(kind: .board, from: here, to: here, duration: CompanionRide.boarding))
            legs.append(Leg(kind: .alight, from: takeOff, to: takeOff, duration: CompanionRide.alighting))
            here = takeOff
        } else if along >= 1 {
            legs.append(Leg(kind: .step, from: here, to: takeOff, duration: min(Double(along / gait.speed), longest)))
            here = takeOff
        }
        if up {
            legs.append(Leg(kind: .air, from: here, to: to, duration: airTime(from: here, to: to, rise: 22), rise: 22))
        }
        return CompanionWalk(gait: gait, legs: legs)
    }

    /// Thrown (§4.Е): let go at `from` moving at `velocity` (points a second), it flies in an arc and lands on the
    /// floor inside `bounds` (the origins it may have).
    static func thrown(from: CGPoint, velocity: CGVector, bounds: CGRect, gait: CompanionGait) -> CompanionWalk {
        let gravity: CGFloat = 2600
        let up = max(velocity.dy, 0)
        let apex = up * up / (2 * gravity)
        let drop = max(from.y + apex - bounds.minY, 0)
        let time = Double(up / gravity + (2 * drop / gravity).squareRoot())
        let x = min(max(from.x + velocity.dx * CGFloat(time), bounds.minX), bounds.maxX)
        let landing = CGPoint(x: x, y: bounds.minY)
        guard hypot(landing.x - from.x, landing.y - from.y) >= 1 else { return CompanionWalk(gait: gait, legs: []) }
        // The arc's rise over the straight line that gives the same top.
        let rise = min(apex + (from.y - bounds.minY) * 0.25, bounds.height)
        return CompanionWalk(gait: gait, legs: [Leg(kind: .air, from: from, to: landing, duration: min(max(time, 0.35), 1.6), rise: rise)])
    }

    /// How fast the pointer let go of it counts as a throw, in points a second.
    static let throwSpeed: CGFloat = 900

    static func airTime(from: CGPoint, to: CGPoint, rise: CGFloat) -> TimeInterval {
        let way = hypot(to.x - from.x, to.y - from.y) + rise
        return min(max(0.28 + Double(way.squareRoot()) / 45, 0.32), 1.1)
    }

    /// A spot on the floor for a stroll: at least `least` away from where it stands when the floor is wide enough,
    /// `chance` (0…1) picking among what is left. `range` — the origins' x it may have.
    static func strollTarget(from x: CGFloat, range: ClosedRange<CGFloat>, least: CGFloat, chance: Double) -> CGFloat {
        let chance = CGFloat(min(max(chance, 0), 1))
        let left = range.lowerBound...max(range.lowerBound, x - least)
        let right = min(range.upperBound, x + least)...range.upperBound
        let leftRoom = x - least > range.lowerBound ? left.upperBound - left.lowerBound : 0
        let rightRoom = x + least < range.upperBound ? right.upperBound - right.lowerBound : 0
        guard leftRoom + rightRoom > 0 else {
            // No room to go that far: the farther end.
            return x - range.lowerBound > range.upperBound - x ? range.lowerBound : range.upperBound
        }
        let pick = chance * (leftRoom + rightRoom)
        // The very end of the choice (chance 1) stays on the side that has room.
        if rightRoom == 0 || (pick < leftRoom && leftRoom > 0) { return left.lowerBound + min(pick, leftRoom) }
        return right.lowerBound + min(pick - leftRoom, rightRoom)
    }
}

/// The walk being walked and when it started.
struct CompanionWalkState: Equatable, Sendable {
    var walk: CompanionWalk
    var started: Date

    func moment(at time: Date) -> CompanionWalk.Moment { walk.moment(at: time.timeIntervalSince(started)) }
    func isOver(at time: Date) -> Bool { time.timeIntervalSince(started) >= walk.duration }
}

/// Typing a lot (§4.А): told from how long ago the last key was pressed, asked every `every` seconds — no keys read.
struct CompanionTypingWatch: Equatable, Sendable {
    /// Asked this often.
    static let every: TimeInterval = 10
    /// This long with keys in every interval is «a lot».
    static let busyAfter: TimeInterval = 30
    /// This long without a key ends it.
    static let quietAfter: TimeInterval = 60

    private(set) var busy: TimeInterval = 0
    private(set) var quiet: TimeInterval = 0
    private(set) var isTyping = false

    /// `sinceKey` — seconds since the last key press. Returns whether `isTyping` changed.
    mutating func tick(sinceKey: TimeInterval) -> Bool {
        let was = isTyping
        if sinceKey < Self.every {
            busy += Self.every
            quiet = 0
            if busy >= Self.busyAfter { isTyping = true }
        } else {
            quiet += Self.every
            busy = 0
            if quiet >= Self.quietAfter { isTyping = false }
        }
        return was != isTyping
    }
}
