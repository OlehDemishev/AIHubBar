import CoreGraphics
import Foundation

// Walks that leave or reach a window's top edge (docs/specs/SPEC-companion-life.md §4.В): along the edge to its end
// and a jump down; along the floor to the window's side, a climb up it — by a ladder or a grapnel's rope
// (`CompanionTool`) — and a step onto the top; in front of the window where there is no side to climb. Those that fly go straight, «Пиксель» goes far in pixels, as on the floor.
extension CompanionWalk {
    /// How fast it climbs, points a second, and the longest a climb takes.
    static let climbSpeed: CGFloat = 170
    static let longestClimb: TimeInterval = 3.5

    /// From `from` to `to`. `off` — the perch it stands on now, `onto` — the perch it goes to (nil: the floor, or a
    /// place in the air it jumps to, as `plan(from:to:floor:gait:)`). `side` — the figure's size; `reach` — the
    /// origins' x it may have on this screen.
    static func plan(from: CGPoint, to: CGPoint, floor: CGFloat, gait: CompanionGait, off: CompanionPerch?, onto: CompanionPerch?,
                     side: CGFloat, reach: ClosedRange<CGFloat>) -> CompanionWalk {
        guard off != nil || onto != nil else { return plan(from: from, to: to, floor: floor, gait: gait) }
        let distance = hypot(to.x - from.x, to.y - from.y)
        guard distance >= 1 else { return CompanionWalk(gait: gait, legs: []) }
        if gait == .fly {
            let time = min(max(Double(distance / gait.speed), 0.6), longest)
            return CompanionWalk(gait: gait, legs: [Leg(kind: .step, from: from, to: to, duration: time)])
        }
        if gait == .run, distance > scatterBeyond {
            return CompanionWalk(gait: gait, legs: [Leg(kind: .scatter, from: from, to: to, duration: 0.9)])
        }
        // Along the same edge: just steps.
        if let off, let onto, off == onto {
            return CompanionWalk(gait: gait, legs: [step(from: from, to: to, gait: gait)])
        }
        var legs: [Leg] = []
        var here = from
        if let off {
            // To the end of the edge nearer to where it goes, and off it.
            let right = to.x >= from.x
            let end = CGPoint(x: right ? off.x.upperBound : off.x.lowerBound, y: off.y)
            if abs(end.x - here.x) >= 1 { legs.append(step(from: here, to: end, gait: gait)) }
            // Where the edge ends at the window's side, it climbs down that side: over the corner onto its hands and
            // down to the floor. Where the edge ends in the open (another window covers the rest), it jumps.
            let wallX = right ? off.right - side * 0.38 : off.left - side * 0.62
            let atSide = right ? abs(off.x.upperBound + side - off.right) < 2 : abs(off.x.lowerBound - off.left) < 2
            let hands = CGPoint(x: wallX, y: off.y - side * 0.3)
            if atSide, reach.contains(wallX), hands.y - floor > side * 0.25 {
                let toward: CGFloat = right ? -1 : 1
                legs.append(Leg(kind: .mantle, from: end, to: hands, duration: mantleTime, toward: toward, descends: true))
                let foot = CGPoint(x: wallX, y: floor)
                let time = min(Double((hands.y - floor) / descentSpeed), longestClimb)
                legs.append(Leg(kind: .climb, from: hands, to: foot, duration: max(time, 0.3), toward: toward, descends: true))
                here = foot
            } else {
                let landing = CGPoint(x: min(max(end.x + (right ? leap : -leap), reach.lowerBound), reach.upperBound), y: floor)
                legs.append(Leg(kind: .air, from: end, to: landing, duration: airTime(from: end, to: landing, rise: 12), rise: 12))
                here = landing
            }
        }
        guard let onto else {
            // The rest as on the floor: along it, and a jump up to a place above it.
            let rest = plan(from: here, to: to, floor: floor, gait: gait)
            return CompanionWalk(gait: gait, legs: legs + rest.legs)
        }
        // The window's sides it can climb: where the edge it will stand on begins at the side, and it stays on screen.
        let leftWall = onto.left - side * 0.62, rightWall = onto.right - side * 0.38
        var walls: [(x: CGFloat, top: CGFloat, toward: CGFloat)] = []
        if abs(onto.x.lowerBound - onto.left) < 2, reach.contains(leftWall) { walls.append((leftWall, onto.x.lowerBound, 1)) }
        if abs(onto.x.upperBound + side - onto.right) < 2, reach.contains(rightWall) { walls.append((rightWall, onto.x.upperBound, -1)) }
        if let wall = walls.min(by: { abs($0.x - here.x) < abs($1.x - here.x) }) {
            let rest = plan(from: here, to: CGPoint(x: wall.x, y: floor), floor: floor, gait: gait)
            legs += rest.legs
            let foot = CGPoint(x: wall.x, y: floor), hands = CGPoint(x: wall.x, y: onto.y - side * 0.3)
            if hands.y > foot.y {
                legs += climb(from: foot, to: hands, toward: wall.toward, height: onto.y - floor, side: side)
            }
            let top = CGPoint(x: wall.top, y: onto.y)
            // Over the corner: it pulls itself up by the edge and steps onto the top.
            legs.append(Leg(kind: .mantle, from: legs.last?.to ?? foot, to: top, duration: mantleTime, toward: wall.toward))
            if abs(to.x - top.x) >= 1 { legs.append(step(from: top, to: to, gait: gait)) }
        } else if CompanionTool.pick(height: onto.y - floor, side: side) != nil {
            // No side to climb: under the spot, a tool against the edge in front of the window, up it and onto the edge.
            let foot = CGPoint(x: min(max(to.x, reach.lowerBound), reach.upperBound), y: floor)
            let rest = plan(from: here, to: foot, floor: floor, gait: gait)
            legs += rest.legs
            let hands = CGPoint(x: foot.x, y: onto.y - side * 0.3)
            legs += climb(from: foot, to: hands, toward: 0, height: onto.y - floor, side: side)
            legs.append(Leg(kind: .mantle, from: hands, to: to, duration: mantleTime, toward: 0))
        } else {
            // A low edge with no side to climb: under the spot along the floor, and a leap up onto it.
            let direction: CGFloat = to.x >= here.x ? 1 : -1
            let under = CGPoint(x: min(max(to.x - direction * leap, reach.lowerBound), reach.upperBound), y: floor)
            let rest = plan(from: here, to: under, floor: floor, gait: gait)
            legs += rest.legs
            legs.append(Leg(kind: .air, from: under, to: to, duration: airTime(from: under, to: to, rise: 30), rise: 30))
        }
        return CompanionWalk(gait: gait, legs: legs)
    }

    /// A screen's floor and the origins' x Lumen may have on it.
    struct Ground: Equatable, Sendable {
        var floor: CGFloat
        var reach: ClosedRange<CGFloat>

        func clamp(_ x: CGFloat) -> CGFloat { min(max(x, reach.lowerBound), reach.upperBound) }
    }

    /// To a spot on another screen (§12, stage 12): down to this screen's floor, into the elevator there, out of
    /// another on that screen's floor right where the rest of the way begins — at the foot of the window's side it
    /// climbs, or under the spot — and on as on that screen. Every figure that walks rides, whatever the distance;
    /// those that fly go straight, «Пиксель» goes in pixels. `off` — the perch it stands on now, on this screen;
    /// `onto` — the perch it goes to, on the other.
    static func plan(from: CGPoint, to: CGPoint, gait: CompanionGait, off: CompanionPerch?, onto: CompanionPerch?, side: CGFloat,
                     here start: Ground, there: Ground) -> CompanionWalk {
        let distance = hypot(to.x - from.x, to.y - from.y)
        guard distance >= 1 else { return CompanionWalk(gait: gait, legs: []) }
        if gait == .fly {
            let time = min(max(Double(distance / gait.speed), 0.6), longest)
            return CompanionWalk(gait: gait, legs: [Leg(kind: .step, from: from, to: to, duration: time)])
        }
        if gait == .run {
            return CompanionWalk(gait: gait, legs: [Leg(kind: .scatter, from: from, to: to, duration: 0.9)])
        }
        var legs: [Leg] = []
        var here = from
        if let off {
            // To the end of the edge nearer to where it goes, and off it.
            let right = to.x >= from.x
            let end = CGPoint(x: right ? off.x.upperBound : off.x.lowerBound, y: off.y)
            if abs(end.x - here.x) >= 1 { legs.append(step(from: here, to: end, gait: gait)) }
            let landing = CGPoint(x: start.clamp(end.x + (right ? leap : -leap)), y: start.floor)
            legs.append(Leg(kind: .air, from: end, to: landing, duration: airTime(from: end, to: landing, rise: 12), rise: 12))
            here = landing
        } else if abs(from.y - start.floor) > 1 {
            let landing = CGPoint(x: start.clamp(from.x), y: start.floor)
            legs.append(Leg(kind: .air, from: from, to: landing, duration: airTime(from: from, to: landing, rise: 14), rise: 14))
            here = landing
        }
        // The rest as on that screen, from under the spot — without the way along its floor: the cabin comes down
        // right where the climb or the jump begins.
        let under = CGPoint(x: there.clamp(to.x), y: there.floor)
        var rest = plan(from: under, to: to, floor: there.floor, gait: gait, off: nil, onto: onto, side: side, reach: there.reach).legs
        while let first = rest.first, first.kind == .step || first.kind == .board || first.kind == .alight { rest.removeFirst() }
        let entry = rest.first?.from ?? under
        legs.append(Leg(kind: .board, from: here, to: here, duration: CompanionRide.boarding))
        legs.append(Leg(kind: .alight, from: entry, to: entry, duration: CompanionRide.alighting))
        return CompanionWalk(gait: gait, legs: legs + rest)
    }

    /// Where a stroll to another screen ends: on its floor, between a quarter and three quarters of its width —
    /// `chance` 0…1 picks where; nil where the screen has no room for it.
    static func spot(on visible: CGRect, side: CGFloat, chance: Double) -> CGPoint? {
        let room = visible.width - side
        guard room >= side * 2 else { return nil }
        let share = 0.25 + 0.5 * min(max(chance, 0), 1)
        return CGPoint(x: (visible.minX + room * share).rounded(), y: visible.minY)
    }

    /// A fall (§4.В): the window it stood on went away — down to the floor with a tumble.
    static func fall(from: CGPoint, floor: CGFloat, gait: CompanionGait) -> CompanionWalk {
        guard from.y > floor + 1 else { return CompanionWalk(gait: gait, legs: []) }
        let landing = CGPoint(x: from.x, y: floor)
        let time = min(max(Double(((from.y - floor) * 2 / 2600).squareRoot()), 0.3), 1.0)
        return CompanionWalk(gait: gait, legs: [Leg(kind: .air, from: from, to: landing, duration: time, tumbles: true)])
    }

    private static func step(from: CGPoint, to: CGPoint, gait: CompanionGait) -> Leg {
        Leg(kind: .step, from: from, to: to, duration: min(max(Double(abs(to.x - from.x) / gait.speed), 0.2), longest))
    }
}
