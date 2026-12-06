import Foundation
import Testing
@testable import AIHubBar

/// Three smaller things (docs/specs/SPEC-companion-acts.md §6).
@Suite struct CompanionHabitsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - It remembers a «no»

    @Test func threeQuickClosesInADayAskOnce() {
        var habits = CompanionHabits()
        #expect(habits.closed(.done, shownFor: 1, now: now) == nil)
        #expect(habits.closed(.done, shownFor: 2, now: now.addingTimeInterval(600)) == nil)
        #expect(habits.closed(.done, shownFor: 0.5, now: now.addingTimeInterval(1200)) == .hide(.done))
        // Not again within a week, however often it is closed.
        for step in 1...6 {
            #expect(habits.closed(.done, shownFor: 1, now: now.addingTimeInterval(2000 + Double(step) * 60)) == nil)
        }
        let later = now.addingTimeInterval(8 * 86400)
        #expect(habits.closed(.done, shownFor: 1, now: later) == nil)
        #expect(habits.closed(.done, shownFor: 1, now: later.addingTimeInterval(1)) == nil)
        #expect(habits.closed(.done, shownFor: 1, now: later.addingTimeInterval(2)) == .hide(.done))
    }

    @Test func aBubbleReadBeforeClosingDoesNotCount() {
        var habits = CompanionHabits()
        for step in 0..<5 {
            #expect(habits.closed(.waiting, shownFor: 8, now: now.addingTimeInterval(Double(step))) == nil)
        }
    }

    @Test func closesSpreadOverDaysDoNotCount() {
        var habits = CompanionHabits()
        #expect(habits.closed(.limits, shownFor: 1, now: now) == nil)
        #expect(habits.closed(.limits, shownFor: 1, now: now.addingTimeInterval(90_000)) == nil)
        #expect(habits.closed(.limits, shownFor: 1, now: now.addingTimeInterval(180_000)) == nil)
    }

    @Test func eachKindIsCountedByItself() {
        var habits = CompanionHabits()
        #expect(habits.closed(.done, shownFor: 1, now: now) == nil)
        #expect(habits.closed(.waiting, shownFor: 1, now: now) == nil)
        #expect(habits.closed(.done, shownFor: 1, now: now) == nil)
        #expect(habits.closed(.waiting, shownFor: 1, now: now) == nil)
        #expect(habits.closed(.done, shownFor: 1, now: now) == .hide(.done))
        #expect(habits.closed(.waiting, shownFor: 1, now: now) == .hide(.waiting))
    }

    @Test func cutOffThreeTimesOffersTheBubbleOnly() {
        var habits = CompanionHabits()
        #expect(habits.interrupted(now: now) == nil)
        #expect(habits.interrupted(now: now.addingTimeInterval(60)) == nil)
        #expect(habits.interrupted(now: now.addingTimeInterval(120)) == .bubbleOnly)
        #expect(habits.interrupted(now: now.addingTimeInterval(180)) == nil)
        #expect(habits.interrupted(now: now.addingTimeInterval(240)) == nil)
        #expect(habits.interrupted(now: now.addingTimeInterval(300)) == nil)
    }

    @Test func habitsAreKeptBetweenStarts() throws {
        let name = "CompanionHabitsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var habits = CompanionHabits.load(from: defaults)
        #expect(habits == CompanionHabits())
        _ = habits.closed(.done, shownFor: 1, now: now)
        habits.save(to: defaults)
        #expect(CompanionHabits.load(from: defaults) == habits)
    }

    @Test func theQuestionNamesTheKind() {
        #expect(CompanionHabits.Offer.hide(.done).question == "«Сессия закончила» — больше не показывать?")
    }

    // MARK: - Sounds

    @Test func onlyTheThreeWaitedForEventsMakeASound() {
        #expect(CompanionSound.name(for: .request) == "Ping")
        #expect(CompanionSound.name(for: .waiting) == "Pop")
        #expect(CompanionSound.name(for: .done) == "Glass")
        #expect(CompanionSound.name(for: .background) == "Glass")
        #expect(CompanionSound.name(for: .limits) == nil)
        #expect(CompanionSound.name(for: .calendar) == nil)
    }

    // MARK: - Reading aloud

    @Test func aTextIsReadInPiecesOfWholeSentences() {
        let text = "Первое предложение. Второе предложение! Третье? Четвёртое."
        #expect(CompanionReading.pieces(text) == [text])
        let pieces = CompanionReading.pieces(text, piece: 40)
        #expect(pieces == ["Первое предложение. Второе предложение!", "Третье? Четвёртое."])
    }

    @Test func aLongSentenceIsCutAtSpaces() {
        let text = Array(repeating: "слово", count: 40).joined(separator: " ")
        let pieces = CompanionReading.pieces(text, piece: 50)
        #expect(pieces.count > 3)
        #expect(pieces.allSatisfy { $0.count <= 50 && !$0.hasPrefix(" ") && !$0.hasSuffix("сло") })
        #expect(pieces.joined(separator: " ") == text)
    }

    @Test func aTextTooLongIsReadFromItsStart() {
        let text = String(repeating: "Раз два три. ", count: 100)
        let pieces = CompanionReading.pieces(text, longest: 130, piece: 600)
        #expect(pieces == [String(repeating: "Раз два три. ", count: 10).trimmingCharacters(in: .whitespaces)])
    }

    @Test func nothingToReadIsNoPieces() {
        #expect(CompanionReading.pieces("  \n\t ").isEmpty)
        #expect(CompanionReading.pieces("\u{200B}\u{0007}").isEmpty)
    }

    @Test func onlyATextFileIsRead() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "CompanionReadingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appending(path: "note.md")
        try "Привет, мир.".write(to: note, atomically: true, encoding: .utf8)
        let binary = folder.appending(path: "picture.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 13]).write(to: binary)
        let empty = folder.appending(path: "empty.txt")
        try Data().write(to: empty)
        #expect(CompanionReading.text(of: note) == "Привет, мир.")
        #expect(CompanionReading.text(of: binary) == nil)
        #expect(CompanionReading.text(of: empty) == nil)
        #expect(CompanionReading.text(of: folder) == nil)
    }

    // MARK: - «Прочитай, что в буфере»

    @Test func readingTheClipboardIsAnActionDoneAtOnce() {
        let action = CompanionAction.resolve(kind: "read_clipboard", target: "", task: "", known: CompanionAction.Known())
        #expect(action == .success(.readClipboard))
        #expect(!CompanionAction.readClipboard.needsYes)
        #expect(CompanionAction.kinds.contains("read_clipboard"))
    }
}
