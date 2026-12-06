import CoreGraphics
import Foundation
import Testing
@testable import AIHubBar

/// Walking (docs/specs/SPEC-companion-life.md §4.Б, §4.Е, §10).
struct CompanionWalkTests {
    private let floor: CGFloat = 70

    @Test func byDefaultItWalksByItselfNowAndThenAndComesBack() throws {
        let settings = CompanionSettings()
        #expect(settings.wander == .lively)
        #expect(settings.pace == .sometimes)
        #expect(settings.returnsHome && settings.quietWhileTyping)
        #expect(settings.knocks && settings.drawsOnGlass && settings.followsPointer && settings.givesHighFive && settings.wavesBack && settings.gestures)
        // Settings saved before walking keep the defaults; a choice is kept.
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"figure":"retro"}"#.utf8))
        #expect(old.wander == .lively && old.returnsHome)
        var calm = CompanionSettings()
        calm.wander = .calm
        calm.pace = .often
        calm.returnsHome = false
        calm.followsPointer = false
        let kept = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(calm))
        #expect(kept.wander == .calm && kept.pace == .often && !kept.returnsHome && !kept.followsPointer)
    }

    @Test func thePaceIsMinutesGiveOrTakeAThird() {
        #expect(abs(CompanionWalkPace.sometimes.wait(chance: 0.5) - 5 * 60) < 0.001)
        #expect(abs(CompanionWalkPace.often.wait(chance: 0) - 2 * 60 * 0.7) < 0.001)
        #expect(abs(CompanionWalkPace.rarely.wait(chance: 1) - 15 * 60 * 1.3) < 0.001)
        #expect(CompanionWalkPace.often.wait(chance: 7) == CompanionWalkPace.often.wait(chance: 1), "the chance is kept to 0…1")
        #expect(Set(CompanionWander.allCases.map(\.title)).count == 3)
        #expect(Set(CompanionWalkPace.allCases.map(\.title)).count == 3)
    }

    @Test func eachFigureGetsAboutItsOwnWay() {
        #expect(CompanionGait(figure: .retro) == .waddle)
        #expect(CompanionGait(figure: .waiter) == .fly)
        #expect(CompanionGait(figure: .spark) == .fly)
        #expect(CompanionGait(figure: .pixel) == .run)
        #expect(CompanionGait(figure: .glyph) == .hop)
        #expect(CompanionGait.run.speed > CompanionGait.waddle.speed)
    }

    @Test func fromItsPlaceItJumpsDownWalksAndStopsOnTheFloor() {
        let from = CGPoint(x: 1000, y: floor + 24), to = CGPoint(x: 400, y: floor)
        let walk = CompanionWalk.plan(from: from, to: to, floor: floor, gait: .waddle)
        #expect(walk.legs.map(\.kind) == [.air, .step])
        #expect(walk.start == from && walk.end == to)
        #expect(walk.moment(at: 0).origin == from)
        #expect(walk.moment(at: walk.duration + 5).origin == to, "after the walk it stands at its end")
        let middle = walk.moment(at: walk.duration / 2)
        #expect(middle.kind == .step && middle.facing == -1)
        #expect(middle.origin.y == floor, "on the floor it keeps to the floor")
        #expect(middle.origin.x < from.x && middle.origin.x > to.x)
        // Just after the jump it has landed.
        let landed = walk.moment(at: walk.legs[0].duration + 0.05)
        #expect(landed.landed.map { abs($0 - 0.05) < 1e-9 } == true)
    }

    @Test func backToItsPlaceItJumpsUpAtTheEnd() {
        let walk = CompanionWalk.plan(from: CGPoint(x: 400, y: floor), to: CGPoint(x: 1000, y: floor + 24), floor: floor, gait: .waddle)
        #expect(walk.legs.map(\.kind) == [.step, .air])
        let jump = walk.legs[1]
        let top = stride(from: 0.0, through: jump.duration, by: 0.01).map { walk.moment(at: walk.legs[0].duration + $0).origin.y }.max() ?? 0
        #expect(top > floor + 24, "the arc rises over where it lands")
        #expect(walk.moment(at: 0.2).facing == 1)
    }

    @Test func aLongWayIsWalkedFasterNotLonger() {
        // «Ретро» would take the elevator; the flat ones hop all the way.
        let walk = CompanionWalk.plan(from: CGPoint(x: 0, y: floor), to: CGPoint(x: 3000, y: floor), floor: floor, gait: .hop)
        #expect(walk.legs.map(\.kind) == [.step])
        #expect(walk.duration <= CompanionWalk.longest)
    }

    @Test func aLongWayRetroTakesTheElevator() {
        let from = CGPoint(x: 1500, y: floor + 24), to = CGPoint(x: 200, y: floor)
        let walk = CompanionWalk.plan(from: from, to: to, floor: floor, gait: .waddle)
        #expect(walk.legs.map(\.kind) == [.air, .board, .alight])
        #expect(walk.rides)
        #expect(walk.start == from && walk.end == to)
        #expect(abs(walk.duration - walk.legs[0].duration - CompanionRide.boarding - CompanionRide.alighting) < 1e-9)
        // It gets in where it came down and gets out where it goes, and walks none of the way between.
        let down = walk.legs[0].duration
        let boarding = walk.moment(at: down + 1)
        #expect(boarding.kind == .board && boarding.origin == CGPoint(x: from.x - CompanionWalk.leap, y: floor) && boarding.facing == 0)
        #expect(boarding.ride == .boarding(at: boarding.time) && abs(boarding.time - 1) < 1e-9)
        let alighting = walk.moment(at: down + CompanionRide.boarding + 1)
        #expect(alighting.kind == .alight && alighting.origin == to)
        #expect(alighting.ride == .alighting(at: alighting.time) && abs(alighting.time - 1) < 1e-9)
        #expect(walk.moment(at: down / 2).ride == nil)
        // Back up to its place: out of the cabin under it, then the jump.
        let home = CompanionWalk.plan(from: to, to: from, floor: floor, gait: .waddle)
        #expect(home.legs.map(\.kind) == [.board, .alight, .air])
        #expect(home.end == from)
        // A short way it walks, and only it rides: the others have their own long ways.
        #expect(!CompanionWalk.plan(from: from, to: CGPoint(x: 1500 - CompanionWalk.leap - CompanionWalk.rideBeyond, y: floor), floor: floor, gait: .waddle).rides)
        for gait in [CompanionGait.run, .fly, .hop] {
            #expect(!CompanionWalk.plan(from: from, to: to, floor: floor, gait: gait).rides)
        }
    }

    @Test func gettingInTheCabinComesOpensTakesItAndLeaves() {
        let start = CompanionRide.boarding(at: 0)
        #expect(start.drop == 1 && start.shown == 0 && start.doors == 0 && start.inside == 0 && start.turn == 0 && !start.hidden)
        let landed = CompanionRide.boarding(at: 0.8)
        #expect(landed.drop == 0 && landed.shown == 1 && landed.doors == 0)
        let open = CompanionRide.boarding(at: 1.15)
        #expect(open.doors == 1 && open.inside == 0 && !open.behindDoors)
        let stepping = CompanionRide.boarding(at: 1.75)
        #expect(stepping.walking && abs(stepping.turn - 1) < 1e-9 && stepping.inside > 0 && stepping.inside < 1, "its back to us, on the way in")
        let inside = CompanionRide.boarding(at: 2.35)
        #expect(inside.inside == 1 && abs(inside.turn - 2) < 1e-9 && inside.doors == 1 && inside.behindDoors && !inside.hidden && !inside.walking)
        let closed = CompanionRide.boarding(at: 2.7)
        #expect(closed.doors == 0 && closed.hidden && closed.drop == 0, "behind closed doors it is not drawn")
        let end = CompanionRide.boarding(at: CompanionRide.boarding)
        #expect(end.drop == 1 && end.shown == 0 && end.hidden)
        // The cabin only comes down while it comes and only goes up when it leaves; the doors move with the cabin landed.
        let moments = stride(from: 0.0, through: CompanionRide.boarding, by: 0.05).map { CompanionRide.boarding(at: $0) }
        #expect(moments.allSatisfy { $0.doors == 0 || $0.drop == 0 })
        #expect(moments.allSatisfy { (0...1).contains($0.drop) && (0...1).contains($0.shown) && (0...1).contains($0.doors) && (0...1).contains($0.inside) })
    }

    @Test func gettingOutTheCabinBringsItOpensAndLeavesItThere() {
        let start = CompanionRide.alighting(at: 0)
        #expect(start.drop == 1 && start.shown == 0 && start.inside == 1 && start.hidden)
        let landed = CompanionRide.alighting(at: 0.8)
        #expect(landed.drop == 0 && landed.doors == 0 && !landed.hidden && landed.behindDoors)
        let open = CompanionRide.alighting(at: 1.15)
        #expect(open.doors == 1 && open.inside == 1 && open.turn == 0, "it stands facing us")
        #expect(CompanionRide.alighting(at: 1.45).walking)
        let out = CompanionRide.alighting(at: 1.75)
        #expect(out.inside == 0 && !out.behindDoors && !out.walking && out.doors == 1)
        let end = CompanionRide.alighting(at: CompanionRide.alighting)
        #expect(end.drop == 1 && end.shown == 0 && end.doors == 0 && end.inside == 0 && !end.hidden)
        let moments = stride(from: 0.0, through: CompanionRide.alighting, by: 0.05).map { CompanionRide.alighting(at: $0) }
        #expect(moments.allSatisfy { $0.doors == 0 || $0.drop == 0 })
    }

    @Test func ridingItTurnsStepsIntoTheDepthAndComesOutFacingUs() {
        let rest = FigurePose(mood: .working, time: 1)
        let walk = CompanionWalk.plan(from: CGPoint(x: 1500, y: floor), to: CGPoint(x: 200, y: floor), floor: floor, gait: .waddle)
        func pose(_ t: TimeInterval) -> FigurePose { FigureGait.apply(to: rest, moment: walk.moment(at: t), gait: .waddle) }
        // Waiting, it looks up at the cabin coming; with the cabin landed it stands as it stood.
        #expect(pose(0.1).headPitch < rest.headPitch)
        #expect(pose(1).headPitch == rest.headPitch && pose(1).dz == rest.dz)
        // Its back to us, stepping in; inside, facing us again, a cabin's depth back.
        #expect(abs(pose(1.45).bodyYaw - rest.bodyYaw - .pi) < 1e-6)
        let steps = stride(from: 1.5, to: 2.0, by: 0.03).map { pose($0).leftLeg - rest.leftLeg }
        #expect((steps.max() ?? 0) > 0.2 && (steps.min() ?? 0) < -0.2)
        #expect(abs(pose(2.4).bodyYaw - rest.bodyYaw - 2 * .pi) < 1e-6)
        #expect(abs(pose(2.4).dz - rest.dz + CompanionRide.depth) < 1e-6)
        // Out of the other cabin: from its depth to where it stands, never turned.
        let out = CompanionRide.boarding
        #expect(abs(pose(out + 1).dz - rest.dz + CompanionRide.depth) < 1e-6)
        #expect(pose(out + 1.9).dz == rest.dz && pose(out + 1.9).bodyYaw == rest.bodyYaw)
    }

    @Test func thoseThatFlyGoStraight() {
        let from = CGPoint(x: 1000, y: 600), to = CGPoint(x: 300, y: floor)
        let walk = CompanionWalk.plan(from: from, to: to, floor: floor, gait: .fly)
        #expect(walk.legs.count == 1 && walk.legs[0].kind == .step)
        let middle = walk.moment(at: walk.duration / 2).origin
        #expect(abs(middle.x - 650) < 1 && abs(middle.y - (600 + floor) / 2) < 1)
    }

    @Test func pixelGoesFarInPixels() {
        let from = CGPoint(x: 1500, y: floor + 24), to = CGPoint(x: 200, y: floor)
        let walk = CompanionWalk.plan(from: from, to: to, floor: floor, gait: .run)
        #expect(walk.legs.map(\.kind) == [.scatter])
        #expect(walk.moment(at: walk.duration * 0.3).origin == from, "it falls apart where it was")
        #expect(walk.moment(at: walk.duration * 0.7).origin == to, "and gathers where it goes")
        // A short way it runs; «Ретро» never goes in pixels.
        #expect(!CompanionWalk.plan(from: from, to: CGPoint(x: 1300, y: floor), floor: floor, gait: .run).legs.contains { $0.kind == .scatter })
        #expect(!CompanionWalk.plan(from: from, to: to, floor: floor, gait: .waddle).legs.contains { $0.kind == .scatter })
    }

    @Test func theFlatOnesHopAlong() {
        let walk = CompanionWalk.plan(from: CGPoint(x: 0, y: floor), to: CGPoint(x: 600, y: floor), floor: floor, gait: .hop)
        let heights = stride(from: 0.0, to: walk.duration, by: 0.02).map { walk.moment(at: $0).origin.y }
        #expect((heights.max() ?? 0) > floor + 3)
        #expect((heights.min() ?? 0) >= floor)
    }

    @Test func nowhereToGoIsNoWalk() {
        let spot = CGPoint(x: 10, y: floor)
        #expect(CompanionWalk.plan(from: spot, to: spot, floor: floor, gait: .run).legs.isEmpty)
        #expect(CompanionWalk(gait: .run, legs: []).duration == 0)
    }

    @Test func thrownItFliesOnAndLandsOnTheFloorInsideTheScreen() {
        let bounds = CGRect(x: 0, y: floor, width: 1800, height: 900)
        let walk = CompanionWalk.thrown(from: CGPoint(x: 900, y: 500), velocity: CGVector(dx: 1500, dy: 600), bounds: bounds, gait: .waddle)
        #expect(walk.legs.map(\.kind) == [.air])
        #expect(walk.end.y == floor)
        #expect(walk.end.x > 900 && walk.end.x <= 1800)
        let top = stride(from: 0.0, through: walk.duration, by: 0.01).map { walk.moment(at: $0).origin.y }.max() ?? 0
        #expect(top > 500, "thrown upwards, it rises first")
        // Thrown hard at the edge it lands at the edge, not past it.
        let far = CompanionWalk.thrown(from: CGPoint(x: 1700, y: 500), velocity: CGVector(dx: 6000, dy: 0), bounds: bounds, gait: .run)
        #expect(far.end.x == 1800)
    }

    @Test func aStrollGoesFarEnoughAndStaysOnTheScreen() {
        let range: ClosedRange<CGFloat> = 8...1800
        for chance in stride(from: 0.0, through: 1.0, by: 0.05) {
            let x = CompanionWalk.strollTarget(from: 1600, range: range, least: 240, chance: chance)
            #expect(range.contains(x))
            #expect(abs(x - 1600) >= 240 - 1e-6)
        }
        // From the corner it can only go one way; on a floor too short it goes to the farther end.
        #expect(CompanionWalk.strollTarget(from: 1800, range: range, least: 240, chance: 0.99) <= 1560)
        #expect(CompanionWalk.strollTarget(from: 100, range: 8...200, least: 240, chance: 0.5) == 200)
    }

    @Test func aLotOfTypingIsHalfAMinuteOfKeysAndEndsAfterAMinuteWithout() {
        var watch = CompanionTypingWatch()
        // Whether each asking changed `isTyping`.
        let start = [1, 2, 0.5].map { watch.tick(sinceKey: $0) }
        #expect(start == [false, false, true], "the third interval with keys")
        #expect(watch.isTyping)
        // A short pause does not end it.
        let pause = (0..<5).map { _ in watch.tick(sinceKey: 30) }
        #expect(pause == [false, false, false, false, false])
        #expect(watch.isTyping)
        let end = watch.tick(sinceKey: 70)
        #expect(end)
        #expect(!watch.isTyping)
    }

    @Test func theStrideMovesTheLegsAndTurnsItTheWayItGoes() {
        let rest = FigurePose(mood: .working, time: 1)
        // A short way: further than `scatterBeyond` «Пиксель» would go in pixels.
        let walk = CompanionWalk.plan(from: CGPoint(x: 0, y: floor), to: CGPoint(x: 450, y: floor), floor: floor, gait: .run)
        let poses = stride(from: 0.3, to: 1.2, by: 0.03).map { FigureGait.apply(to: rest, moment: walk.moment(at: $0), gait: .run) }
        #expect((poses.map(\.leftLeg).max() ?? 0) > 0.5 && (poses.map(\.leftLeg).min() ?? 0) < -0.5)
        #expect(poses.allSatisfy { $0.bodyYaw > rest.bodyYaw }, "to the right")
        let back = CompanionWalk.plan(from: CGPoint(x: 600, y: floor), to: CGPoint(x: 0, y: floor), floor: floor, gait: .waddle)
        #expect(FigureGait.apply(to: rest, moment: back.moment(at: 0.5), gait: .waddle).bodyYaw < rest.bodyYaw)
        #expect(FigureGait.apply(to: rest, moment: walk.moment(at: 0), gait: .run) == rest, "it starts from the mood's pose")
        // Carried, it swings its legs.
        let carried = stride(from: 0.0, to: 2, by: 0.05).map { FigureGait.carried(rest, time: $0).leftLeg }
        #expect((carried.max() ?? 0) > 0.3 && (carried.min() ?? 0) < -0.3)
    }

    @MainActor @Test func pixelsRiseToTheMiddleOfTheWayAndFall() {
        let walk = CompanionWalk.plan(from: CGPoint(x: 1500, y: floor), to: CGPoint(x: 200, y: floor), floor: floor, gait: .run)
        let started = Date(timeIntervalSinceReferenceDate: 1000)
        let state = CompanionWalkState(walk: walk, started: started)
        #expect(LumenView.pixels(of: state, at: started) == 0)
        #expect(LumenView.pixels(of: state, at: started.addingTimeInterval(walk.duration / 2)) > 0.99)
        #expect(LumenView.pixels(of: state, at: started.addingTimeInterval(walk.duration)) < 0.001)
        #expect(LumenView.pixels(of: state, at: started.addingTimeInterval(walk.duration + 1)) == 0)
        #expect(LumenView.pixels(of: nil, at: started) == 0)
        #expect(Set((0..<LumenPixels.count).map { "\(LumenPixels.flight($0).dx),\(LumenPixels.flight($0).dy)" }).count == LumenPixels.count)
    }
}
