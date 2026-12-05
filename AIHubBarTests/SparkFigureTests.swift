import AppKit
import Testing
@testable import AIHubBar

struct SparkFigureTests {
    @Test func itShinesInTheMoodsColour() {
        let pose = SparkPose(mood: .working, time: 1)
        #expect(pose.color == NSColor(hex: CompanionMood.working.state.tint.dark))
        #expect(pose.glow == 1)
        #expect(SparkPose(mood: .calling, time: 1).color == NSColor(hex: CompanionMood.calling.state.tint.dark))
    }

    @Test func asleepItDimsClosesItsEyesAndNods() {
        for time in stride(from: 0.0, to: 8, by: 0.37) {
            let pose = SparkPose(mood: .sleeping, time: time)
            #expect(pose.eyeOpen < 0.2)
            #expect(pose.glow < 0.5)
            #expect(pose.headPitch > 0, "the head goes down")
        }
    }

    @Test func itBlinksOnlyNowAndThen() {
        let open = stride(from: 0.0, to: 4.2, by: 0.01).filter { SparkPose(mood: .working, time: $0).eyeOpen == 1 }.count
        #expect(open > 380 && open < 420, "closed for about a twentieth of the loop")
    }

    @Test func happyItHopsAndSquints() {
        let heights = stride(from: 0.0, to: 1.3, by: 0.05).map { SparkPose(mood: .happy, time: $0).hover }
        #expect((heights.max() ?? 0) > 0.15)
        #expect(SparkPose(mood: .happy, time: 2).eyeOpen < 0.5)
    }

    @Test func aRequestPulses() {
        let glows = stride(from: 0.0, to: 1.4, by: 0.1).map { SparkPose(mood: .waiting, time: $0).glow }
        #expect((glows.max() ?? 0) - (glows.min() ?? 0) > 0.3)
    }

    @Test func theChoiceIsKept() throws {
        var settings = CompanionSettings()
        settings.figure = .spark
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings)).figure == .spark)
        #expect(CompanionFigure.allCases.last == .spark)
    }
}
