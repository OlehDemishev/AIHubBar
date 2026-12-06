import CoreGraphics
import Foundation
import Testing
@testable import AIHubBar

/// Other apps' windows as places to stand (docs/specs/SPEC-companion-life.md §4.В, §5, §6).
struct CompanionWindowsTests {
    /// A 1600 × 900 screen with a menu bar (30) and a Dock (70): AppKit's coordinates.
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 900)
    private let visible = CGRect(x: 0, y: 70, width: 1600, height: 800)
    private let side: CGFloat = 100

    private func window(_ id: UInt32, _ frame: CGRect, pid: Int32 = 10) -> CompanionWindow {
        CompanionWindow(id: id, pid: pid, frame: frame)
    }

    @Test func onlyOrdinaryWindowsOfOtherAppsCount() {
        let listed = [
            CompanionWindows.Listed(id: 1, pid: 10, layer: 0, alpha: 1, bounds: CGRect(x: 100, y: 200, width: 800, height: 500)),
            CompanionWindows.Listed(id: 2, pid: 10, layer: 25, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 1600, height: 30)),     // the menu bar
            CompanionWindows.Listed(id: 3, pid: 99, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 400, height: 400)),     // this app's own
            CompanionWindows.Listed(id: 4, pid: 11, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 150, height: 400)),     // too small
            CompanionWindows.Listed(id: 5, pid: 11, layer: 0, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 400)),     // not seen
            CompanionWindows.Listed(id: 6, pid: 12, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 1600, height: 900)),    // full-screen
        ]
        let counted = CompanionWindows.counted(listed, own: 99, screens: [screen], mainHeight: 900)
        #expect(counted.map(\.id) == [1])
        // Quartz counts y from the top: 200 down with a height of 500 is 200 up from the bottom.
        #expect(counted[0].frame == CGRect(x: 100, y: 200, width: 800, height: 500))
    }

    @Test func aTopEdgeIsAPerchWhereNothingCoversIt() {
        let back = window(1, CGRect(x: 100, y: 200, width: 800, height: 400))
        let perches = CompanionWindows.perches([back], visible: visible, side: side)
        #expect(perches == [CompanionPerch(window: 1, y: 600, x: 100...800, left: 100, right: 900)])
        // A window in front over the middle of the edge leaves a stretch on each side.
        let front = window(2, CGRect(x: 400, y: 500, width: 200, height: 300))
        let cut = CompanionWindows.perches([front, back], visible: visible, side: side).filter { $0.window == 1 }
        #expect(cut.map(\.x) == [100...300, 600...800])
        // Its box goes a little under the edge, for its feet to be on it.
        #expect(CompanionWindows.perches([back], visible: visible, side: side, sink: 15).map(\.y) == [585])
        // A window behind covers nothing.
        #expect(CompanionWindows.perches([back, front], visible: visible, side: side).filter { $0.window == 1 }.map(\.x) == [100...800])
    }

    @Test func noPerchWithoutRoomForItUnderTheMenuBarOrOnTheFloorItself() {
        let tall = window(1, CGRect(x: 100, y: 70, width: 800, height: 790))  // its top is 10 under the menu bar
        #expect(CompanionWindows.perches([tall], visible: visible, side: side).isEmpty)
        let low = window(2, CGRect(x: 100, y: 0, width: 800, height: 100))    // its top is 30 above the floor
        #expect(CompanionWindows.perches([low], visible: visible, side: side).isEmpty)
        let narrow = window(3, CGRect(x: 1550, y: 200, width: 300, height: 300)) // 50 of it on the screen
        #expect(CompanionWindows.perches([narrow], visible: visible, side: side).isEmpty)
    }

    @Test func theSpotOnAWindowIsTheNearestOnItsEdge() {
        let perches = CompanionWindows.perches([window(1, CGRect(x: 100, y: 200, width: 800, height: 400))], visible: visible, side: side)
        #expect(CompanionWindows.spot(on: 1, near: 1400, in: perches)?.origin == CGPoint(x: 800, y: 600))
        #expect(CompanionWindows.spot(on: 1, near: 450, in: perches)?.origin == CGPoint(x: 450, y: 600))
        #expect(CompanionWindows.spot(on: 7, near: 450, in: perches) == nil)
        #expect(CompanionWindows.perch(under: CGPoint(x: 450, y: 600), in: perches)?.window == 1)
        #expect(CompanionWindows.perch(under: CGPoint(x: 950, y: 600), in: perches) == nil, "past the edge's end")
    }

    @Test func itHangsWhereThereIsRoomUnderTheWindow() {
        let high = window(1, CGRect(x: 100, y: 400, width: 800, height: 300))
        let spot = CompanionWindows.hangSpot(under: high, in: [high], visible: visible, side: side, chance: 0)
        #expect(spot == CGPoint(x: 100, y: 400 - 86))
        let low = window(2, CGRect(x: 100, y: 150, width: 800, height: 300))
        #expect(CompanionWindows.hangSpot(under: low, in: [low], visible: visible, side: side, chance: 0) == nil, "no room over the floor")
        // A window in front of the spot: no hanging there.
        let front = window(3, CGRect(x: 0, y: 250, width: 500, height: 200))
        #expect(CompanionWindows.hangSpot(under: high, in: [front, high], visible: visible, side: side, chance: 0) == nil)
    }

    @Test func itPeeksFromBehindAWindowThatStandsOnTheFloor() {
        let standing = window(1, CGRect(x: 300, y: 70, width: 600, height: 500))
        let peek = CompanionWindows.peekSpot(by: standing, in: [standing], visible: visible, side: side)
        #expect(peek?.origin == CGPoint(x: 850, y: 70))
        #expect(peek?.fromLeft == true, "the window is to its left")
        let floating = window(2, CGRect(x: 300, y: 300, width: 600, height: 300))
        #expect(CompanionWindows.peekSpot(by: floating, in: [floating], visible: visible, side: side) == nil)
        // At the screen's right edge there is only the left side to peek from.
        let atEdge = window(3, CGRect(x: 1000, y: 70, width: 600, height: 500))
        #expect(CompanionWindows.peekSpot(by: atEdge, in: [atEdge], visible: visible, side: side)?.fromLeft == false)
    }

    @Test func aSessionsTerminalIsToldByItsProgram() {
        #expect(CompanionWindows.bundleIDs(termProgram: "Apple_Terminal") == ["com.apple.Terminal"])
        #expect(CompanionWindows.bundleIDs(termProgram: "iTerm.app") == ["com.googlecode.iterm2"])
        #expect(CompanionWindows.bundleIDs(termProgram: "vscode").count > 1, "VS Code and the editors made from it say the same")
        #expect(CompanionWindows.bundleIDs(termProgram: "tmux").isEmpty)
        #expect(CompanionWindows.bundleIDs(termProgram: nil).isEmpty)
        let windows = [window(1, .zero, pid: 5), window(2, .zero, pid: 7), window(3, .zero, pid: 7)]
        #expect(CompanionWindows.front(of: 7, in: windows)?.id == 2)
        #expect(CompanionWindows.front(of: 9, in: windows) == nil)
    }

    // MARK: - Getting there (§4.В)

    private let reach: ClosedRange<CGFloat> = 0...1500
    private var perch: CompanionPerch { CompanionPerch(window: 1, y: 600, x: 400...900, left: 400, right: 1000) }

    @Test func itClimbsTheNearerSideAndStepsOntoTheTop() {
        let from = CGPoint(x: 100, y: 70), to = CGPoint(x: 600, y: 600)
        let walk = CompanionWalk.plan(from: from, to: to, floor: 70, gait: .waddle, off: nil, onto: perch, side: side, reach: reach)
        // The edge is high: the grapnel is thrown first, then up the rope.
        #expect(walk.legs.map(\.kind) == [.step, .setUp, .climb, .mantle, .step])
        // Over the corner: from its hands under the edge onto the top where the edge begins, the wall still to its right.
        let corner = walk.legs[3]
        #expect(corner.from == walk.legs[2].to && corner.to == CGPoint(x: 400, y: 600) && corner.toward == 1 && !corner.descends)
        let start = walk.legs[0...2].reduce(0) { $0 + $1.duration }
        let pulled = walk.moment(at: start + corner.duration * CompanionWalk.mantlePull)
        #expect(pulled.kind == .mantle && pulled.origin.x == corner.from.x, "first straight up by its arms")
        #expect(pulled.origin.y > corner.from.y + 20 && pulled.origin.y < 600)
        let over = walk.moment(at: start + corner.duration * 0.8)
        #expect(over.origin.x > corner.from.x + 20 && over.origin.x < 400, "then over the edge")
        #expect(walk.legs[1].tool == .grapnel && walk.legs[1].from == walk.legs[2].from && walk.legs[1].rise == 530)
        let climb = walk.legs[2]
        #expect(climb.from.x == 400 - 62 && climb.to.x == climb.from.x, "straight up beside the window's left side")
        #expect(climb.toward == 1 && climb.tool == .grapnel, "the wall is to its right")
        #expect(climb.duration <= CompanionWalk.longestClimb)
        #expect(walk.end == to)
        // Half-way up it is on the wall, facing it.
        let before = walk.legs[0].duration + walk.legs[1].duration
        let moment = walk.moment(at: before + climb.duration / 2)
        #expect(moment.kind == .climb && moment.facing == 1)
        #expect(moment.origin.y > 70 && moment.origin.y < 600)
        // From the other side of the screen it takes the right side.
        let other = CompanionWalk.plan(from: CGPoint(x: 1400, y: 70), to: to, floor: 70, gait: .waddle, off: nil, onto: perch, side: side, reach: reach)
        #expect(other.legs.first { $0.kind == .climb }?.toward == -1)
    }

    @Test func letGoOverAnEdgeItIsPutOnIt() {
        let low = CompanionPerch(window: 1, y: 600, x: 400...900, left: 400, right: 1000)
        let high = CompanionPerch(window: 2, y: 640, x: 300...700, left: 300, right: 800)
        // A little above the edge, or below it: on it, where it was let go.
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 620), on: [low], side: side)?.origin == CGPoint(x: 520, y: 600))
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 575), on: [low], side: side)?.perch == low)
        // Half over the edge's end: moved onto it.
        #expect(CompanionWindows.put(at: CGPoint(x: 360, y: 600), on: [low], side: side)?.origin == CGPoint(x: 400, y: 600))
        #expect(CompanionWindows.put(at: CGPoint(x: 940, y: 600), on: [low], side: side)?.origin == CGPoint(x: 900, y: 600))
        // Too high, too low or beside it: not put, its place is where it was let go.
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 640), on: [low], side: side) == nil)
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 560), on: [low], side: side) == nil)
        #expect(CompanionWindows.put(at: CGPoint(x: 340, y: 600), on: [low], side: side) == nil)
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 600), on: [], side: side) == nil)
        // Between two edges: the nearer.
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 625), on: [low, high], side: side)?.perch == high)
        #expect(CompanionWindows.put(at: CGPoint(x: 520, y: 612), on: [low, high], side: side)?.perch == low)
    }

    @Test func withNoSideToClimbItsToolStandsInFront() {
        // The stretch it will stand on starts away from the window's sides: another window covers both ends.
        let inner = CompanionPerch(window: 1, y: 600, x: 500...800, left: 400, right: 1000)
        let walk = CompanionWalk.plan(from: CGPoint(x: 100, y: 70), to: CGPoint(x: 600, y: 600), floor: 70, gait: .waddle, off: nil,
                                      onto: inner, side: side, reach: reach)
        #expect(walk.legs.map(\.kind) == [.step, .setUp, .climb, .mantle])
        #expect(walk.legs[3].toward == 0)
        #expect(walk.legs[2].from == CGPoint(x: 600, y: 70) && walk.legs[2].toward == 0, "under the spot, no wall beside it")
        #expect(walk.end == CGPoint(x: 600, y: 600))
        // A low edge needs no tool: it leaps up as before.
        let low = CompanionPerch(window: 1, y: 120, x: 500...800, left: 400, right: 1000)
        let leap = CompanionWalk.plan(from: CGPoint(x: 100, y: 70), to: CGPoint(x: 600, y: 120), floor: 70, gait: .waddle, off: nil,
                                      onto: low, side: side, reach: reach)
        #expect(!leap.legs.contains { $0.kind == .climb || $0.kind == .setUp })
        #expect(leap.legs.last?.kind == .air && leap.end == CGPoint(x: 600, y: 120))
    }

    @Test func itWalksToTheEdgesEndAndClimbsDownTheSide() {
        let from = CGPoint(x: 600, y: 600), home = CGPoint(x: 1400, y: 94)
        let walk = CompanionWalk.plan(from: from, to: home, floor: 70, gait: .waddle, off: perch, onto: nil, side: side, reach: reach)
        // The edge ends at the window's right side: over the corner onto its hands, down the side, and on.
        #expect(walk.legs.map(\.kind) == [.step, .mantle, .climb, .step, .air])
        #expect(walk.legs[0].to == CGPoint(x: 900, y: 600), "to the end of the edge on the way")
        let corner = walk.legs[1], down = walk.legs[2]
        #expect(corner.descends && corner.from == CGPoint(x: 900, y: 600) && corner.to == CGPoint(x: 1000 - 38, y: 600 - 30))
        #expect(down.descends && down.toward == -1 && down.from == corner.to && down.to == CGPoint(x: 1000 - 38, y: 70))
        #expect(down.duration <= CompanionWalk.longestClimb)
        // Coming down, the corner is the way up backwards: over the edge first, then down onto its arms.
        let start = walk.legs[0].duration
        let leaving = walk.moment(at: start + corner.duration * 0.3)
        #expect(leaving.descends && leaving.origin.x > 900 && leaving.origin.x <= 962)
        #expect(walk.moment(at: start + corner.duration * 0.9).origin.x == 962)
        #expect(walk.end == home)
        // Where the edge ends in the open — another window covers the rest — it jumps down as before.
        let open = CompanionPerch(window: 1, y: 600, x: 400...700, left: 400, right: 1000)
        let jump = CompanionWalk.plan(from: from, to: home, floor: 70, gait: .waddle, off: open, onto: nil, side: side, reach: reach)
        #expect(jump.legs.map(\.kind) == [.step, .air, .step, .air])
        #expect(jump.legs[1].to.y == 70)
        // Along the same edge: just steps.
        let along = CompanionWalk.plan(from: from, to: CGPoint(x: 450, y: 600), floor: 70, gait: .waddle, off: perch, onto: perch, side: side, reach: reach)
        #expect(along.legs.map(\.kind) == [.step])
    }

    @Test func thoseThatFlyGoStraightToAWindowAndPixelGoesFarInPixels() {
        let to = CGPoint(x: 600, y: 600)
        let fly = CompanionWalk.plan(from: CGPoint(x: 100, y: 70), to: to, floor: 70, gait: .fly, off: nil, onto: perch, side: side, reach: reach)
        #expect(fly.legs.map(\.kind) == [.step])
        let far = CompanionWalk.plan(from: CGPoint(x: 1500, y: 70), to: to, floor: 70, gait: .run, off: nil, onto: perch, side: side, reach: reach)
        #expect(far.legs.map(\.kind) == [.scatter])
    }

    @Test func itFallsFasterAndFasterTurningOver() {
        let fall = CompanionWalk.fall(from: CGPoint(x: 600, y: 600), floor: 70, gait: .waddle)
        #expect(fall.legs.count == 1 && fall.legs[0].tumbles)
        #expect(fall.end == CGPoint(x: 600, y: 70))
        let half = fall.moment(at: fall.duration / 2)
        #expect(half.tumbles && half.origin.y > 335, "half the time, less than half the way")
        #expect(CompanionWalk.fall(from: CGPoint(x: 600, y: 70), floor: 70, gait: .waddle).legs.isEmpty)
        // The pose: turned over once by the end, hand over hand on a climb, legs forward when it sits.
        let rest = FigurePose(mood: .working, time: 1)
        #expect(FigureGait.apply(to: rest, moment: half, gait: .waddle).lean < -2)
        let climb = CompanionWalk.Moment(origin: .zero, kind: .climb, facing: 1, progress: 0.5, time: 0.4)
        let climbing = FigureGait.apply(to: rest, moment: climb, gait: .waddle)
        #expect(climbing.leftSwing > 1 && climbing.rightSwing > 1 && climbing.bodyYaw > 1, "its arms forward to the wall")
        // Hand over hand: the arm that reaches is higher and straighter than the one that pulls.
        let (high, low) = climbing.leftSwing > climbing.rightSwing
            ? (climbing.leftBend, climbing.rightBend) : (climbing.rightBend, climbing.leftBend)
        #expect(high < low)
        #expect(FigureGait.sitting(rest, time: 1, typing: false).sit == 1)
        let typing = FigureGait.sitting(rest, time: 1, typing: true)
        #expect(typing.leftBend > 0.8 && typing.rightBend > 0.8 && typing.laptop == 1, "its forearms over the keys of its laptop")
        #expect(FigureGait.sitting(rest, time: 1, typing: false).laptop == 0)
        #expect(FigureGait.hanging(rest, time: 1).leftRaise > 2)
    }

    @MainActor @Test func theStanceShowsInThePose() {
        let sitting = Figure3D.pose(figure: .retro, mood: .working, time: 5, action: nil, look: .zero, stance: .sitting)
        #expect(sitting.sit == 1)
        let model = RetroModel()
        model.apply(FigurePose())
        let standing = model.body.position.y
        model.apply(sitting)
        #expect(model.body.position.y < standing - 0.1, "it comes down by its legs")
        let peeking = Figure3D.pose(figure: .retro, mood: .working, time: 5, action: nil, look: .zero, stance: .peeking(fromLeft: true))
        #expect(peeking.roll < Figure3D.pose(figure: .retro, mood: .working, time: 5, action: nil, look: .zero).roll)
    }

    @Test func theWindowSwitchesAreOnByDefaultAndKept() throws {
        #expect(CompanionSettings().walksWindows && CompanionSettings().goesToWindows)
        var settings = CompanionSettings()
        settings.walksWindows = false
        settings.goesToWindows = false
        let kept = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(!kept.walksWindows && !kept.goesToWindows)
    }
}
