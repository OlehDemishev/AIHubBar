import CoreGraphics
import Foundation
import Testing
@testable import AIHubBar

/// Two screens (docs/specs/SPEC-companion-life.md §12, stage 12): the way to a spot on another screen is by the
/// elevator — in on this screen's floor, out on that one's, right where the rest of the way begins.
struct CompanionScreensTests {
    private let side: CGFloat = 80
    /// This screen, and another to its right that stands lower.
    private let here = CompanionWalk.Ground(floor: 70, reach: 0...1500)
    private let there = CompanionWalk.Ground(floor: -200, reach: 1600...3400)

    private func plan(from: CGPoint, to: CGPoint, gait: CompanionGait = .waddle, off: CompanionPerch? = nil, onto: CompanionPerch? = nil) -> CompanionWalk {
        CompanionWalk.plan(from: from, to: to, gait: gait, off: off, onto: onto, side: side, here: here, there: there)
    }

    @Test func toTheOtherScreensFloorItRides() {
        let from = CGPoint(x: 1200, y: 70), to = CGPoint(x: 2000, y: -200)
        let walk = plan(from: from, to: to)
        #expect(walk.legs.map(\.kind) == [.board, .alight])
        #expect(walk.rides && walk.start == from && walk.end == to)
        #expect(abs(walk.duration - CompanionRide.boarding - CompanionRide.alighting) < 1e-9)
        // It gets in where it stood and out where it goes: none of the way between is walked, however short.
        let boarding = walk.moment(at: 1)
        #expect(boarding.kind == .board && boarding.origin == from && boarding.ride == .boarding(at: boarding.time))
        let alighting = walk.moment(at: CompanionRide.boarding + 1)
        #expect(alighting.kind == .alight && alighting.origin == to && alighting.ride == .alighting(at: alighting.time))
        // A near spot just over the screens' border is a ride as well.
        #expect(plan(from: CGPoint(x: 1500, y: 70), to: CGPoint(x: 1600, y: -200)).legs.map(\.kind) == [.board, .alight])
    }

    @Test func fromItsPlaceItComesDownFirst() {
        let from = CGPoint(x: 1300, y: 94), to = CGPoint(x: 2000, y: -200)
        let walk = plan(from: from, to: to)
        #expect(walk.legs.map(\.kind) == [.air, .board, .alight])
        #expect(walk.legs[0].to == CGPoint(x: 1300, y: 70) && walk.legs[1].from == walk.legs[0].to)
        // And back up to it: out of the cabin under its place, then the jump.
        let back = CompanionWalk.plan(from: to, to: from, gait: .waddle, off: nil, onto: nil, side: side, here: there, there: here)
        #expect(back.legs.map(\.kind) == [.board, .alight, .air])
        #expect(back.legs[1].to == CGPoint(x: 1300, y: 70) && back.end == from)
    }

    @Test func offAWindowItStepsToItsEndAndJumpsDown() {
        let perch = CompanionPerch(window: 1, y: 600, x: 400...900, left: 400, right: 1000)
        let walk = plan(from: CGPoint(x: 600, y: 600), to: CGPoint(x: 2000, y: -200), off: perch)
        #expect(walk.legs.map(\.kind) == [.step, .air, .board, .alight])
        #expect(walk.legs[0].to == CGPoint(x: 900, y: 600), "the end nearer to where it goes")
        #expect(walk.legs[1].to == CGPoint(x: 900 + CompanionWalk.leap, y: 70))
        // To the left it leaves by the left end, and never lands off its screen.
        let left = CompanionWalk.plan(from: CGPoint(x: 1700, y: 300), to: CGPoint(x: 600, y: 70), gait: .waddle,
                                      off: CompanionPerch(window: 2, y: 300, x: 1610...2400, left: 1610, right: 2480), onto: nil, side: side,
                                      here: there, there: here)
        #expect(left.legs[0].to.x == 1610 && left.legs[1].to == CGPoint(x: 1600, y: -200))
        #expect(left.end == CGPoint(x: 600, y: 70))
    }

    @Test func ontoAWindowThereItAlightsAtTheFootOfTheClimb() {
        let perch = CompanionPerch(window: 3, y: 500, x: 2000...2600, left: 2000, right: 2680)
        let to = CGPoint(x: 2100, y: 500)
        let walk = plan(from: CGPoint(x: 1200, y: 70), to: to, onto: perch)
        #expect(walk.legs.map(\.kind) == [.board, .alight, .setUp, .climb, .mantle, .step])
        let foot = walk.legs[1].to
        // The cabin lets it out beside the window's nearer side, on that screen's floor; the grapnel goes up from there.
        #expect(foot.y == -200 && foot.x < 2000 && foot == walk.legs[2].from)
        #expect(walk.legs[2].tool == .grapnel && walk.legs[3].toward == 1)
        #expect(walk.end == to)
        // No way along that floor is walked before the climb.
        #expect(!walk.legs.dropFirst(2).prefix(1).contains { $0.kind == .step })
    }

    @Test func eachFigureCrossesItsOwnWay() {
        let from = CGPoint(x: 1200, y: 70), to = CGPoint(x: 2000, y: -200)
        #expect(plan(from: from, to: to, gait: .hop).legs.map(\.kind) == [.board, .alight])
        let flight = plan(from: from, to: to, gait: .fly)
        #expect(flight.legs.map(\.kind) == [.step] && flight.end == to && !flight.rides)
        #expect(flight.duration <= CompanionWalk.longest)
        let pixels = plan(from: from, to: to, gait: .run)
        #expect(pixels.legs.map(\.kind) == [.scatter] && pixels.end == to)
        #expect(plan(from: from, to: from).legs.isEmpty)
    }

    @Test func aStrollEndsWellInsideTheOtherScreen() {
        let visible = CGRect(x: 1600, y: -200, width: 1880, height: 1000)
        #expect(CompanionWalk.spot(on: visible, side: side, chance: 0) == CGPoint(x: 2050, y: -200))
        #expect(CompanionWalk.spot(on: visible, side: side, chance: 1) == CGPoint(x: 2950, y: -200))
        #expect(CompanionWalk.spot(on: visible, side: side, chance: 0.5)?.x == 2500)
        #expect(CompanionWalk.spot(on: CGRect(x: 0, y: 0, width: 200, height: 400), side: side, chance: 0.5) == nil)
    }
}
