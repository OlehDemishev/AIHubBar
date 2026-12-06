import Foundation
import Testing
@testable import AIHubBar

/// How often the pointer is asked for (`PointerMoves`) and the value read twice a minute (`Remembered`).
struct PointerPaceTests {
    @Test func nearItIsAskedEveryFrameAndAtRestStillOften() {
        #expect(PointerPace.interval(sinceMove: 0, near: true) == 1.0 / 60)
        #expect(PointerPace.interval(sinceMove: 0.9, near: true) == 1.0 / 60)
        #expect(PointerPace.interval(sinceMove: 60, near: true) == 1.0 / 30)
    }

    @Test func farAwayItIsAskedLessTheLongerItRests() {
        #expect(PointerPace.interval(sinceMove: 0.2, near: false) == 1.0 / 20)
        #expect(PointerPace.interval(sinceMove: 2, near: false) == 1.0 / 10)
        #expect(PointerPace.interval(sinceMove: 5, near: false) == 1.0 / 4)
        #expect(PointerPace.interval(sinceMove: 3600, near: false) == 1.0 / 4)
    }

    /// From a long rest far away to Lumen: the first look comes within a quarter of a second, the next ones follow
    /// a rush at 3000 points a second closely enough to see it come near.
    @Test func aRushFromRestIsSeenBeforeItArrives() {
        let firstLook = PointerPace.interval(sinceMove: 600, near: false)
        #expect(firstLook <= 0.25)
        let onTheWay = PointerPace.interval(sinceMove: 0, near: false)
        #expect(3000 * onTheWay <= 160)
        #expect(3000 * PointerPace.interval(sinceMove: 0, near: true) <= 60)
    }

    @Test func aRememberedValueIsReadAgainOnlyAfterItsLife() {
        var reads = 0
        var free = Remembered<Int64?>(life: 30)
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(free.value(now: start) { reads += 1; return 5 } == 5)
        #expect(free.value(now: start.addingTimeInterval(29)) { reads += 1; return 7 } == 5)
        #expect(reads == 1)
        #expect(free.value(now: start.addingTimeInterval(30)) { reads += 1; return 7 } == 7)
        #expect(reads == 2)
        // The clock set back: read again rather than trusted for longer than its life.
        #expect(free.value(now: start) { reads += 1; return 9 } == 9)
        // A value that could not be read is remembered as such, not asked for every second.
        var missing = Remembered<Int64?>(life: 30)
        #expect(missing.value(now: start) { reads += 1; return nil } == nil)
        #expect(missing.value(now: start.addingTimeInterval(1)) { reads += 1; return 1 } == nil)
        #expect(reads == 4)
    }
}
