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
        let walk = CompanionWalk.plan(from: CGPoint(x: 0, y: floor), to: CGPoint(x: 3000, y: floor), floor: floor, gait: .waddle)
        #expect(walk.duration <= CompanionWalk.longest)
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
        // A short way it runs; «Ретро» walks any way.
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
