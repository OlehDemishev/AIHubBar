import Foundation
import Testing
@testable import AIHubBar

/// What Lumen notices by itself (docs/specs/SPEC-companion-life.md §12, stages 6, 10 and 11).
struct CompanionScreenTests {
    private func inputs(requests: Int = 0, context: Double? = nil, task: Double? = nil) -> CompanionInputs {
        var inputs = CompanionInputs()
        inputs.requests = requests
        inputs.fullestContext = context
        inputs.taskWay = task
        return inputs
    }

    @Test func theScreenTellsOfEachRequestAfterTheFirst() {
        var screen = CompanionScreen()
        #expect(screen.due(inputs(requests: 1)) == nil, "one request has the mood's own sign")
        #expect(screen.due(inputs(requests: 2)) == "2?")
        #expect(screen.due(inputs(requests: 2)) == nil)
        #expect(screen.due(inputs(requests: 3)) == "3?")
        #expect(screen.due(inputs(requests: 1)) == nil, "fewer is not news")
        #expect(screen.due(inputs(requests: 2)) == "2?")
        #expect(FigureSign.requests(14) == "9?")
    }

    @Test func aContextAndATaskAreToldAsTheyPassTheirMarks() {
        var screen = CompanionScreen()
        #expect(screen.due(inputs(context: 0.4)) == nil)
        #expect(screen.due(inputs(context: 0.55)) == "c55")
        #expect(screen.due(inputs(context: 0.6)) == nil, "the same mark")
        #expect(screen.due(inputs(context: 0.8)) == "c80")
        #expect(screen.due(inputs(context: 0.95)) == "c95")
        // A new session: lower, and told again on its way up.
        #expect(screen.due(inputs(context: 0.3)) == nil)
        #expect(screen.due(inputs(context: 0.5)) == "c50")
        #expect(screen.due(inputs(context: nil)) == nil)
        #expect(screen.due(inputs(task: 0.1)) == nil)
        #expect(screen.due(inputs(task: 0.26)) == "t26")
        #expect(screen.due(inputs(task: 0.4)) == nil)
        #expect(screen.due(inputs(task: 0.92)) == "t92", "two marks at once are one sign")
        // Several things at once: the request first, then the context; all are noted.
        var busy = CompanionScreen()
        #expect(busy.due(inputs(requests: 2, context: 0.8, task: 0.5)) == "2?")
        #expect(busy.due(inputs(requests: 2, context: 0.8, task: 0.5)) == nil)
        var two = CompanionScreen()
        #expect(two.due(inputs(context: 0.8, task: 0.5)) == "c80")
    }

    @Test func atAnIdleMomentItShowsWhatLasts() {
        #expect(CompanionScreen.idle(inputs(requests: 1, context: 0.3), chance: 0.5) == nil)
        #expect(CompanionScreen.idle(inputs(context: 0.62), chance: 0.5) == "c62")
        let all = inputs(requests: 3, context: 0.62, task: 0.1)
        #expect(CompanionScreen.idle(all, chance: 0) == "3?")
        #expect(CompanionScreen.idle(all, chance: 0.5) == "c62")
        #expect(CompanionScreen.idle(all, chance: 1) == "t10")
    }

    @Test func thePicturesOfTheScreen() {
        #expect(FigureSign.context(0.874) == "c87" && FigureSign.task(1.4) == "t100")
        #expect(FigureSign.picture("c87")?.share == 0.87 && FigureSign.picture("t0")?.kind == "t")
        #expect(FigureSign.picture("c") == nil && FigureSign.picture("87%") == nil && FigureSign.picture("c187") == nil)
        #expect(FigureSign.shown("c87") == "c87" && FigureSign.shown("t45") == "t45")
        // The vessel: a frame, a nub and bars inside by the share.
        func bars(_ share: Double) -> Int { FigureSign.pixels(for: FigureSign.context(share))[5][4...11].filter { $0 }.count }
        #expect(bars(0) == 0 && bars(0.05) == 1 && bars(0.5) == 4 && bars(0.87) == 7 && bars(1) == 8)
        let vessel = FigureSign.pixels(for: "c50")
        #expect(vessel.count == FigureSign.size.height && vessel.allSatisfy { $0.count == FigureSign.size.width })
        #expect(vessel[2][2...13].allSatisfy { $0 } && vessel[8][2...13].allSatisfy { $0 } && vessel[5][2] && vessel[5][13] && vessel[5][14])
        #expect(!vessel[5][3] && !vessel[5][12] && !vessel[0].contains(true))
        // The task: figures over a bar filled by the share, a track under all of it.
        let way = FigureSign.pixels(for: "t45")
        #expect(way[9][1...15].allSatisfy { $0 } && way[8].filter { $0 }.count == 7 && way[8][1] && !way[8][8])
        #expect(way[1...5].contains { $0.contains(true) } && !way[6].contains(true) && !way[7].contains(true))
        #expect(FigureSign.pixels(for: "t100")[8][1...15].allSatisfy { $0 })
        #expect(FigureSign.pixels(for: "t0")[8].allSatisfy { !$0 })
    }

    @Test func aTasksWayIsItsShareOfItsTimeWithoutThePauses() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let json = #"{"id":"r","project":"p","projectPath":"/p","folder":"/p","commandTitle":"c","task":"t","startedAt":1000,"timeLimitMinutes":10,"state":"running","notified":false}"#
        var run = try JSONDecoder().decode(BackgroundRun.self, from: Data(json.utf8))
        #expect(run.startedAt == start)
        #expect(run.way(at: start.addingTimeInterval(150)) == 0.25)
        #expect(run.way(at: start.addingTimeInterval(9000)) == 1 && run.way(at: start.addingTimeInterval(-5)) == 0)
        run.pausedSeconds = 60
        #expect(run.way(at: start.addingTimeInterval(360)) == 0.5)
        run.pausedAt = start.addingTimeInterval(360)
        #expect(run.way(at: start.addingTimeInterval(900)) == 0.5, "it stands while paused")
        run.timeLimitMinutes = 0
        #expect(run.way(at: start.addingTimeInterval(150)) == nil)
    }

    @Test func theDayHasAMorningAnEveningAndANight() {
        let settings = CompanionSettings()
        #expect(settings.nightFrom == 23 && settings.nightTo == 8)
        func part(_ hour: Int, _ settings: CompanionSettings) -> CompanionDay.Part { CompanionDay.part(hour: hour, settings: settings) }
        #expect(part(7, settings) == .night && part(8, settings) == .morning && part(10, settings) == .morning && part(11, settings) == .day)
        #expect(part(20, settings) == .day && part(21, settings) == .evening && part(22, settings) == .evening && part(23, settings) == .night)
        var awake = CompanionSettings()
        awake.sleepsAtNight = false
        #expect(part(22, awake) == .day && part(3, awake) == .day && part(7, awake) == .morning)
        var early = CompanionSettings()
        early.nightFrom = 1
        early.nightTo = 6
        #expect(part(23, early) == .evening && part(0, early) == .evening && part(1, early) == .night && part(6, early) == .morning)
    }

    @Test func itStretchesOnceAMorningAndYawnsOnceAnEvening() {
        var day = CompanionDay()
        #expect(day.due(part: .day, day: "2026-12-06") == nil && day.due(part: .night, day: "2026-12-06") == nil)
        #expect(day.due(part: .morning, day: "2026-12-06") == .stretch)
        #expect(day.due(part: .morning, day: "2026-12-06") == nil)
        #expect(day.due(part: .evening, day: "2026-12-06") == .yawn)
        #expect(day.due(part: .evening, day: "2026-12-06") == nil)
        #expect(day.due(part: .morning, day: "2026-12-07") == .stretch)
    }

    @Test func onTheBatteryItIsCalmer() {
        #expect(CompanionEnergy.saves(source: "Battery Power", lowPower: false))
        #expect(CompanionEnergy.saves(source: "AC Power", lowPower: true))
        #expect(!CompanionEnergy.saves(source: "AC Power", lowPower: false) && !CompanionEnergy.saves(source: nil, lowPower: false))
        #expect(CompanionEnergy.wait(300, saving: true) == 600 && CompanionEnergy.wait(300, saving: false) == 300)
        #expect(abs(CompanionEnergy.frameInterval(1.0 / 30, saving: true) - 1.0 / 20) < 1e-9)
        #expect(CompanionEnergy.frameInterval(1.0 / 12, saving: false) == 1.0 / 12)
    }
}
