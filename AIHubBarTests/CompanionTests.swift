import AppKit
import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон» (docs/specs/SPEC-companion.md, stage 1): Lumen's mood from the app's state, where it stands after the
/// screens change, and that its «Разрешить» waits like the island's.
@MainActor
struct CompanionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func mood(_ configure: (inout CompanionInputs) -> Void) -> CompanionMood {
        var inputs = CompanionInputs()
        configure(&inputs)
        return CompanionMood.resolve(inputs, now: now)
    }

    @Test func theMostImportantMoodWins() {
        #expect(mood { $0.requests = 1; $0.waiting = 2; $0.running = 3; $0.limitPercent = 95 } == .calling)
        #expect(mood { $0.waiting = 1; $0.stuck = 1; $0.running = 1 } == .waiting)
        #expect(mood { $0.stuck = 1; $0.fullestContext = 0.9 } == .stuck)
        #expect(mood { $0.fullestContext = 0.86; $0.limitPercent = 95; $0.sweatingUntil = now.addingTimeInterval(60) } == .sweating)
        #expect(mood { $0.resourcesLow = true; $0.running = 1; $0.sweatingUntil = now.addingTimeInterval(60) } == .sweating)
        #expect(mood { $0.limitPercent = 90; $0.running = 2 } == .hungry, "a limit at its end is said before work")
        #expect(mood { $0.running = 1; $0.happyUntil = now.addingTimeInterval(2) } == .working, "joy waits for the work to end")
        #expect(mood { $0.happyUntil = now.addingTimeInterval(2) } == .happy)
        #expect(mood { $0.eatingUntil = now.addingTimeInterval(1); $0.running = 1 } == .eating)
        #expect(mood { _ in } == .bored)
    }

    @Test func joyAndMealsEndByThemselves() {
        #expect(mood { $0.happyUntil = now.addingTimeInterval(-1) } == .bored)
        #expect(mood { $0.eatingUntil = now } == .bored)
    }

    /// A full disk or context may stay for hours: «Потеет» passes, and what else is true shows again.
    @Test func sweatingPassesWhileItsCauseStays() {
        #expect(mood { $0.resourcesLow = true; $0.running = 1; $0.sweatingUntil = now.addingTimeInterval(-1) } == .working)
        #expect(mood { $0.fullestContext = 0.9; $0.sweatingUntil = now } == .bored)
        #expect(mood { $0.resourcesLow = true } == .bored, "no time set: its cause was not noticed yet")
        #expect(mood { $0.sweatingUntil = now.addingTimeInterval(60) } == .bored, "no cause, no sweat")
        var inputs = CompanionInputs()
        #expect(!inputs.isHot)
        inputs.fullestContext = CompanionMood.contextFull
        #expect(inputs.isHot)
    }

    /// The moods that last are drawn in stretches; those that ask for the person or pass in seconds — all the time.
    @Test func lastingMoodsRest() {
        for mood in [CompanionMood.sleeping, .bored, .hungry, .working, .waiting, .stuck, .sweating] {
            #expect(mood.rests && mood.frameInterval == 1.0 / 12)
        }
        for mood in [CompanionMood.listening, .speaking, .thinking, .calling, .eating, .happy] {
            #expect(!mood.rests && mood.frameInterval == 1.0 / 30)
        }
    }

    @Test func theRhythmOfALastingMood() {
        let round = FigureRhythm.period, moving = FigureRhythm.moving
        #expect(!FigureRhythm.isStill(at: 5 * round + 1))
        #expect(FigureRhythm.isStill(at: 5 * round + moving))
        #expect(FigureRhythm.isStill(at: 6 * round - 0.1))
        #expect(abs(FigureRhythm.untilChange(at: 5 * round + 1) - (moving - 1)) < 1e-9)
        #expect(abs(FigureRhythm.untilChange(at: 5 * round + moving + 2) - (round - moving - 2)) < 1e-9)
        // Its clock stands through the still stretch and goes on from there: no jump at either end.
        #expect(abs(FigureRhythm.played(5 * round + 1) - (5 * moving + 1)) < 1e-9)
        #expect(abs(FigureRhythm.played(5 * round + moving + 4) - 6 * moving) < 1e-9)
        #expect(abs(FigureRhythm.played(6 * round) - 6 * moving) < 1e-9)
        // The mood's own motion follows that clock; the figure stands the same through a still stretch.
        let early = Figure3D.pose(figure: .retro, mood: .working, time: 5 * round + moving + 1, action: nil, look: .zero, rhythm: true)
        let late = Figure3D.pose(figure: .retro, mood: .working, time: 6 * round - 0.5, action: nil, look: .zero, rhythm: true)
        #expect(early == late)
        let free = Figure3D.pose(figure: .retro, mood: .working, time: 5 * round + moving + 1, action: nil, look: .zero)
        let freeLate = Figure3D.pose(figure: .retro, mood: .working, time: 6 * round - 0.5, action: nil, look: .zero)
        #expect(free != freeLate)
    }

    @Test func itSleepsWhenNothingHappens() {
        #expect(mood { $0.idle = CompanionMood.sleepAfter } == .sleeping)
        #expect(mood { $0.idle = CompanionMood.sleepAfter - 1 } == .bored)
        #expect(mood { $0.isNight = true } == .sleeping)
        #expect(mood { $0.isNight = true; $0.running = 1 } == .working, "work at night keeps it awake")
        #expect(mood { $0.isNight = true; $0.requests = 1 } == .calling)
        #expect(CompanionInputs().mayFallAsleep)
        #expect(!CompanionInputs(running: 1).mayFallAsleep)
    }

    @Test func nightHoursGoOverMidnight() {
        var settings = CompanionSettings()
        #expect(settings.isNight(hour: 23) && settings.isNight(hour: 3) && settings.isNight(hour: 7))
        #expect(!settings.isNight(hour: 8) && !settings.isNight(hour: 22))
        settings.nightFrom = 1
        settings.nightTo = 6
        #expect(settings.isNight(hour: 1) && !settings.isNight(hour: 6) && !settings.isNight(hour: 0))
        settings.sleepsAtNight = false
        #expect(!settings.isNight(hour: 3))
    }

    @Test func settingsFromAnOlderVersionKeepTheirDefaults() throws {
        let decoded = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":true,"size":"huge"}"#.utf8))
        #expect(decoded.hidden && decoded.size == .medium && decoded.sleepsAtNight && decoded.place == nil)
    }

    // MARK: - Place (SPEC-companion §2)

    private let main = CompanionPlacement.Screen(name: "LG", visible: CGRect(x: 0, y: 70, width: 2560, height: 1345))
    private let side = CompanionPlacement.Screen(name: "Built-in", visible: CGRect(x: 2560, y: 0, width: 1470, height: 919))

    @Test func byDefaultItStandsBottomRightAboveTheDock() throws {
        let frame = try #require(CompanionPlacement.frame(for: nil, side: 72, screens: [main, side]))
        #expect(frame == CGRect(x: 2560 - 24 - 72, y: 70 + 24, width: 72, height: 72))
    }

    @Test func aDroppedPlaceComesBackTheSame() throws {
        let dropped = CGRect(x: 2560 + 100, y: 700, width: 72, height: 72)
        let place = try #require(CompanionPlacement.place(of: dropped, screens: [main, side]))
        #expect(place.screen == "Built-in" && place.corner == .topLeft)
        #expect(CompanionPlacement.frame(for: place, side: 72, screens: [main, side]) == dropped)
    }

    @Test func aResizedScreenKeepsTheCorner() throws {
        let place = try #require(CompanionPlacement.place(of: CGRect(x: 2400, y: 100, width: 72, height: 72), screens: [main]))
        #expect(place.corner == .bottomRight && place.dx == 88 && place.dy == 30)
        let smaller = CompanionPlacement.Screen(name: "LG", visible: CGRect(x: 0, y: 25, width: 1920, height: 1030))
        #expect(CompanionPlacement.frame(for: place, side: 72, screens: [smaller]) == CGRect(x: 1920 - 88 - 72, y: 25 + 30, width: 72, height: 72))
    }

    @Test func aScreenThatIsGoneSendsItToTheMainOne() throws {
        let place = CompanionPlace(screen: "Built-in", corner: .topLeft, dx: 40, dy: 40)
        #expect(CompanionPlacement.frame(for: place, side: 72, screens: [main]) == CGRect(x: 40, y: 70 + 1345 - 40 - 72, width: 72, height: 72))
    }

    @Test func itStaysOnTheScreen() throws {
        let off = CompanionPlace(screen: "LG", corner: .bottomRight, dx: 5000, dy: -300)
        let frame = try #require(CompanionPlacement.frame(for: off, side: 96, screens: [main]))
        #expect(main.visible.contains(frame))
        let dropped = try #require(CompanionPlacement.place(of: CGRect(x: -50, y: 60, width: 72, height: 72), screens: [main]))
        #expect(dropped.corner == .bottomLeft && dropped.dx == 0 && dropped.dy == 0)
    }

    @Test func theBubbleGoesBelowNearTheTop() {
        let visible = main.visible
        let low = CompanionPlacement.window(around: CGRect(x: 2464, y: 94, width: 72, height: 72), visible: visible, bubble: CGSize(width: 320, height: 160))
        #expect(!low.bubbleBelow && low.frame.maxX <= visible.maxX && low.frame.minY == 94)
        #expect(low.character == CGPoint(x: 2464 - low.frame.minX, y: 160))
        let high = CompanionPlacement.window(around: CGRect(x: 100, y: 1300, width: 72, height: 72), visible: visible, bubble: CGSize(width: 320, height: 160))
        #expect(high.bubbleBelow && high.frame.minY == 1300 - 160 && high.frame.minX == visible.minX && high.character.y == 0)
    }

    @Test func theWindowLeavesRoomForTheHalo() {
        let visible = main.visible
        let character = CGRect(x: 1200, y: 400, width: 96, height: 96)
        let low = CompanionPlacement.window(around: character, visible: visible, bubble: CGSize(width: 320, height: 160), margin: 24)
        #expect(!low.bubbleBelow && low.frame.minY == 400 - 24 && low.frame.height == 96 + 48 + 160)
        #expect(low.character == CGPoint(x: 1200 - low.frame.minX, y: 160 + 24))
        let high = CompanionPlacement.window(around: CGRect(x: 1200, y: 1300, width: 96, height: 96), visible: visible,
                                             bubble: CGSize(width: 320, height: 160), margin: 24)
        #expect(high.bubbleBelow && high.frame.maxY == 1300 + 96 + 24 && high.character.y == 24)
        // The halo fades out inside the room: its radius 80 from a middle at most 66 from an edge of the 120 box.
        #expect(66 + 80 <= 120 + LumenDrawing.haloRoom * 120)
    }

    // MARK: - Requests (SPEC-companion §4)

    @MainActor final class Decisions {
        var all: [NotificationAction.Resolution] = []
    }

    @Test func allowWaitsForTheGuard() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-\(UUID().uuidString)")!)
        let companion = CompanionController(settings: settings)
        let decisions = Decisions()
        companion.perform = { decisions.all.append($0) }
        let request = NotchEvent(id: "request-r1", kind: .request, title: "Ambo · Bash", body: "npm test",
                                 target: .approval(sessionID: "s1", requestID: "r1"), arrived: .now)
        companion.queue.syncRequests([request])
        companion.clickGuard = NotchClickGuard(shownAt: .now, pointer: .zero)
        companion.updateArmed()
        companion.answer(request, allow: true)
        #expect(decisions.all.isEmpty, "a fresh bubble under the pointer answers nothing")

        var guardian = NotchClickGuard(shownAt: .now.addingTimeInterval(-NotchClickGuard.delay - 1), pointer: .zero)
        guardian.pointer(at: CGPoint(x: 50, y: 50))
        companion.clickGuard = guardian
        companion.updateArmed()
        companion.answer(request, allow: true)
        #expect(decisions.all == [.decide(requestID: "r1", allow: true)])
        #expect(companion.queue.isEmpty)
        companion.answer(request, allow: true)
        #expect(decisions.all.count == 1, "the next one waits again")
    }

    // MARK: - Where events show (SPEC-companion §3.1)

    @Test func defaultPlacesFollowTheIsland() {
        let companion = CompanionSettings()
        let notch = NotchSettings()
        #expect(CompanionEventPlace.of(.request, notch: notch, companion: companion, islandOn: true) == .both)
        #expect(CompanionEventPlace.of(.waiting, notch: notch, companion: companion, islandOn: true) == .both)
        #expect(CompanionEventPlace.of(.limits, notch: notch, companion: companion, islandOn: true) == .island)
        #expect(CompanionEventPlace.of(.resources, notch: notch, companion: companion, islandOn: true) == .nowhere)
        #expect(companion.shows(.limits, islandOn: false), "without the island, what it would show shows here")
        #expect(!companion.shows(.commands, islandOn: false))
    }

    @Test func aPlaceChangesBothLists() {
        var notch = NotchSettings(), companion = CompanionSettings()
        CompanionEventPlace.companion.apply(to: .limits, notch: &notch, companion: &companion, islandOn: true)
        #expect(!notch.events.contains(.limits))
        #expect(companion.events == [.request, .waiting, .limits], "the default is kept for the others, in order")
        CompanionEventPlace.nowhere.apply(to: .request, notch: &notch, companion: &companion, islandOn: true)
        #expect(CompanionEventPlace.of(.request, notch: notch, companion: companion, islandOn: true) == .nowhere)
        CompanionEventPlace.both.apply(to: .commands, notch: &notch, companion: &companion, islandOn: true)
        #expect(CompanionEventPlace.of(.commands, notch: notch, companion: companion, islandOn: true) == .both)
        #expect(CompanionEventPlace.of(.waiting, notch: notch, companion: companion, islandOn: true) == .both, "others untouched")
    }

    @Test func eventsAndOtherComputersDecode() throws {
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"size":"large"}"#.utf8))
        #expect(old.otherComputers && old.events == nil)
        let new = try JSONDecoder().decode(CompanionSettings.self,
                                           from: Data(#"{"otherComputers":false,"events":["limits","future","request"]}"#.utf8))
        #expect(!new.otherComputers)
        #expect(new.events == [.limits, .request], "a kind from a newer version is skipped")
    }

    @Test func aLeftOutRequestKeepsTheMoodButNotTheBubble() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-\(UUID().uuidString)")!)
        settings.companion.events = [.waiting]
        #expect(!settings.companion.shows(.request, islandOn: true))
        #expect(mood { $0.requests = 1 } == .calling)
    }

    // MARK: - Stage 2, part 2: a dropped file, the toggle, the assistant

    @Test func aDroppedFileOpensItsCommandsUntilOneStarts() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-\(UUID().uuidString)")!)
        let companion = CompanionController(settings: settings)
        let file = URL(fileURLWithPath: "/tmp/notes.md")
        #expect(!companion.drop([URL(string: "https://example.com")!]), "only files")
        #expect(companion.drop([file]))
        #expect(companion.dropped == file && companion.isOpen && companion.showsBubble)
        companion.started("Перевести", file: "notes.md → notes.en.md")
        #expect(companion.dropped == nil && !companion.isOpen)
        #expect(companion.queue.current?.title.contains("Перевести") == true, "the bubble says it started")

        settings.companion.fileDrop = false
        #expect(!companion.drop([file]), "switched off in Settings")
        #expect(companion.dropped == nil)
    }

    @Test func theToggleIsThereOnlyWithTheCompanion() {
        #expect(!QuickToggle.available(installed: [.toggles]).contains(.companion))
        #expect(QuickToggle.available(installed: [.toggles, .companion]).contains(.companion))
    }

    @Test func developersWithoutANotchGetLumen() throws {
        var draft = AssistantDraft(firstLaunch: false, menuBar: .make(.limits), reminderHours: [24])
        let developer = try #require(ProfileTemplate.loadAll(language: .ru).first { $0.id == "developer" })
        draft.choose(developer, hasNotch: false)
        #expect(draft.hasModule(.companion))
        draft.choose(developer, hasNotch: true)
        #expect(!draft.hasModule(.companion), "with a notch the island does it")
        draft.choose(nil, hasNotch: false)
        #expect(!draft.hasModule(.companion), "other templates leave it to the person")
        #expect(AssistantDraft.offeredModules.contains(.companion))
    }
}
