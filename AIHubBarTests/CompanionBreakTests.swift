import Foundation
import Testing
@testable import AIHubBar

/// «Напоминать о перерыве» (SPEC-companion-life §10): an hour of work without a 5-minute pause, as a tracker counts.
struct CompanionBreakTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    /// Checks once a minute from `from` for `minutes`, the person active (idle 10 s); the minute it first came due.
    private func firstDue(_ clock: inout CompanionBreakClock, from: Date, minutes: Int, every: TimeInterval) -> Int? {
        for minute in 0...minutes where clock.due(now: from.addingTimeInterval(Double(minute) * 60), idle: 10, every: every) {
            return minute
        }
        return nil
    }

    @Test func anHourOfWorkBringsTheReminder() {
        var clock = CompanionBreakClock()
        #expect(firstDue(&clock, from: start, minutes: 90, every: hour) == 60)
        #expect(clock.minutes(now: start.addingTimeInterval(hour)) == 60)
    }

    @Test func aFiveMinutePauseStartsTheCountAgain() {
        var clock = CompanionBreakClock()
        _ = firstDue(&clock, from: start, minutes: 40, every: hour)
        let due = clock.due(now: start.addingTimeInterval(46 * 60), idle: 5 * 60, every: hour)
        #expect(!due)
        #expect(clock.since == nil)
        // Back at work at minute 46: an hour from then.
        #expect(firstDue(&clock, from: start.addingTimeInterval(46 * 60), minutes: 90, every: hour) == 60)
    }

    @Test func aShortPauseDoesNot() {
        var clock = CompanionBreakClock()
        _ = firstDue(&clock, from: start, minutes: 30, every: hour)
        let due = clock.due(now: start.addingTimeInterval(31 * 60), idle: 4 * 60, every: hour)
        #expect(!due)
        #expect(firstDue(&clock, from: start.addingTimeInterval(32 * 60), minutes: 60, every: hour) == 28)
    }

    /// Not while the person is away from the Mac, even past the hour.
    @Test func notWhileAway() {
        var clock = CompanionBreakClock()
        _ = firstDue(&clock, from: start, minutes: 59, every: hour)
        let due = clock.due(now: start.addingTimeInterval(hour + 60), idle: 2 * 60, every: hour)
        #expect(!due)
    }

    @Test func laterAsksAgainInFifteenMinutes() {
        var clock = CompanionBreakClock()
        _ = firstDue(&clock, from: start, minutes: 60, every: hour)
        let shown = start.addingTimeInterval(hour)
        clock.reminded(now: shown)
        clock.postpone(now: shown, every: hour)
        #expect(firstDue(&clock, from: shown, minutes: 60, every: hour) == 15)
    }

    @Test func doneAndShownStartAfresh() {
        var clock = CompanionBreakClock()
        _ = firstDue(&clock, from: start, minutes: 60, every: hour)
        let shown = start.addingTimeInterval(hour)
        clock.reminded(now: shown)
        #expect(firstDue(&clock, from: shown, minutes: 90, every: hour) == 60)
        clock.rested()
        #expect(clock.since == nil)
    }

    @Test func offNeverReminds() {
        var clock = CompanionBreakClock()
        #expect(firstDue(&clock, from: start, minutes: 300, every: 0) == nil)
    }

    @Test func theNoteSaysHowLong() {
        #expect(CompanionBreakClock.note(minutes: 60).contains("1 ч"))
        #expect(CompanionBreakClock.note(minutes: 95).contains("1 ч 35 мин"))
        #expect(CompanionBreakClock.title(every: 0) == "Не напоминать")
        #expect(CompanionBreakClock.title(every: 120) == "Каждые 2 ч")
    }

    /// On by default, every hour; a stored value that is not a choice falls back to it.
    @Test func onByDefaultEveryHour() throws {
        #expect(CompanionSettings().breakEvery == 60)
        let odd = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"breakEvery": 7, "followUpSeconds": 99}"#.utf8))
        #expect(odd.breakEvery == 60)
        #expect(odd.followUpSeconds == 8)
        let off = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"breakEvery": 0, "followsUp": false}"#.utf8))
        #expect(off.breakEvery == 0)
        #expect(!off.followsUp)
    }
}
