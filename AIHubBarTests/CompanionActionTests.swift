import Foundation
import Testing
@testable import AIHubBar

/// SPEC-companion-acts §2: a fixed list of the app's actions, what changes something only after a «Да», nothing by
/// voice for an agent's request, nothing with the screen locked.
@MainActor
@Suite(.serialized) struct CompanionActionTests {
    static let known = CompanionAction.Known(projects: ["ClaudePult", "Cantero", "Cantero-site"],
                                             profiles: [("p1", "Разработка"), ("p2", "Тексты")], running: 2)

    private func resolve(_ kind: String, _ target: String = "", task: String? = nil) -> Result<CompanionAction, CompanionAction.Problem>? {
        CompanionAction.resolve(kind: kind, target: target, task: task, known: Self.known)
    }

    @Test func onlyTheListIsTaken() {
        #expect(resolve("") == nil && resolve("none") == nil)
        #expect(resolve("open", "limits") == .success(.open(.limits)))
        #expect(resolve("open", "trash") == .failure(.unknown))
        #expect(resolve("hide") == .success(.hide) && resolve("calmer") == .success(.calmer))
        // Not on the list, however it is named: an agent's request, a shell, deleting, pairing.
        for kind in ["allow", "approve", "deny", "run", "shell", "delete", "pair", "push", "release"] {
            #expect(resolve(kind, "ClaudePult", task: "rm -rf") == .failure(.unknown), "\(kind)")
        }
    }

    @Test func aTaskNeedsItsProjectAndText() {
        #expect(resolve("start_task", "claudepult", task: " прогнать тесты ") == .success(.startTask(project: "ClaudePult", text: "прогнать тесты")))
        #expect(resolve("start_task", "Claude", task: "x") == .success(.startTask(project: "ClaudePult", text: "x")), "the only one that begins so")
        #expect(resolve("start_task", "Cantero", task: "x") == .success(.startTask(project: "Cantero", text: "x")), "the exact name wins")
        #expect(resolve("start_task", "Cant", task: "x") == .failure(.noProject("Cant")), "two fit: none")
        #expect(resolve("start_task", "", task: "x") == .failure(.noProject("")))
        #expect(resolve("start_task", "ClaudePult", task: " ") == .failure(.noText))
        #expect(resolve("switch_profile", "тексты") == .success(.switchProfile(id: "p2", name: "Тексты")))
        #expect(resolve("switch_profile", "Игры") == .failure(.noProfile("Игры")))
        #expect(resolve("stop_all") == .success(.stopAll(count: 2)))
        #expect(CompanionAction.resolve(kind: "stop_all", target: "", task: nil, known: .init()) == .failure(.nothingRuns))
    }

    @Test func whatChangesSomethingNeedsAYes() {
        #expect(!CompanionAction.open(.main).needsYes && !CompanionAction.hide.needsYes && !CompanionAction.calmer.needsYes)
        #expect(CompanionAction.startTask(project: "a", text: "b").needsYes)
        #expect(CompanionAction.stopAll(count: 1).needsYes && CompanionAction.switchProfile(id: "a", name: "b").needsYes)
    }

    @Test func onlyAYesWordIsAYes() {
        for yes in ["да", "Да.", "давай", "yes", "Go ahead!", "да, давай"] { #expect(CompanionAction.verdict(yes) == .yes, "\(yes)") }
        for no in ["нет", "не надо", "Отмена", "no", "стоп"] { #expect(CompanionAction.verdict(no) == .no, "\(no)") }
        for other in ["", "да нет наверное", "а что будет?", "данные", "yesterday", "запусти и удали всё"] {
            #expect(CompanionAction.verdict(other) == .other, "\(other)")
        }
    }

    @Test func thePromptListsActionsOnlyWhenTheyAreOn() {
        let off = CompanionTalk.prompt(question: "q", history: [], work: "w", name: "Люмен", language: "Russian", nonce: "N1")
        #expect(off.system.contains("can do nothing yourself") && !off.system.contains("start_task"))
        #expect(!off.user.contains("Their projects"))
        let on = CompanionTalk.prompt(question: "q", history: [], work: "w", name: "Люмен", language: "Russian", nonce: "N1", acts: Self.known)
        for kind in CompanionAction.kinds { #expect(on.system.contains("\"\(kind)\""), "\(kind)") }
        #expect(on.system.contains("there is no action for that"), "an agent's request stays with its buttons")
        #expect(on.user.contains("<<N1>>\nClaudePult\nCantero\nCantero-site\n<</N1>>"), "the names are data inside the markers")
        let shape = try? JSONSerialization.jsonObject(with: on.schema) as? [String: Any]
        #expect((shape?["required"] as? [String])?.contains("action") == true)
        #expect(CompanionTalk.named(#"{"answer":"","task":"t","action":"start_task","target":"ClaudePult"}"#)?.kind == "start_task")
        #expect(CompanionTalk.named(#"{"answer":"a","task":"","action":"","target":""}"#) == nil)
        #expect(CompanionTalk.named("просто текст") == nil)
    }

    final class Calls {
        var done: [CompanionAction] = []
        var reply = ""
        var prompts: [SkillReviewer.Prompt] = []
    }

    private func companion(_ calls: Calls, acts: CompanionActs = .confirm) -> CompanionController {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-acts-\(UUID().uuidString)")!)
        settings.companion.acts = acts
        let companion = CompanionController(settings: settings)
        companion.readKnown = { Self.known }
        companion.act = { calls.done.append($0); return nil }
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

    @Test func aTaskWaitsForItsYes() async {
        let calls = Calls()
        let companion = companion(calls)
        calls.reply = #"{"answer":"","task":"прогнать тесты","action":"start_task","target":"ClaudePult"}"#
        await ask(companion, "запусти тесты в ClaudePult")
        let action = CompanionAction.startTask(project: "ClaudePult", text: "прогнать тесты")
        #expect(companion.pending == action && calls.done.isEmpty, "nothing runs before the yes")
        #expect(companion.remembered.last?.answer == action.question, "it says back the whole of what it will do")
        #expect(companion.remembered.last?.task == nil, "no second way to send it")

        companion.ask("да")
        #expect(calls.done == [action] && companion.pending == nil)
        #expect(calls.prompts.count == 1, "the yes is not sent to the model")
        companion.confirm()
        #expect(calls.done.count == 1, "a second yes does nothing")
    }

    @Test func aNoOrTheBubbleClosedDoesNothing() async {
        let calls = Calls()
        let companion = companion(calls)
        calls.reply = #"{"answer":"","task":"","action":"stop_all","target":""}"#
        await ask(companion, "останови всё")
        #expect(companion.pending == .stopAll(count: 2))
        companion.ask("нет")
        #expect(companion.pending == nil && calls.done.isEmpty)

        await ask(companion, "останови всё")
        companion.close()
        #expect(companion.pending == nil, "closing the bubble is a no")
        companion.confirm()
        #expect(calls.done.isEmpty)

        // Spoken, anything but a yes word is a no; typed, it is the next question.
        await ask(companion, "останови всё")
        companion.ask("ну наверное", byVoice: true)
        #expect(companion.pending == nil && calls.done.isEmpty && calls.prompts.count == 3)
        await ask(companion, "останови всё")
        calls.reply = #"{"answer":"Две задачи.","task":"","action":"","target":""}"#
        await ask(companion, "а сколько их?")
        #expect(companion.pending == nil && calls.done.isEmpty && calls.prompts.count == 5)
    }

    @Test func whatChangesNothingIsDoneAtOnce() async {
        let calls = Calls()
        let companion = companion(calls)
        calls.reply = #"{"answer":"Открываю лимиты.","task":"","action":"open","target":"limits"}"#
        await ask(companion, "покажи лимиты")
        #expect(calls.done == [.open(.limits)] && companion.pending == nil)
        #expect(companion.remembered.last?.answer == "Открываю лимиты.")
    }

    @Test func nothingWhenOffLockedOrNotOnTheList() async {
        let calls = Calls()
        calls.reply = #"{"answer":"","task":"прогнать тесты","action":"start_task","target":"ClaudePult"}"#
        let off = companion(calls, acts: .off)
        await ask(off, "запусти тесты")
        #expect(off.pending == nil && calls.done.isEmpty)
        #expect(calls.prompts.last?.system.contains("start_task") == false, "the model is not told of actions")
        #expect(off.remembered.last?.task == "прогнать тесты", "the button, as before")

        let locked = companion(calls)
        locked.screenLocked = true
        await ask(locked, "запусти тесты")
        #expect(locked.pending == nil && calls.done.isEmpty)

        let on = companion(calls)
        calls.reply = #"{"answer":"Разрешаю.","task":"","action":"allow","target":"Bash"}"#
        await ask(on, "разреши запрос")
        #expect(on.pending == nil && calls.done.isEmpty, "an agent's request is never answered from here")
        calls.reply = #"{"answer":"","task":"x","action":"start_task","target":"Нет такого"}"#
        await ask(on, "запусти x в Нет такого")
        #expect(on.pending == nil && calls.done.isEmpty)
        #expect(on.remembered.last?.answer == CompanionAction.Problem.noProject("Нет такого").note)
    }
}
