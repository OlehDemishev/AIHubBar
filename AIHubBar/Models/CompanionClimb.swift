import CoreGraphics
import Foundation

// Walks that leave or reach a window's top edge (docs/specs/SPEC-companion-life.md §4.В): along the edge to its end
// and a jump down; along the floor to the window's side, a climb up it and a step onto the top — or a leap where
// there is no side to climb. Those that fly go straight, «Пиксель» goes far in pixels, as on the floor.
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
            let landing = CGPoint(x: min(max(end.x + (right ? leap : -leap), reach.lowerBound), reach.upperBound), y: floor)
            legs.append(Leg(kind: .air, from: end, to: landing, duration: airTime(from: end, to: landing, rise: 12), rise: 12))
            here = landing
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
                let time = min(Double((hands.y - foot.y) / climbSpeed), longestClimb)
                legs.append(Leg(kind: .climb, from: foot, to: hands, duration: max(time, 0.3), toward: wall.toward))
            }
            let top = CGPoint(x: wall.top, y: onto.y)
            legs.append(Leg(kind: .air, from: legs.last?.to ?? foot, to: top, duration: 0.32, rise: 10))
            if abs(to.x - top.x) >= 1 { legs.append(step(from: top, to: to, gait: gait)) }
        } else {
            // No side to climb: under the spot along the floor, and a leap up onto it.
            let direction: CGFloat = to.x >= here.x ? 1 : -1
            let under = CGPoint(x: min(max(to.x - direction * leap, reach.lowerBound), reach.upperBound), y: floor)
            let rest = plan(from: here, to: under, floor: floor, gait: gait)
            legs += rest.legs
            legs.append(Leg(kind: .air, from: under, to: to, duration: airTime(from: under, to: to, rise: 30), rise: 30))
        }
        return CompanionWalk(gait: gait, legs: legs)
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
