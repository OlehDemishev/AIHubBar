import CoreGraphics
import Foundation
import Testing
@testable import AIHubBar

/// The Dock's and the desktop's icons, the menu bar, the island, and each figure's own (docs/specs/SPEC-companion-life.md §4.Г, §4.З).
struct CompanionIconsTests {
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 900)
    private let side: CGFloat = 100

    private func app(_ x: CGFloat, _ y: CGFloat, id: String? = nil) -> CompanionIcon {
        CompanionIcon(frame: CGRect(x: x, y: y, width: 50, height: 50), kind: .app, bundleID: id)
    }

    @Test func accessibilitysFramesAreTurnedOver() {
        // 30 down from the top with a height of 50, on a screen 900 tall: 820 up from the bottom.
        #expect(CompanionIcons.flipped(CGRect(x: 10, y: 30, width: 50, height: 50), mainHeight: 900) == CGRect(x: 10, y: 820, width: 50, height: 50))
    }

    @Test func aDockAtASideIsToldByItsIcons() {
        #expect(!CompanionIcons.isVertical([app(500, 5), app(560, 5), app(620, 5)]))
        #expect(CompanionIcons.isVertical([app(5, 600), app(5, 540), app(5, 480)]))
        #expect(!CompanionIcons.isVertical([app(5, 600)]))
    }

    @Test func itSitsOnAnIconsTopOrOnItsInnerCorner() {
        // Along the bottom: on the top edge, in the middle, its box a little under for its feet.
        #expect(CompanionIcons.seat(on: CGRect(x: 500, y: 5, width: 50, height: 50), vertical: false, screen: screen, side: side, sink: 15)
            == CGPoint(x: 475, y: 40))
        // At the left side: half over the icon's inner edge, at its middle.
        #expect(CompanionIcons.seat(on: CGRect(x: 5, y: 600, width: 50, height: 50), vertical: true, screen: screen, side: side, sink: 15)
            == CGPoint(x: 5, y: 610))
        // At the right side.
        #expect(CompanionIcons.seat(on: CGRect(x: 1545, y: 600, width: 50, height: 50), vertical: true, screen: screen, side: side, sink: 15)
            == CGPoint(x: 1495, y: 610))
    }

    @Test func itHopsOverNeighbouringApps() {
        var dock = (0..<8).map { app(500 + CGFloat($0) * 60, 5) }
        dock.append(CompanionIcon(frame: CGRect(x: 990, y: 5, width: 50, height: 50), kind: .other))
        #expect(CompanionIcons.run(of: dock, count: 3, chance: 0).map(\.frame.minX) == [500, 560, 620])
        #expect(CompanionIcons.run(of: dock, count: 3, chance: 1).map(\.frame.minX) == [800, 860, 920], "the bin is not an app")
        #expect(CompanionIcons.run(of: Array(dock.prefix(2)), count: 3, chance: 0.5).count == 2)
    }

    @Test func theTerminalsIconIsFoundOnlyWhenThereIsOne() {
        let dock = [app(500, 5, id: "com.apple.Terminal"), app(560, 5, id: "com.microsoft.VSCode"), app(620, 5, id: "com.exafunction.windsurf")]
        #expect(CompanionIcons.icon(of: CompanionWindows.bundleIDs(termProgram: "Apple_Terminal"), in: dock)?.frame.minX == 500)
        #expect(CompanionIcons.icon(of: CompanionWindows.bundleIDs(termProgram: "vscode"), in: dock) == nil, "two editors say «vscode»: it never guesses")
        #expect(CompanionIcons.icon(of: [], in: dock) == nil)
    }

    @Test func aProjectsFolderOnTheDesktopIsTheFolderOrOneAboveIt() {
        let desktop = [
            CompanionIcon(frame: CGRect(x: 1400, y: 700, width: 96, height: 96), kind: .folder, url: URL(fileURLWithPath: "/Users/me/Desktop/Atlas", isDirectory: true)),
            CompanionIcon(frame: CGRect(x: 1400, y: 580, width: 96, height: 96), kind: .other, url: URL(fileURLWithPath: "/Users/me/Desktop/notes.txt")),
        ]
        #expect(CompanionIcons.icon(of: URL(fileURLWithPath: "/Users/me/Desktop/Atlas"), in: desktop)?.frame.minY == 700)
        #expect(CompanionIcons.icon(of: URL(fileURLWithPath: "/Users/me/Desktop/Atlas/app/src"), in: desktop)?.frame.minY == 700)
        #expect(CompanionIcons.icon(of: URL(fileURLWithPath: "/Users/me/Desktop/Atlas2"), in: desktop) == nil)
        #expect(CompanionIcons.icon(of: URL(fileURLWithPath: "/Users/me/Projects/Atlas"), in: desktop) == nil)
    }

    @Test func itStepsAsideWhenThePointerComesToTheIcons() {
        let icon = CGRect(x: 500, y: 5, width: 50, height: 50), seat = CGRect(x: 475, y: 40, width: 100, height: 100)
        #expect(CompanionIcons.crowds(CGPoint(x: 520, y: 20), seat: seat, icon: icon))
        #expect(CompanionIcons.crowds(CGPoint(x: 590, y: 100), seat: seat, icon: icon), "close by counts")
        #expect(!CompanionIcons.crowds(CGPoint(x: 900, y: 400), seat: seat, icon: icon))
    }

    @Test func underTheMenuBarItHangsBesideTheItemAndUnderTheIslandItLeapsIn() {
        let visible = CGRect(x: 0, y: 70, width: 1600, height: 800)
        let item = CGRect(x: 1300, y: 872, width: 30, height: 24)
        #expect(CompanionIcons.spot(by: item, bottom: 870, screen: visible, side: side, drop: 0.86) == CGPoint(x: 1265, y: 784))
        // An item at the very edge: kept on the screen.
        #expect(CompanionIcons.spot(by: CGRect(x: 1590, y: 872, width: 30, height: 24), bottom: 870, screen: visible, side: side, drop: 0.86).x == 1500)
        #expect(CompanionIcons.dive(into: CGRect(x: 700, y: 868, width: 200, height: 32), side: side) == CGPoint(x: 750, y: 788))
    }

    // MARK: - The way to an icon

    private let reach: ClosedRange<CGFloat> = 0...1500

    @Test func toAnIconAlongTheBottomItWalksUpAndHopsOnThenFromOneToTheNext() {
        // The floor is the Dock's top edge at 70; the icons are under it.
        let seats = [CGPoint(x: 475, y: 40), CGPoint(x: 535, y: 40), CGPoint(x: 595, y: 40)]
        let walk = CompanionWalk.plan(from: CGPoint(x: 1000, y: 94), toSeat: seats[0], hops: Array(seats.dropFirst()), floor: 70, gait: .waddle,
                                      side: side, reach: reach)
        #expect(walk.legs.map(\.kind) == [.air, .step, .air, .air, .air])
        #expect(walk.legs[1].to == CGPoint(x: 475 + CompanionWalk.leap, y: 70), "a step short of the icon")
        #expect(walk.legs[2].to == seats[0])
        #expect(walk.end == seats[2])
        // And back: a hop up onto the floor first, though it stands under it.
        let back = CompanionWalk.plan(from: seats[2], to: CGPoint(x: 1000, y: 94), floor: 70, gait: .waddle)
        #expect(back.legs.map(\.kind) == [.air, .step, .air])
        #expect(back.legs[0].to.y == 70)
    }

    @Test func aDockAtASideIsClimbedByItsEdge() {
        // The Dock takes 67 on the left; the icon is 700 up.
        let seat = CGPoint(x: 5, y: 700)
        let walk = CompanionWalk.plan(from: CGPoint(x: 600, y: 0), toSeat: seat, hops: [CGPoint(x: 5, y: 760)], floor: 0, gait: .waddle,
                                      wall: (x: 67, toward: -1), side: side, reach: 67...1500)
        #expect(walk.legs.map(\.kind) == [.step, .setUp, .climb, .air, .air])
        #expect(walk.legs[1].tool == .grapnel, "high up: by the rope")
        #expect(walk.legs[2].from == CGPoint(x: 67 - 38, y: 0) && walk.legs[2].toward == -1, "close to the Dock's edge, facing it")
        #expect(walk.legs[2].duration <= CompanionWalk.longestClimb)
        #expect(walk.end == CGPoint(x: 5, y: 760))
        // A low icon is reached with a hop, no climb.
        let low = CompanionWalk.plan(from: CGPoint(x: 600, y: 0), toSeat: CGPoint(x: 5, y: 60), floor: 0, gait: .waddle,
                                     wall: (x: 67, toward: -1), side: side, reach: 67...1500)
        #expect(!low.legs.contains { $0.kind == .climb })
        // A folder up on the desktop: a ladder stood under it, and a hop from its top onto the folder.
        let folder = CompanionWalk.plan(from: CGPoint(x: 600, y: 0), toSeat: CGPoint(x: 900, y: 180), floor: 0, gait: .waddle, side: side, reach: 67...1500)
        #expect(folder.legs.map(\.kind) == [.step, .setUp, .climb, .air])
        #expect(folder.legs[1].tool == .ladder && folder.legs[1].from == CGPoint(x: 900, y: 0) && folder.legs[1].toward == 0)
        #expect(folder.end == CGPoint(x: 900, y: 180))
    }

    @Test func thoseThatFlyGoStraightToAnIconAndFromOneToTheNext() {
        let walk = CompanionWalk.plan(from: CGPoint(x: 900, y: 94), toSeat: CGPoint(x: 475, y: 40), hops: [CGPoint(x: 535, y: 40)], floor: 70,
                                      gait: .fly, side: side, reach: reach)
        #expect(walk.legs.map(\.kind) == [.step, .step])
        #expect(CompanionWalk.plan(from: CGPoint(x: 475, y: 40), toSeat: CGPoint(x: 475, y: 40), floor: 70, gait: .waddle, side: side, reach: reach).legs.isEmpty)
    }

    @Test func theWindowGoesPastTheScreensEdgeWithIt() {
        let visible = CGRect(x: 67, y: 0, width: 1533, height: 870)
        // On an icon of a Dock at the left: its box starts left of the visible frame.
        let character = CGRect(x: 16, y: 600, width: 100, height: 100)
        let window = CompanionPlacement.window(around: character, visible: visible, bubble: CGSize(width: 320, height: 188), margin: 20)
        #expect(window.frame.minX == -4 && window.character.x == 20, "the character with its halo is inside its window")
        // Inside the screen nothing changes: the window is kept on it.
        let inside = CompanionPlacement.window(around: CGRect(x: 80, y: 600, width: 100, height: 100), visible: visible,
                                               bubble: CGSize(width: 320, height: 188), margin: 20)
        #expect(inside.frame.minX == 67)
    }

    // MARK: - Each its own (§4.З)

    @Test func retrosSignIsDrawnInBigPixelsInTheMiddleOfItsScreen() {
        let tick = FigureSign.pixels(for: "✓")
        #expect(tick.count == FigureSign.size.height && tick.allSatisfy { $0.count == FigureSign.size.width })
        #expect(tick.joined().filter { $0 }.count == 7)
        #expect(tick[3][11] && tick[5][5] && !tick[0][0], "rows 3…7, columns 5…11")
        // «87%»: three letters of three with a gap between — 11 wide, from column 3.
        let percent = FigureSign.pixels(for: FigureSign.percent(87.4))
        #expect(FigureSign.percent(87.4) == "87%" && FigureSign.percent(140) == "100%")
        #expect(percent[3][3] && percent[3][4] && percent[3][5] && !percent[3][6])
        // «100%» is 15 wide and still fits.
        #expect(FigureSign.pixels(for: "100%")[3].filter { $0 }.count > 0)
        #expect(FigureSign.shown("ok ✓") == "✓" && FigureSign.pixels(for: "abc").joined().allSatisfy { !$0 })
    }

    @Test func theSignComesAndGoes() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let sign = FigureSignState(text: "!", started: start)
        #expect(sign.amount(at: start) == 0)
        #expect(sign.amount(at: start.addingTimeInterval(1)) == 1)
        let after = start.addingTimeInterval(FigureSign.duration + 0.01)
        #expect(sign.amount(at: after) == 0 && sign.isOver(at: after))
    }

    @MainActor @Test func underTheSignRetrosFaceGoesDarkAndTheOthersHaveNoScreen() {
        let sign = FigureSignState(text: "✓", started: Date(timeIntervalSinceReferenceDate: 999))
        let retro = Figure3D.pose(figure: .retro, mood: .working, time: 1000, action: nil, look: .zero, sign: sign)
        #expect(retro.sign == 1 && retro.eyeGlow == 0)
        #expect(Figure3D.pose(figure: .pixel, mood: .working, time: 1000, action: nil, look: .zero, sign: sign).sign == 0)
        // The model shows the picture only while the pose gives it the screen.
        let model = RetroModel()
        model.sign = "✓"
        model.apply(retro)
        model.apply(FigurePose())
    }

    @Test func pixelJumpsInStepsWithSparks() {
        let rest = FigurePose(mood: .happy, time: 1)
        let heights = stride(from: 0.0, to: FigureAction.bitJump.duration, by: 0.01).map { FigureAction.bitJump.apply(to: rest, at: $0).jump - rest.jump }
        #expect((heights.max() ?? 0) > 0.3)
        // In steps: only a few different heights over the whole jump.
        #expect(Set(heights.map { ($0 * 1000).rounded() }).count <= 6)
        #expect(FigureAction.cheer(figure: .pixel) == .bitJump && FigureAction.cheer(figure: .pixel, chance: 0.9) == .somersault)
        #expect((0..<FigureAction.sparks).allSatisfy { FigureAction.spark($0, at: 0) == nil })
        let seen = (0..<FigureAction.sparks).compactMap { FigureAction.spark($0, at: 0.4) }
        #expect(seen.count == FigureAction.sparks / 2, "the first burst")
        #expect(seen.allSatisfy { $0.fade > 0 && $0.fade < 1 && hypot($0.offset.x, $0.offset.y) < 1.2 })
        #expect((0..<FigureAction.sparks).allSatisfy { FigureAction.spark($0, at: FigureAction.bitJump.duration + 0.2) == nil })
    }

    @Test func theSwitchesAreOnByDefaultAndKept() throws {
        #expect(CompanionSettings().walksIcons && CompanionSettings().divesIntoIsland)
        var settings = CompanionSettings()
        settings.walksIcons = false
        settings.divesIntoIsland = false
        let kept = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(!kept.walksIcons && !kept.divesIntoIsland)
    }
}
