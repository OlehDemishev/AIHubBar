import AppKit
import Testing
@testable import AIHubBar

struct Figure3DTests {
    @Test func itShinesInTheMoodsColour() {
        let pose = FigurePose(mood: .working, time: 1)
        #expect(pose.color == NSColor(hex: CompanionMood.working.state.tint.dark))
        #expect(pose.glow == 1)
        #expect(FigurePose(mood: .calling, time: 1).color == NSColor(hex: CompanionMood.calling.state.tint.dark))
    }

    @Test func asleepItDimsClosesItsEyesAndNods() {
        for time in stride(from: 0.0, to: 8, by: 0.37) {
            let pose = FigurePose(mood: .sleeping, time: time)
            #expect(pose.eyeOpen < 0.2)
            #expect(pose.glow < 0.5)
            #expect(pose.headPitch > 0, "the head goes down")
        }
    }

    @Test func itBlinksOnlyNowAndThen() {
        let open = stride(from: 0.0, to: 4.2, by: 0.01).filter { FigurePose(mood: .working, time: $0).eyeOpen == 1 }.count
        #expect(open > 380 && open < 420, "closed for about a twentieth of the loop")
    }

    @Test func happyItHopsAndSquints() {
        let heights = stride(from: 0.0, to: 1.3, by: 0.05).map { FigurePose(mood: .happy, time: $0).hover }
        #expect((heights.max() ?? 0) > 0.15)
        #expect(FigurePose(mood: .happy, time: 2).eyeOpen < 0.5)
    }

    @Test func aRequestPulses() {
        let glows = stride(from: 0.0, to: 1.4, by: 0.1).map { FigurePose(mood: .waiting, time: $0).glow }
        #expect((glows.max() ?? 0) - (glows.min() ?? 0) > 0.3)
    }

    @Test func theChoiceIsKept() throws {
        var settings = CompanionSettings()
        settings.figure = .spark
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings)).figure == .spark)
        #expect(CompanionFigure.allCases.suffix(7) == [.spark, .bit, .scout, .chip, .retro, .waiter, .pixel])
    }

    /// «Бит», «Скаут», «Чип» stay in the code but leave «Персонаж» (SPEC-companion-life §13.1); one already chosen still
    /// shows there, chosen, until another is picked.
    @Test func theThreeRobotsAreNotOffered() {
        #expect(CompanionFigure.choices(current: .glyph) == [.glyph, .robot, .drop, .spark, .retro, .waiter, .pixel])
        #expect(CompanionFigure.choices(current: .scout) == [.glyph, .robot, .drop, .spark, .scout, .retro, .waiter, .pixel])
    }

    @Test func theRobotsAreDrawnIn3D() {
        #expect(CompanionFigure.allCases.filter(\.is3D) == [.spark, .bit, .scout, .chip, .retro, .waiter, .pixel])
        #expect(CompanionFigure.allCases.filter(\.isVoxel) == [.retro, .waiter, .pixel])
        #expect(Set(CompanionFigure.allCases.map(\.title)).count == CompanionFigure.allCases.count, "each has a name of its own")
    }

    @MainActor @Test func eachBuildsItsOwnScene() {
        #expect(FigureModel.make(.spark) is SparkModel)
        #expect(FigureModel.make(.bit) is BitModel)
        #expect(FigureModel.make(.scout) is ScoutModel)
        #expect(FigureModel.make(.chip) is ChipModel)
        #expect(FigureModel.make(.retro) is RetroModel)
        #expect(FigureModel.make(.waiter) is WaiterModel)
        #expect(FigureModel.make(.pixel) is PixelModel)
    }

    @MainActor @Test func aRobotStandsOnItsFeetAndHops() {
        let robot = BitModel()
        robot.apply(FigurePose())
        #expect(abs(robot.body.position.y) < 1e-6, "at rest it stands on the floor")
        robot.apply(FigurePose(hover: 0.21))
        #expect(robot.body.position.y > 0.05)
        let spark = SparkModel()
        spark.apply(FigurePose())
        #expect(abs(spark.body.position.y - 0.05) < 1e-6, "«Искра» hovers as before")
    }
}

/// The body's own mechanics: elbows, the laptop, the corner (SPEC-companion-life §3, §4.В, §5).
@MainActor @Suite struct FigureBodyTests {
    @Test func theWalkersBendTheirArmsAtTheElbow() {
        #expect(RetroModel().bendsArms && PixelModel().bendsArms)
        #expect(!SparkModel().bendsArms)
    }

    @Test func whileAnAgentWorksItSitsWithItsLaptopAndPutsItAwayToWalk() {
        let working = Figure3D.pose(figure: .retro, mood: .working, time: 5, action: nil, look: .zero)
        #expect(working.sit == 1 && working.laptop == 1)
        // On its way somewhere: on its feet, no laptop.
        let walk = CompanionWalk(gait: .waddle, legs: [.init(kind: .step, from: .zero, to: CGPoint(x: 400, y: 0), duration: 4)])
        let state = CompanionWalkState(walk: walk, started: Date(timeIntervalSinceReferenceDate: 4))
        let walking = Figure3D.pose(figure: .retro, mood: .working, time: 5, action: nil, look: .zero, walk: state)
        #expect(walking.sit == 0 && walking.laptop == 0)
        // Carried, the same.
        #expect(Figure3D.pose(figure: .retro, mood: .working, time: 5, action: nil, look: .zero, carried: true).laptop == 0)
        // Not working, it stands; those that fly never sit.
        #expect(Figure3D.pose(figure: .retro, mood: .bored, time: 5, action: nil, look: .zero).sit == 0)
        #expect(Figure3D.pose(figure: .waiter, mood: .working, time: 5, action: nil, look: .zero).sit == 0)
    }

    @Test func overACornerItPullsItselfUpThenStands() {
        let rest = FigurePose(mood: .working, time: 1)
        func at(_ k: Double, toward: CGFloat = 1, down: Bool = false) -> FigurePose {
            FigureGait.mantle(rest, progress: k, toward: toward, gait: .waddle, down: down)
        }
        // Hanging: the hands high before it, turned to the wall.
        #expect(at(0).leftSwing > 1.8 && abs(at(0).bodyYaw - rest.bodyYaw - FigureGait.wallYaw(1)) < 1e-6)
        // Pulled up: the arms bent, the hands at its chest.
        let pulled = at(CompanionWalk.mantlePull)
        #expect(pulled.leftBend > 1.2 && pulled.leftSwing < at(0).leftSwing)
        // Going over: a leg thrown up, leaning onto the top.
        let over = at(0.72)
        #expect(max(over.leftLeg, over.rightLeg) > 0.8 && over.lean > rest.lean + 0.2)
        // Standing: turned the way it walks on, arms down.
        #expect(abs(at(1).bodyYaw - rest.bodyYaw - FigureGait.turn(.waddle)) < 1e-6)
        #expect(abs(at(1).leftSwing - rest.leftSwing) < 0.25 && at(1).leftBend == rest.leftBend)
        // Downwards it is the same backwards; with its back to us the arms go round its head.
        #expect(at(0.2, down: true) == at(0.8))
        #expect(at(0, toward: 0).leftRaise > 2.2 && at(0, toward: 0).leftSwing == rest.leftSwing)
    }
}
