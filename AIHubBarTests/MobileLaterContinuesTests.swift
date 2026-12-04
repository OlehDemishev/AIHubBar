import Foundation
import Testing
@testable import AIHubBar

/// «Продолжить после сброса» from a phone or another computer waits on disk, so a quit doesn't lose it.
struct MobileLaterContinuesTests {
    private func store() -> Mobile.LaterContinues {
        Mobile.LaterContinues(file: FileManager.default.temporaryDirectory
            .appending(path: "later-\(UUID().uuidString)").appending(path: "later-continues.json"))
    }

    private func item(_ id: String, at: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> Mobile.LaterContinue {
        Mobile.LaterContinue(id: id, at: at, session: "s-\(id)", text: "Допиши тесты", ifOpen: "fork", from: "MacBook Air")
    }

    @Test func aContinuationOutlivesTheApp() {
        let first = store()
        first.add(item("a"))
        first.add(item("b"))
        // A new copy of the app reads the same file.
        let again = Mobile.LaterContinues(file: first.file)
        #expect(again.load() == [item("a"), item("b")])
        #expect(again.load()[0].request == Mobile.SessionContinue(session: "s-a", text: "Допиши тесты", whenLimit: "force", ifOpen: "fork"))
    }

    @Test func eachIsSentOnce() {
        let later = store()
        later.add(item("a"))
        later.add(item("a"))
        #expect(later.load().count == 1)
        #expect(later.take("a"))
        #expect(!later.take("a"))
        #expect(later.load().isEmpty)
    }

    @Test func aBrokenFileIsAnEmptyList() throws {
        let later = store()
        try FileManager.default.createDirectory(at: later.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: later.file)
        #expect(later.load().isEmpty)
        later.add(item("a"))
        #expect(later.load() == [item("a")])
    }

    @Test func aPassedTimeWaitsForTheSessionsAfterALaunch() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Mobile.LaterContinues.delay(until: now.addingTimeInterval(-600), now: now, settle: 60) == 60)
        #expect(Mobile.LaterContinues.delay(until: now.addingTimeInterval(600), now: now, settle: 60) == 600)
        #expect(Mobile.LaterContinues.delay(until: now.addingTimeInterval(-5), now: now) == 0)
    }
}
