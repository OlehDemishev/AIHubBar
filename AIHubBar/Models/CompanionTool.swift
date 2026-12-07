import CoreGraphics
import Foundation

// Things to climb with (docs/specs/SPEC-companion-life.md §12, stage 8; Oleh, 2026-12-06: «он не просто ручками
// шевелит, а он там кошечку забрасывает или лестницу ставит и лезет»): a ladder stood against what is low, a grapnel
// whirled and thrown onto what is high, then up the rope. Plain values worked out from the walk's time, tested; drawn
// by `CompanionPropView` in a window of its own behind Lumen.

/// What it climbs with.
enum CompanionTool: Equatable, Sendable {
    case ladder, grapnel

    /// Lower than this, in the figure's sizes, an edge needs no tool: a short pull up by the hands.
    static let least: CGFloat = 0.6
    /// Up to this high a ladder reaches; higher, the grapnel.
    static let ladderReach: CGFloat = 2.2

    /// The tool for an edge `height` points above the floor, for a figure `side` tall; nil — none is needed.
    static func pick(height: CGFloat, side: CGFloat) -> CompanionTool? {
        guard side > 0, height >= least * side else { return nil }
        return height <= ladderReach * side ? .ladder : .grapnel
    }

    /// How long getting it ready takes: the ladder stood up; the grapnel whirled, thrown and tugged.
    var setUp: TimeInterval {
        switch self {
        case .ladder: 1.0
        case .grapnel: 1.9
        }
    }

    /// How fast it goes up it, points a second.
    var speed: CGFloat {
        switch self {
        case .ladder: 125
        case .grapnel: CompanionWalk.climbSpeed
        }
    }
}

/// The tool at one moment: where it stands and how much of it is there.
struct CompanionProp: Equatable, Sendable {
    var tool: CompanionTool
    /// The climber's origin at its foot.
    var foot: CGPoint
    /// How far above the foot the edge it reaches is.
    var height: CGFloat
    /// Where the wall it stands against is: 1 — to the right, −1 — to the left, 0 — none, it stands in front.
    var toward: CGFloat
    /// The ladder stood up, or the hook flown to the edge, 0…1.
    var up: Double = 0
    /// The grapnel whirled before the throw: turns so far; nil once it is thrown (and for a ladder).
    var whirl: Double?
    /// The rope tugged once the hook has caught, −1…1.
    var tug: Double = 0
    /// Taken away after the climb, 0…1.
    var away: Double = 0

    /// When the whirling ends, when the hook lands and how long the tool takes to go once it is up.
    static let whirling: TimeInterval = 1.0
    static let landed: TimeInterval = 1.4
    static let awayTime: TimeInterval = 0.35

    /// `tool` `time` seconds into getting it ready.
    init(tool: CompanionTool, foot: CGPoint, height: CGFloat, toward: CGFloat, readyFor time: TimeInterval) {
        self.tool = tool
        self.foot = foot
        self.height = height
        self.toward = toward
        switch tool {
        case .ladder:
            up = CompanionRide.ramp(time, 0.15, 0.85)
            up = up * up * (3 - 2 * up)
        case .grapnel:
            if time < Self.whirling {
                // Faster and faster: two and a half turns.
                whirl = 2.5 * pow(max(time, 0) / Self.whirling, 1.5)
            } else {
                let flight = CompanionRide.ramp(time, Self.whirling, Self.landed)
                up = 1 - pow(1 - flight, 2)
                let pull = CompanionRide.ramp(time, Self.landed + 0.1, tool.setUp)
                tug = pull > 0 && pull < 1 ? sin(pull * 4 * .pi) * (1 - pull) : 0
            }
        }
    }

    /// The figures stand this far above the bottom of their box, in their sizes: the line the tool stands on, and how
    /// far over the climber's origin the edge it will stand on is.
    static let feet: CGFloat = 0.15

    /// On the screen, for a figure `side` wide: the tool's middle, the line it stands on and the edge it reaches.
    func middle(side: CGFloat) -> CGFloat { foot.x + side / 2 }
    func ground(side: CGFloat) -> CGFloat { foot.y + side * Self.feet }
    func edge(side: CGFloat) -> CGFloat { foot.y + height + side * Self.feet }

    /// The hand that whirls and throws the grapnel: on the wall's side, over its head.
    func hand(side: CGFloat) -> CGPoint {
        CGPoint(x: middle(side: side) + (toward < 0 ? -1 : 1) * side * 0.2, y: foot.y + side * 0.8)
    }

    /// Where the hook is: round the hand while it is whirled, on its arc to the edge, then on the edge.
    func hook(side: CGFloat) -> CGPoint {
        let hand = hand(side: side)
        if let whirl {
            let angle = CGFloat(whirl) * 2 * .pi, radius = side * 0.15
            return CGPoint(x: hand.x + cos(angle) * radius, y: hand.y + side * 0.05 + sin(angle) * radius)
        }
        let target = CGPoint(x: middle(side: side), y: edge(side: side) - side * 0.07)
        let k = CGFloat(up)
        // Over the edge and down onto it.
        return CGPoint(x: hand.x + (target.x - hand.x) * k, y: hand.y + (target.y - hand.y) * k + side * 0.3 * sin(k * .pi))
    }

    /// The window the tool is drawn in, for a figure `side` wide: from the floor to over the edge.
    func frame(side: CGFloat) -> CGRect {
        CGRect(x: (foot.x + side / 2 - side * 0.7).rounded(), y: foot.y.rounded(), width: (side * 1.4).rounded(), height: (height + side * 0.8).rounded())
    }
}

extension CompanionWalk {
    /// It gets a tool out on the way.
    var usesTools: Bool { legs.contains { $0.kind == .setUp } }

    /// Up from `foot` to `hands` under an edge `height` above the floor: a tool got ready first — a ladder for a low
    /// edge, a grapnel for a high one — or bare hands where the edge is too low for either.
    static func climb(from foot: CGPoint, to hands: CGPoint, toward: CGFloat, height: CGFloat, side: CGFloat) -> [Leg] {
        let tool = CompanionTool.pick(height: height, side: side)
        var legs: [Leg] = []
        if let tool {
            legs.append(Leg(kind: .setUp, from: foot, to: foot, duration: tool.setUp, rise: height, toward: toward, tool: tool))
        }
        let time = min(Double((hands.y - foot.y) / (tool?.speed ?? climbSpeed)), longestClimb)
        legs.append(Leg(kind: .climb, from: foot, to: hands, duration: max(time, 0.3), toward: toward, tool: tool))
        return legs
    }

    /// The tool that is out `t` seconds into the walk: from the moment it is got ready, through the climb, until it
    /// is taken away just after.
    func prop(at t: TimeInterval) -> CompanionProp? {
        var passed: TimeInterval = 0
        for (index, leg) in legs.enumerated() {
            defer { passed += leg.duration }
            guard leg.kind == .setUp, let tool = leg.tool else { continue }
            let climb = index + 1 < legs.count && legs[index + 1].kind == .climb ? legs[index + 1].duration : 0
            let time = t - passed
            guard time >= 0, time < leg.duration + climb + CompanionProp.awayTime else { continue }
            var prop = CompanionProp(tool: tool, foot: leg.from, height: leg.rise, toward: leg.toward, readyFor: time)
            prop.away = CompanionRide.ramp(time, leg.duration + climb, leg.duration + climb + CompanionProp.awayTime)
            return prop
        }
        return nil
    }

    /// The window for the tools of this walk; nil when it uses none.
    func propFrame(side: CGFloat) -> CGRect? {
        legs.filter { $0.kind == .setUp }.compactMap { leg in
            leg.tool.map { CompanionProp(tool: $0, foot: leg.from, height: leg.rise, toward: leg.toward, readyFor: 0).frame(side: side) }
        }.reduce(nil) { $0?.union($1) ?? $1 }
    }
}
