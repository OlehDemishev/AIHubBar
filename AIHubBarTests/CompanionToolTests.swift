import CoreGraphics
import Foundation
import Testing
@testable import AIHubBar

/// Things to climb with (docs/specs/SPEC-companion-life.md §12, stage 8).
struct CompanionToolTests {
    private let side: CGFloat = 100

    @Test func aLadderForWhatIsLowAGrapnelForWhatIsHigh() {
        #expect(CompanionTool.pick(height: 40, side: side) == nil, "a low edge is pulled up onto")
        #expect(CompanionTool.pick(height: 60, side: side) == .ladder)
        #expect(CompanionTool.pick(height: 220, side: side) == .ladder)
        #expect(CompanionTool.pick(height: 221, side: side) == .grapnel)
        #expect(CompanionTool.pick(height: 900, side: side) == .grapnel)
        #expect(CompanionTool.pick(height: 900, side: 0) == nil)
        #expect(CompanionTool.grapnel.setUp > CompanionTool.ladder.setUp)
    }

    @Test func theLadderIsStoodUpFromTheFloor() {
        func ladder(_ t: TimeInterval) -> CompanionProp { CompanionProp(tool: .ladder, foot: .zero, height: 200, toward: 1, readyFor: t) }
        #expect(ladder(0).up == 0 && ladder(CompanionTool.ladder.setUp).up == 1)
        let rising = stride(from: 0.0, through: 1.0, by: 0.05).map { ladder($0).up }
        #expect(zip(rising, rising.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(ladder(0.5).whirl == nil && ladder(0.5).tug == 0)
    }

    @Test func theGrapnelIsWhirledThrownAndTugged() {
        func hook(_ t: TimeInterval) -> CompanionProp { CompanionProp(tool: .grapnel, foot: .zero, height: 500, toward: 1, readyFor: t) }
        #expect(hook(0).whirl == 0 && hook(0).up == 0)
        let turns = stride(from: 0.0, to: CompanionProp.whirling, by: 0.05).compactMap { hook($0).whirl }
        #expect(turns.count == 20 && zip(turns, turns.dropFirst()).allSatisfy { $0 < $1 } && (turns.last ?? 0) > 2)
        #expect(hook(CompanionProp.whirling).whirl == nil, "let go")
        #expect(hook(1.2).up > 0.5 && hook(1.2).up < 1, "fast at first")
        #expect(hook(CompanionProp.landed).up == 1 && hook(CompanionProp.landed).tug == 0)
        let tugs = stride(from: CompanionProp.landed, through: CompanionTool.grapnel.setUp, by: 0.02).map { hook($0).tug }
        #expect((tugs.max() ?? 0) > 0.3 && (tugs.min() ?? 0) < -0.2)
        #expect(hook(CompanionTool.grapnel.setUp).tug == 0, "still before the climb")
    }

    @Test func theHookGoesFromTheHandToTheEdge() {
        var prop = CompanionProp(tool: .grapnel, foot: CGPoint(x: 300, y: 70), height: 500, toward: -1, readyFor: 0.5)
        let hand = prop.hand(side: side)
        #expect(hand.x < prop.middle(side: side), "the hand on the wall's side")
        let whirled = prop.hook(side: side)
        #expect(hypot(whirled.x - hand.x, whirled.y - hand.y) < side * 0.25)
        prop = CompanionProp(tool: .grapnel, foot: CGPoint(x: 300, y: 70), height: 500, toward: -1, readyFor: CompanionProp.landed)
        let caught = prop.hook(side: side)
        #expect(caught.x == prop.middle(side: side) && abs(caught.y - prop.edge(side: side)) < side * 0.1)
        #expect(prop.edge(side: side) - prop.ground(side: side) == 500)
        // On its way it is over the straight line: an arc.
        prop = CompanionProp(tool: .grapnel, foot: CGPoint(x: 300, y: 70), height: 500, toward: -1, readyFor: 1.1)
        let k = CGFloat(prop.up), flying = prop.hook(side: side)
        #expect(flying.y > hand.y + (caught.y - hand.y) * k)
        // The window it is drawn in holds the floor, the edge and the whirl.
        let frame = prop.frame(side: side)
        #expect(frame.minY == 70 && frame.maxY > prop.edge(side: side) && frame.contains(whirled) && frame.contains(hand))
    }

    @Test func theWalkKeepsItsToolFromTheSetUpUntilJustAfterTheClimb() {
        let perch = CompanionPerch(window: 1, y: 600, x: 400...900, left: 400, right: 1000)
        let walk = CompanionWalk.plan(from: CGPoint(x: 100, y: 70), to: CGPoint(x: 600, y: 600), floor: 70, gait: .waddle, off: nil,
                                      onto: perch, side: side, reach: 0...1500)
        #expect(walk.usesTools)
        let step = walk.legs[0].duration, ready = walk.legs[1].duration, climb = walk.legs[2].duration
        #expect(walk.prop(at: step - 0.1) == nil, "not while it walks there")
        let whirling = walk.prop(at: step + 0.5)
        #expect(whirling?.tool == .grapnel && whirling?.whirl != nil && whirling?.away == 0)
        #expect(whirling?.foot == walk.legs[1].from && whirling?.height == 530 && whirling?.toward == 1)
        // The pose and the prop go by the same clock.
        let moment = walk.moment(at: step + 0.5)
        #expect(moment.kind == .setUp && moment.tool == .grapnel && moment.facing == 1 && moment.origin == walk.legs[1].from)
        let climbing = walk.prop(at: step + ready + climb / 2)
        #expect(climbing?.up == 1 && climbing?.whirl == nil && climbing?.away == 0)
        let going = walk.prop(at: step + ready + climb + CompanionProp.awayTime / 2)
        #expect((going?.away ?? 0) > 0.3 && (going?.away ?? 1) < 0.7)
        #expect(walk.prop(at: step + ready + climb + CompanionProp.awayTime + 0.01) == nil)
        #expect(walk.propFrame(side: side) == whirling?.frame(side: side))
        // A walk along the floor has none.
        let floor = CompanionWalk.plan(from: CGPoint(x: 100, y: 70), to: CGPoint(x: 400, y: 70), floor: 70, gait: .waddle)
        #expect(!floor.usesTools && floor.propFrame(side: side) == nil && floor.prop(at: 0.5) == nil)
    }

    @Test func aLowEdgeIsClimbedByTheLadderSlower() {
        let legs = CompanionWalk.climb(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 150), toward: 1, height: 180, side: side)
        #expect(legs.map(\.kind) == [.setUp, .climb] && legs.allSatisfy { $0.tool == .ladder })
        #expect(abs(legs[1].duration - 150 / 125) < 1e-9)
        let bare = CompanionWalk.climb(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 20), toward: 1, height: 50, side: side)
        #expect(bare.map(\.kind) == [.climb] && bare[0].tool == nil)
    }

    @Test func thePosesOfGettingReadyAndClimbing() {
        let rest = FigurePose(mood: .working, time: 1)
        // The ladder: turned to the wall, both hands pushing it up.
        let pushing = FigureGait.ready(rest, tool: .ladder, time: 0.6, toward: 1)
        #expect(pushing.leftRaise > 1 && pushing.rightRaise > 1 && pushing.bodyYaw > rest.bodyYaw + 1)
        // The grapnel: the hand on the wall's side whirls over its head, the other waits; then both on the rope.
        let whirlRight = FigureGait.ready(rest, tool: .grapnel, time: 0.5, toward: 1)
        #expect(whirlRight.rightRaise > 1.8 && whirlRight.leftRaise == rest.leftRaise && whirlRight.headPitch < rest.headPitch)
        let whirlLeft = FigureGait.ready(rest, tool: .grapnel, time: 0.5, toward: -1)
        #expect(whirlLeft.leftRaise > 1.8 && whirlLeft.rightRaise == rest.rightRaise)
        let swings = stride(from: 0.0, to: 1.0, by: 0.03).map { FigureGait.ready(rest, tool: .grapnel, time: $0, toward: 1).rightSwing }
        #expect((swings.max() ?? 0) > 0.3 && (swings.min() ?? 0) < -0.3)
        let tugging = FigureGait.ready(rest, tool: .grapnel, time: CompanionTool.grapnel.setUp, toward: 1)
        #expect(tugging.leftRaise > 2 && tugging.rightRaise > 2 && abs(tugging.bodyYaw - rest.bodyYaw - FigureGait.wallYaw(1)) < 1e-6)
        #expect(FigureGait.ready(rest, tool: nil, time: 0.5, toward: 1) == rest)
        // In front of a window its back is to us.
        #expect(FigureGait.wallYaw(0) == .pi && FigureGait.wallYaw(-1) < 0)
        // Up the ladder the hands go in turn at its shoulders; up the rope both are over its head and the legs hold on.
        func climb(_ tool: CompanionTool?, _ t: TimeInterval) -> FigurePose {
            FigureGait.apply(to: rest, moment: CompanionWalk.Moment(origin: .zero, kind: .climb, facing: 0, progress: 0.5, time: t, tool: tool), gait: .waddle)
        }
        let ladder = stride(from: 0.0, to: 1.2, by: 0.03).map { climb(.ladder, $0) }
        #expect(ladder.allSatisfy { abs($0.bodyYaw - rest.bodyYaw - .pi) < 1e-6 })
        #expect((ladder.map(\.leftLeg).max() ?? 0) > 0.4 && (ladder.map(\.leftLeg).min() ?? 0) < -0.4)
        let rope = stride(from: 0.0, to: 1.2, by: 0.03).map { climb(.grapnel, $0) }
        #expect(rope.allSatisfy { $0.leftRaise > 2.2 && $0.rightRaise > 2.2 && $0.leftLeg > rest.leftLeg && $0.rightLeg > rest.rightLeg })
        #expect(climb(nil, 0.4).leftRaise > 1.4)
    }
}
