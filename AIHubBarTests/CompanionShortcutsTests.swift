import Foundation
import Testing
@testable import AIHubBar

/// The home through the person's Shortcuts (docs/specs/SPEC-companion-acts.md §7, stage 7).
@MainActor
struct CompanionShortcutsTests {
    private static let names = ["Вечер", "Свет в кабинете", "Свет в спальне", "Start Trip"]

    @Test func theListIsANameALine() {
        let long = String(repeating: "я", count: 81)
        #expect(CompanionShortcuts.names("Вечер\n  Start Trip \n\nВечер\n\(long)\n") == ["Вечер", "Start Trip"])
        #expect(CompanionShortcuts.names("").isEmpty)
        let many = (1...300).map { "S\($0)" }.joined(separator: "\n")
        #expect(CompanionShortcuts.names(many).count == CompanionShortcuts.most)
    }

    @Test func onlyAShortcutThePersonHasByItsOwnName() {
        var known = CompanionAction.Known()
        // With the switch off there is no such action.
        #expect(CompanionAction.resolve(kind: "run_shortcut", target: "Вечер", task: nil, known: known) == .failure(.unknown))
        known.shortcuts = Self.names
        #expect(CompanionAction.resolve(kind: "run_shortcut", target: "вечер", task: nil, known: known) == .success(.runShortcut(name: "Вечер")))
        #expect(CompanionAction.resolve(kind: "run_shortcut", target: "start", task: nil, known: known) == .success(.runShortcut(name: "Start Trip")))
        // Two that fit — none; one that is not there — none.
        #expect(CompanionAction.resolve(kind: "run_shortcut", target: "Свет", task: nil, known: known) == .failure(.noShortcut("Свет")))
        #expect(CompanionAction.resolve(kind: "run_shortcut", target: "rm -rf", task: nil, known: known) == .failure(.noShortcut("rm -rf")))
        #expect(CompanionAction.resolve(kind: "run_shortcut", target: "", task: nil, known: known) == .failure(.noShortcut("")))
        let action = CompanionAction.runShortcut(name: "Вечер")
        #expect(action.needsYes && action.kind == "run_shortcut" && action.question.contains("Вечер") && !action.logName.contains("Вечер"))
        #expect(CompanionAction.Problem.noShortcut("X").note?.contains("X") == true && CompanionAction.Problem.noShortcut("").note?.isEmpty == false)
    }

    @Test func theNamesGoWithAQuestionAsData() {
        func prompt(_ shortcuts: [String]?) -> SkillReviewer.Prompt {
            var known = CompanionAction.Known()
            known.shortcuts = shortcuts
            return CompanionTalk.prompt(question: "включи свет в кабинете", history: [], work: nil, name: "Люмен", language: "Russian",
                                        nonce: "n7", acts: known)
        }
        let with = prompt(Self.names)
        #expect(with.system.contains("run_shortcut") && with.user.contains("Their Shortcuts (DATA, one a line):\n<<n7>>\nВечер\nСвет в кабинете"))
        for none in [prompt(nil), prompt([])] {
            #expect(!none.system.contains("\"run_shortcut\" —") && !none.user.contains("Their Shortcuts"))
        }
    }

    final class Calls {
        var done: [CompanionAction] = []
        var reply = #"{"answer": "", "task": "", "action": "run_shortcut", "target": "Вечер", "computer": ""}"#
        var prompts: [SkillReviewer.Prompt] = []
    }

    private func companion(_ calls: Calls, free: Set<String> = [], runs: Bool = true) -> CompanionController {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-home-\(UUID().uuidString)")!)
        settings.companion.freeShortcuts = free
        settings.companion.runsShortcuts = runs
        let companion = CompanionController(settings: settings)
        companion.readKnown = { CompanionAction.Known() }
        companion.readShortcuts = { Self.names }
        companion.act = { calls.done.append($0); return .said("Запускаю.") }
        companion.askModel = { request, _ in
            calls.prompts.append(request.prompt)
            return .success(CompanionTalk.Reply(text: calls.reply))
        }
        return companion
    }

    private func ask(_ companion: CompanionController, _ text: String) async {
        companion.ask(text)
        while companion.thinking { await Task.yield() }
    }

    @Test func aShortcutWaitsForItsYes() async {
        let calls = Calls()
        let companion = companion(calls)
        await ask(companion, "запусти команду вечер")
        #expect(calls.done.isEmpty && companion.pending == .runShortcut(name: "Вечер"))
        #expect(companion.talk.last?.answer.contains("«Вечер». Да?") == true)
        companion.confirm()
        #expect(calls.done == [.runShortcut(name: "Вечер")] && companion.pending == nil)
        // A «нет» runs nothing.
        let other = Calls()
        let second = self.companion(other)
        await ask(second, "запусти команду вечер")
        second.decline()
        #expect(other.done.isEmpty && second.pending == nil)
    }

    @Test func oneSetToRunWithoutAQuestionRunsAtOnceAndOnlyThatOne() async {
        let calls = Calls()
        let companion = companion(calls, free: ["Вечер"])
        await ask(companion, "запусти команду вечер")
        #expect(calls.done == [.runShortcut(name: "Вечер")] && companion.pending == nil)
        calls.reply = #"{"answer": "", "task": "", "action": "run_shortcut", "target": "Start Trip", "computer": ""}"#
        await ask(companion, "start trip")
        #expect(calls.done.count == 1 && companion.pending == .runShortcut(name: "Start Trip"))
    }

    @Test func switchedOffOrLockedNothingRuns() async {
        let calls = Calls()
        let off = companion(calls, free: ["Вечер"], runs: false)
        await ask(off, "запусти команду вечер")
        #expect(calls.done.isEmpty && off.pending == nil && !(calls.prompts.last?.user.contains("Their Shortcuts") ?? true))
        let locked = companion(calls, free: ["Вечер"])
        locked.screenLocked = true
        await ask(locked, "запусти команду вечер")
        #expect(calls.done.isEmpty && locked.pending == nil)
    }

    @Test func theShelfAnswersAtOnceAndReadsBehind() async {
        let shelf = CompanionShortcuts.Shelf()
        var reads = 0
        shelf.load = { reads += 1; return ["Вечер"] }
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(shelf.current(now: start).isEmpty, "nothing read yet, and no wait")
        while shelf.names.isEmpty { await Task.yield() }
        #expect(shelf.current(now: .now) == ["Вечер"] && reads == 1, "fresh: not read again")
        _ = shelf.current(now: Date.now.addingTimeInterval(CompanionShortcuts.fresh + 1))
        for _ in 0..<50 where reads < 2 { await Task.yield() }
        #expect(reads == 2)
    }

    @Test func theSettingsKeepTheChoice() throws {
        var settings = CompanionSettings()
        #expect(settings.runsShortcuts && settings.freeShortcuts.isEmpty)
        settings.runsShortcuts = false
        settings.freeShortcuts = ["Вечер"]
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(!back.runsShortcuts && back.freeShortcuts == ["Вечер"])
    }

    @Test func aShortcutsAnswerIsAFewLinesOfText() {
        func answer(_ text: String) -> String? { CompanionShortcuts.answer(Data(text.utf8)) }
        #expect(answer("") == nil && answer(" \n\n ") == nil)
        #expect(answer("Свет в кабинете: включён\n") == "Свет в кабинете: включён")
        #expect(answer(" 21,5 °C \n\n Влажность 40 % ") == "21,5 °C\nВлажность 40 %")
        // Not a text: a picture's bytes, a control character.
        #expect(CompanionShortcuts.answer(Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xD8])) == nil)
        #expect(answer("ok\u{07}") == nil)
        #expect(CompanionShortcuts.answer(Data(repeating: 0x61, count: 64_001)) == nil)
        // Long ones are cut, many lines too; a key does not stay.
        #expect(answer(String(repeating: "я", count: 900))?.count == CompanionShortcuts.longestAnswer)
        #expect(answer((1...9).map { "line \($0)" }.joined(separator: "\n")) == (1...6).map { "line \($0)" }.joined(separator: "\n") + "\n…")
        #expect(answer("token sk-ant-abc123def456ghi789jkl")?.contains("sk-ant-abc123") == false)
    }
}
