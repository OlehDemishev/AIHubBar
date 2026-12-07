import CoreGraphics
import Foundation

/// One of the skeleton's actions (docs/specs/SPEC-companion-life.md §3, §4): a few seconds of moves over the mood's
/// pose, worked out from the time since it started, so it is exact and testable and stops with the window. Each eases
/// in and out, so it starts and ends on the mood's own pose.
enum FigureAction: String, CaseIterable, Sendable {
    // §4.А — on the spot, between things.
    case stretch, yawn, lookAround, scratchHead, checkWatch, tapFoot, wave
    // §4.Б — a jump on the spot: a crouch, the arc, a squash on landing; a somersault when glad.
    case jump, somersault
    // §4.Д — the glass and the pointer.
    case knock, drawOnGlass, highFive, dodge
    // §8 — while it talks and thinks.
    case nod, tiltHead, handsUp, countFingers, sideStep
    // §4.Е — a file dropped on it.
    case digest
    // §4.З — each its own: «Официант» bows, brings its cup, wipes the glass; «Ретро» shows static.
    case bow, offerCup, wipe, staticNoise
    // §4.В — on a window's top edge: leaning over it as if reading what the agent does inside.
    case peer
    // §4.З — «Пиксель» glad: a jump in eight-bit style — in steps, not smoothly — with sparks around it.
    case bitJump

    var duration: TimeInterval {
        switch self {
        case .stretch: 2.6
        case .yawn: 2.2
        case .lookAround: 3.2
        case .scratchHead: 2.4
        case .checkWatch: 2.2
        case .tapFoot: 2.4
        case .wave: 2.0
        case .jump: 1.1
        case .somersault: 1.4
        case .knock: 1.8
        case .drawOnGlass: 3.4
        case .highFive: 1.0
        case .dodge: 0.7
        case .nod: 0.9
        case .tiltHead: 1.6
        case .handsUp: 1.3
        case .countFingers: 2.4
        case .sideStep: 1.8
        case .digest: 1.6
        case .bow: 1.5
        case .offerCup: 3.0
        case .wipe: 2.6
        case .staticNoise: 1.4
        case .peer: 3.2
        case .bitJump: 1.3
        }
    }

    /// The knocks on the glass, in seconds from the start: the view draws a ripple at each (`knock`).
    static let knocks: [TimeInterval] = [0.55, 0.85, 1.15]

    /// The pose at `t` seconds from the start, over `pose`; outside the action's time, `pose` itself.
    func apply(to pose: FigurePose, at t: TimeInterval) -> FigurePose {
        guard t >= 0, t < duration else { return pose }
        var p = pose
        let d = duration
        // Eased in over the first quarter second and out over the last third.
        let w = Self.smooth(min(t / 0.25, 1)) * Self.smooth(min((d - t) / 0.3, 1))
        let k = t / d
        func wave(_ period: Double) -> CGFloat { CGFloat(sin(t / period * 2 * .pi)) }
        switch self {
        case .stretch:
            p.leftRaise += 2.3 * w
            p.rightRaise += 2.3 * w
            p.lean -= 0.12 * w
            p.squash *= 1 + 0.06 * w
            p.headPitch -= 0.15 * w
            p.eyeOpen = min(p.eyeOpen, 1 - 0.5 * w)
        case .yawn:
            p.headPitch -= 0.3 * w
            p.eyeOpen = min(p.eyeOpen, 1 - 0.85 * w)
            p.rightRaise += 0.9 * w
            p.rightSwing += 0.9 * w
            p.rightBend += 1.5 * w
        case .lookAround:
            p.headYaw += 0.55 * w * wave(1.6)
            p.headPitch -= 0.05 * w
        case .scratchHead:
            p.rightRaise += 2.3 * w
            p.rightSwing += 0.3 * w
            // The forearm does the scratching.
            p.rightBend += (0.9 + 0.3 * wave(0.33)) * w
            p.headRoll += 0.15 * w
            p.eyeOpen = min(p.eyeOpen, 1 - 0.3 * w)
        case .checkWatch:
            p.leftSwing += 0.7 * w
            p.leftRaise += 0.25 * w
            p.leftBend += 1.3 * w
            p.headPitch += 0.2 * w
            p.headYaw -= 0.25 * w
        case .tapFoot:
            p.rightLeg += 0.25 * w * max(0, wave(0.4))
            p.roll += 0.02 * w * wave(0.8)
        case .wave:
            // The arm up and out, the forearm waving from the elbow.
            p.rightRaise += (2.2 + 0.12 * wave(0.45)) * w
            p.rightBend += (0.35 + 0.35 * wave(0.45)) * w
            p.headRoll -= 0.08 * w
            p.eyeOpen = max(p.eyeOpen, w)
        case .jump:
            jump(&p, t: t, height: 0.3, flip: false)
        case .somersault:
            jump(&p, t: t, height: 0.42, flip: true)
        case .knock:
            p.lean += 0.18 * w
            let tap = Self.knocks.map { max(0, 1 - abs(t - $0) / 0.12) }.max() ?? 0
            // The elbow back, the forearm knocking.
            p.rightSwing += (0.9 + 0.2 * CGFloat(tap)) * w
            p.rightBend += (1.1 - 0.7 * CGFloat(tap)) * w
            p.rightRaise += 0.3 * w
            p.headPitch -= 0.06 * w
        case .drawOnGlass:
            p.lean += 0.15 * w
            p.rightSwing += 1.3 * w
            p.rightRaise += (0.4 + 0.3 * wave(0.8)) * w
            p.headPitch += 0.05 * w
        case .highFive:
            p.rightRaise += 2.6 * w
            p.rightSwing += 0.4 * w
            p.squash *= 1 - 0.05 * CGFloat(max(0, sin(k * .pi * 2)))
            p.eyeOpen = max(p.eyeOpen, 1 + 0.1 * w)
        case .dodge:
            let s = CGFloat(sin(k * .pi))
            p.dx += 0.18 * s
            p.jump += 0.1 * s
            p.roll -= 0.15 * s
        case .nod:
            p.headPitch += 0.16 * CGFloat(max(0, sin(t / 0.45 * 2 * .pi))) * w
        case .tiltHead:
            p.headRoll += 0.22 * w
            p.rightRaise += 0.7 * w
            p.rightSwing += 0.5 * w
        case .handsUp:
            p.leftRaise += 2.4 * w
            p.rightRaise += 2.4 * w
            p.jump += 0.04 * w * max(0, wave(0.65))
            p.eyeOpen = max(p.eyeOpen, 1 + 0.1 * w)
        case .countFingers:
            p.rightSwing += 0.6 * w
            p.rightBend += 1.0 * w
            p.rightRaise += (0.5 + 0.15 * max(0, wave(0.8))) * w
            p.headPitch += 0.08 * w
        case .sideStep:
            p.dx += 0.16 * CGFloat(sin(k * .pi))
            p.leftLeg += 0.3 * w * wave(0.6)
            p.rightLeg -= 0.3 * w * wave(0.6)
            p.roll += 0.03 * w * wave(0.6)
        case .digest:
            p.squash *= 1 + 0.08 * w * wave(0.4)
            p.eyeOpen = min(p.eyeOpen, 1 - 0.5 * w)
            p.glow *= 1 + 0.3 * w
        case .bow:
            let s = CGFloat(sin(k * .pi))
            p.lean += 0.55 * s
            p.headPitch += 0.2 * s
        case .offerCup:
            p.extra += 0.9 * w
            p.lean += 0.08 * w
            p.bodyYaw -= 0.2 * w
            p.eyeOpen = max(p.eyeOpen, w)
        case .wipe:
            p.leftSwing += 1.3 * w
            p.leftRaise += (0.6 + 0.5 * wave(0.66)) * w
            p.headYaw -= 0.1 * w
        case .peer:
            p.lean += 0.42 * w
            p.headPitch += (0.4 + 0.06 * wave(1.1)) * w
            p.headYaw += 0.18 * w * wave(1.6)
            p.leftSwing += 0.5 * w
            p.rightSwing += 0.5 * w
        case .bitJump:
            // An old game's jump: the time goes in twelfths of a second and the height in steps, twice up and down.
            let step = floor(t * 12) / 12
            let arc = abs(sin(step / d * 2 * .pi))
            p.jump += (0.42 * arc * 5).rounded() / 5 * CGFloat(w > 0 ? 1 : 0)
            let up: CGFloat = arc > 0.3 ? 1 : 0
            p.leftRaise += 1.6 * up
            p.rightRaise += 1.6 * up
            p.leftLeg += 0.3 * up
            p.rightLeg -= 0.3 * up
            p.eyeOpen = max(p.eyeOpen, w)
        case .staticNoise:
            // The screen's static: the eyes flicker as by chance, the head shakes a little.
            let noise = CGFloat(abs(sin(floor(t * 24) * 91.7) * 437.5).truncatingRemainder(dividingBy: 1))
            p.eyeGlow *= 1 - w + w * (0.2 + 0.8 * noise)
            p.headRoll += 0.04 * w * wave(0.09)
        }
        return p
    }

    /// A jump: a crouch, up in an arc (turning over once if `flip`), a squash on landing, standing again.
    private func jump(_ p: inout FigurePose, t: TimeInterval, height: CGFloat, flip: Bool) {
        let d = duration
        let crouch = 0.18 * d, up = 0.72 * d, land = 0.88 * d
        if t < crouch {
            p.squash *= 1 - 0.16 * CGFloat(Self.smooth(t / crouch))
        } else if t < up {
            let k = (t - crouch) / (up - crouch)
            p.jump += height * CGFloat(sin(k * .pi))
            p.squash *= 1.06
            p.leftRaise += 0.9
            p.rightRaise += 0.9
            p.leftLeg += 0.25
            p.rightLeg += 0.25
            if flip {
                // A turn over round its middle, not its feet: the middle is kept where it was.
                let angle = CGFloat(Self.smooth(k)) * 2 * .pi, middle: CGFloat = 0.55
                p.lean -= angle
                p.jump += middle * (1 - cos(angle))
                p.dz -= middle * sin(-angle)
            }
        } else if t < land {
            p.squash *= 1 - 0.14 * CGFloat(sin((t - up) / (land - up) * .pi))
        }
    }

    static func smooth(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        return x * x * (3 - 2 * x)
    }

    // MARK: - Choosing

    /// Between things (§4.А): what it may do by itself in a mood; nothing while it sleeps or is spoken to.
    static func idle(mood: CompanionMood, figure: CompanionFigure) -> [FigureAction] {
        let own: [FigureAction] = switch figure {
        case .waiter: [.wipe]
        default: []
        }
        return switch mood {
        case .bored: [.stretch, .yawn, .lookAround, .scratchHead, .checkWatch, .tapFoot, .drawOnGlass] + own
        case .working: [.lookAround, .scratchHead, .checkWatch, .stretch] + own
        case .waiting: [.tapFoot, .checkWatch, .lookAround]
        case .stuck: figure == .retro ? [.staticNoise, .scratchHead] : [.scratchHead, .lookAround]
        case .sweating, .hungry: [.lookAround, .yawn]
        case .calling: [.knock]
        case .sleeping, .listening, .speaking, .thinking, .eating, .happy: []
        }
    }

    /// Glad (a task done): a jump; «Пиксель» jumps in eight-bit style, now and then (`chance` over two thirds) turns a
    /// somersault; «Официант» bows.
    static func cheer(figure: CompanionFigure, chance: Double = 0) -> FigureAction {
        switch figure {
        case .pixel: chance > 0.66 ? .somersault : .bitJump
        case .waiter: .bow
        default: .jump
        }
    }

    /// The sparks of «Пиксель»'s jump: each flies out from its middle and fades. `index` of `sparks`, `t` — seconds
    /// into the jump; nil while that spark is not seen. The offset is in the figure's sizes, y upwards.
    static let sparks = 10
    static func spark(_ index: Int, at t: TimeInterval) -> (offset: CGPoint, fade: Double)? {
        // Two bursts, one at the top of each jump.
        let burst = index % 2 == 0 ? 0.28 : 0.92
        let k = (t - burst) / 0.45
        guard k > 0, k < 1 else { return nil }
        let angle = Double(index) / Double(sparks) * 2 * .pi + 0.4
        // In steps, as the jump.
        let far = (0.25 + 0.4 * k) * 8
        let reach = far.rounded() / 8
        return (CGPoint(x: cos(angle) * reach, y: sin(angle) * reach * 0.8 + 0.25), 1 - k)
    }

    /// A gesture for what it is about to say (§8): a question — the head tilted, a palm open; an exclamation — hands up;
    /// a list — counting on its fingers; a long answer — a step to the side and back.
    static func gesture(for answer: String) -> FigureAction {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(whereSeparator: \.isNewline)
        let listed = lines.filter { line in
            let start = line.trimmingCharacters(in: .whitespaces)
            return start.hasPrefix("-") || start.hasPrefix("•") || start.first?.isNumber == true
        }
        if listed.count >= 2 { return .countFingers }
        let first = text.prefix { !".!?\n".contains($0) }
        let mark = text.dropFirst(first.count).first
        if mark == "?" { return .tiltHead }
        if mark == "!" { return .handsUp }
        return text.count > 220 ? .sideStep : .nod
    }
}

/// The action being played and when it started.
struct FigureActionState: Equatable, Sendable {
    var action: FigureAction
    var started: Date

    func elapsed(at time: Date) -> TimeInterval { time.timeIntervalSince(started) }
    func isOver(at time: Date) -> Bool { elapsed(at: time) >= action.duration }
}
