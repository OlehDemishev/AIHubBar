import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон», stage 3 (SPEC-companion §5.2): what a question to Lumen carries, and that an answer never acts.
@MainActor
struct CompanionTalkTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var work: CompanionTalk.Work {
        var work = CompanionTalk.Work()
        work.sessions = [
            .init(place: "AIHubBar", state: "работает", action: "Bash: npm test", task: "Fix the login\nwith key sk-ant-api03-abcdefghijklmnopqrstuvwxyz"),
            .init(place: "Ambo · Air", state: "ждёт ответа", action: nil, task: nil),
        ]
        work.tasks = ["Ambo: export ghp_abcdefghijklmnopqrstuvwxyz0123 and deploy"]
        work.limits = ["Сессия (5 ч): 31 %"]
        return work
    }

    @Test func theSummaryHasNoKeysAndOnlyFirstLines() {
        let summary = CompanionTalk.summary(work, now: now)
        #expect(summary.contains("AIHubBar: работает; now: Bash: npm test; task: Fix the login"))
        #expect(summary.contains("Ambo · Air: ждёт ответа"))
        #expect(summary.contains("Сессия (5 ч): 31 %"))
        #expect(!summary.contains("sk-ant") && !summary.contains("ghp_"), "keys are scrubbed")
        #expect(!summary.contains("with key"), "only a task's first line goes")
    }

    @Test func thePromptMarksTheWorkAsData() {
        let prompt = CompanionTalk.prompt(question: "что делает AIHubBar?", history: [], work: CompanionTalk.summary(work, now: now),
                                          name: "Люмен", language: "Russian", nonce: "n0nce")
        #expect(prompt.user.contains("<<n0nce>>") && prompt.user.contains("<</n0nce>>"))
        #expect(prompt.system.contains("n0nce") && prompt.system.contains("no tools"))
        #expect(prompt.user.hasSuffix("The person asks: что делает AIHubBar?"))
        let private_ = CompanionTalk.prompt(question: "анекдот", history: [], work: nil, name: "Люмен", language: "Russian", nonce: "n")
        #expect(!private_.user.contains("<<n>>") && private_.user.contains("chose not to tell"))
    }

    @Test func answersAreReadWithTheirTask() {
        #expect(CompanionTalk.parse(#"{"answer":"Запускаю?","task":"Run the tests in AIHubBar"}"#) == ("Запускаю?", "Run the tests in AIHubBar"))
        #expect(CompanionTalk.parse(#"{"answer":"Солнечно.","task":""}"#) == ("Солнечно.", nil))
        #expect(CompanionTalk.parse("Просто текст") == ("Просто текст", nil), "Claude Code's plain text is taken whole")
    }

    @Test func aSilenceForgets() {
        let old = CompanionExchange(question: "q", answer: "a", at: now.addingTimeInterval(-CompanionTalk.forgetAfter - 1))
        #expect(CompanionTalk.remembered([old], now: now).isEmpty)
        let recent = (0..<12).map { CompanionExchange(question: "q\($0)", answer: "a", at: now.addingTimeInterval(Double($0))) }
        #expect(CompanionTalk.remembered(recent, now: now.addingTimeInterval(20)).count == CompanionTalk.memory)
    }

    @MainActor final class Calls {
        var prompts: [SkillReviewer.Prompt] = []
        var performed: [NotificationAction.Resolution] = []
        var tasks: [String] = []
    }

    @Test func anAnswerOnlyOffersItsTask() async {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-talk-\(UUID().uuidString)")!)
        let companion = CompanionController(settings: settings)
        let calls = Calls()
        companion.perform = { calls.performed.append($0) }
        companion.sendAsTask = { calls.tasks.append($0) }
        companion.askModel = { request, _ in
            calls.prompts.append(request.prompt)
            return .success(CompanionTalk.Reply(text: #"{"answer":"Могу предложить задачу.","task":"Run the tests"}"#))
        }
        companion.ask("запусти тесты")
        while companion.thinking { await Task.yield() }
        #expect(companion.remembered.last?.task == "Run the tests")
        #expect(calls.performed.isEmpty && calls.tasks.isEmpty, "nothing runs from an answer")
        companion.send(task: "Run the tests")
        #expect(calls.tasks == ["Run the tests"], "only the button sends it, to «Быстрый запрос»")

        settings.companion.tellsAboutWork = false
        companion.ask("а на Air?")
        while companion.thinking { await Task.yield() }
        #expect(calls.prompts.last?.user.contains("chose not to tell") == true)
        #expect(calls.prompts.last?.user.contains("Person: запусти тесты") == true, "the follow-up carries the conversation")
        companion.forget()
        #expect(companion.remembered.isEmpty)
    }

    @Test func noAnswerSaysWhy() async {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-talk-\(UUID().uuidString)")!)
        let companion = CompanionController(settings: settings)
        companion.askModel = { _, _ in .failure(CompanionTalk.Refusal(code: "nobody")) }
        companion.ask("привет")
        while companion.thinking { await Task.yield() }
        #expect(companion.talkNote == CompanionTalk.failure("nobody"))
        #expect(companion.remembered.isEmpty)
    }
}
