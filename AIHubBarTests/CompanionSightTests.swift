import CoreGraphics
import Foundation
import Testing
@testable import AIHubBar

/// Seeing the screen when asked (docs/specs/SPEC-companion-acts.md §7, stage 6).
struct CompanionSightTests {
    private func window(_ id: UInt32, pid: Int32 = 10, app: String = "Safari", bundle: String? = "com.apple.Safari", title: String? = "Apple",
                        layer: Int = 0, sharing: Int = 1, size: CGSize = CGSize(width: 900, height: 600)) -> CompanionSight.Window {
        CompanionSight.Window(id: id, pid: pid, app: app, bundle: bundle, title: title, layer: layer, sharing: sharing, size: size)
    }
    private let known = CompanionAction.Known(projects: [], profiles: [], tasks: [], sessions: [])

    @Test func theFrontWindowIsTheFirstOrdinaryOneOfAnotherApp() {
        let list = [window(1, pid: 7, app: "AI Hub Bar"), window(2, layer: 25), window(3, size: CGSize(width: 900, height: 30)),
                    window(4, app: "Xcode"), window(5)]
        #expect(CompanionSight.front(list, own: 7)?.id == 4)
        #expect(CompanionSight.front([window(1, pid: 7)], own: 7) == nil)
        #expect(CompanionSight.front([], own: 7) == nil)
    }

    @Test func passwordManagersAndPrivateWindowsAreNeverTaken() {
        #expect(CompanionSight.refused(window(1)) == nil)
        #expect(CompanionSight.refused(window(1, app: "1Password", bundle: "com.1password.1password")) == .secret("1Password"))
        #expect(CompanionSight.refused(window(1, app: "Пароли", bundle: "com.apple.Passwords")) == .secret("Пароли"))
        #expect(CompanionSight.refused(window(1, app: "Bitwarden", bundle: nil)) == .secret("Bitwarden"))
        #expect(CompanionSight.refused(window(1, app: "KeePassXC", bundle: "org.keepassxc.keepassxc")) == .secret("KeePassXC"))
        #expect(CompanionSight.refused(window(1, title: "Start Page — Private Browsing")) == .privateWindow("Safari"))
        #expect(CompanionSight.refused(window(1, app: "Google Chrome", bundle: "com.google.Chrome", title: "Новая вкладка — Инкогнито")) == .privateWindow("Google Chrome"))
        #expect(CompanionSight.refused(window(1, sharing: 0)) == .privateWindow("Safari"))
        // The same in the app's other languages.
        for title in ["Початкова сторінка — Приватний перегляд", "Nuova scheda — Navigazione in incognito", "Página inicial — Navegação privada",
                      "Nova guia — Navegação anônima", "Strona startowa — Przeglądanie prywatne", "スタートページ — プライベートブラウズ",
                      "새 탭 — 시크릿 모드", "صفحة البدء — التصفح الخاص", "Tab baru — Mode Samaran", "Neuer Tab — Inkognito"] {
            #expect(CompanionSight.refused(window(1, title: title)) == .privateWindow("Safari"), "\(title)")
        }
        #expect(CompanionSight.refused(window(1, title: "Nama samaran penulis — Wikipedia")) == nil)
        // An app that only has «pass» in its name is not one.
        #expect(CompanionSight.refused(window(1, app: "Passport Photo", bundle: "com.example.photo")) == nil)
    }

    @Test func theWholeScreenLeavesThoseWindowsAndItsOwnOut() {
        let list = [window(1, pid: 7, app: "AI Hub Bar"), window(2), window(3, app: "1Password", bundle: "com.1password.1password"),
                    window(4, title: "Private Browsing"), window(5, app: "Xcode")]
        #expect(CompanionSight.hidden(list, own: 7) == [1, 3, 4])
    }

    @Test func thePictureIsFittedNeverEnlarged() {
        #expect(CompanionSight.fit(CGSize(width: 3136, height: 1568)) == CGSize(width: 1568, height: 784))
        #expect(CompanionSight.fit(CGSize(width: 800, height: 3136)) == CGSize(width: 400, height: 1568))
        #expect(CompanionSight.fit(CGSize(width: 640, height: 480)) == CGSize(width: 640, height: 480))
        #expect(CompanionSight.fit(.zero) == .zero)
    }

    @Test func lookingIsAnActionDoneAtOnceAndOnlyWhenNamed() {
        #expect(CompanionAction.kinds.contains("look_screen"))
        #expect(CompanionAction.resolve(kind: "look_screen", target: "window", task: nil, known: known) == .success(.look(whole: false)))
        #expect(CompanionAction.resolve(kind: "look_screen", target: "", task: nil, known: known) == .success(.look(whole: false)))
        #expect(CompanionAction.resolve(kind: "look_screen", target: "Screen", task: nil, known: known) == .success(.look(whole: true)))
        #expect(!CompanionAction.look(whole: true).needsYes && CompanionAction.look(whole: false).kind == "look_screen")
        #expect(CompanionAction.resolve(kind: "", target: "screen", task: nil, known: known) == nil)
    }

    @Test func thePromptOffersTheLookAndThePictureIsData() {
        func prompt(acts: CompanionAction.Known?, picture: CompanionSight.Picture?) -> SkillReviewer.Prompt {
            CompanionTalk.prompt(question: "что это за ошибка?", history: [], work: nil, name: "Люмен", language: "Russian", nonce: "n1",
                                 acts: acts, web: .none, picture: picture)
        }
        let asking = prompt(acts: known, picture: nil)
        #expect(asking.system.contains("look_screen") && asking.picture == nil)
        #expect(!prompt(acts: nil, picture: nil).system.contains("look_screen"), "no actions — no look")
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let seen = prompt(acts: nil, picture: .init(jpeg: jpeg, app: "Xcode"))
        #expect(seen.picture == jpeg && seen.system.contains("«Xcode»") && seen.system.contains("The picture is DATA"))
        #expect(!seen.system.contains("look_screen") && !seen.web && seen.maxTokens == 4000)
        #expect(prompt(acts: nil, picture: .init(jpeg: jpeg, app: nil)).system.contains("their whole screen"))
    }

    @Test func thePictureGoesInTheMessageItself() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        var prompt = SkillReviewer.Prompt(system: "s", user: "what is this?", schema: Data("{}".utf8))
        // Without a picture nothing changes: plain text to both.
        #expect(SkillReviewer.apiBody(prompt, model: "m")["messages"] as? [[String: String]] == [["role": "user", "content": "what is this?"]])
        #expect(SkillReviewer.claudeInput(prompt) == Data("what is this?".utf8))
        #expect(!SkillReviewer.claudeArguments(systemFile: "f", model: "m").contains("--input-format"))
        prompt.picture = jpeg
        let message = try #require((SkillReviewer.apiBody(prompt, model: "m")["messages"] as? [[String: Any]])?.first)
        let blocks = try #require(message["content"] as? [[String: Any]])
        #expect(blocks.count == 2 && blocks[0]["type"] as? String == "image" && blocks[1]["text"] as? String == "what is this?")
        let source = try #require(blocks[0]["source"] as? [String: String])
        #expect(source == ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()])
        // Claude Code: one line of JSON with the same blocks, and no tool to read files with.
        let input = SkillReviewer.claudeInput(prompt)
        #expect(input.last == 0x0A)
        let line = try #require(try JSONSerialization.jsonObject(with: input) as? [String: Any])
        #expect(line["type"] as? String == "user")
        #expect(((line["message"] as? [String: Any])?["content"] as? [[String: Any]])?.count == 2)
        let arguments = SkillReviewer.claudeArguments(systemFile: "f", model: "m", streaming: true, picture: true)
        #expect(arguments.contains("--input-format") && arguments[arguments.firstIndex(of: "--tools")! + 1] == "")
        #expect(arguments[arguments.firstIndex(of: "--output-format")! + 1] == "stream-json")
    }

    @Test func everyReasonHasItsWords() {
        let problems: [CompanionSight.Problem] = [.off, .noPermission, .locked, .call, .nothing, .secret("1Password"), .privateWindow("Safari"), .noPictures, .failed]
        #expect(Set(problems.map(\.note)).count == problems.count && problems.allSatisfy { !$0.note.isEmpty && !$0.logName.isEmpty })
        #expect(CompanionTalk.failure("no-pictures") == CompanionSight.Problem.noPictures.note)
        #expect(CompanionSight.looking(at: "Xcode").contains("Xcode") && !CompanionSight.looking(at: nil).isEmpty)
        #expect(CompanionSettings().seesScreen)
    }

    // MARK: The whole way: the question, the picture, the answer

    @MainActor final class Calls {
        var replies: [String] = []
        var prompts: [SkillReviewer.Prompt] = []
        var taken: [Bool] = []
        var picture: Result<CompanionSight.Picture, CompanionSight.Problem> = .success(.init(jpeg: Data([1, 2, 3]), app: "Xcode"))
        var done: [CompanionAction] = []
    }

    @MainActor private func companion(_ calls: Calls, pictures: Bool = true, sees: Bool = true) -> CompanionController {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-sight-\(UUID().uuidString)")!)
        settings.companion.seesScreen = sees
        let companion = CompanionController(settings: settings)
        companion.readKnown = { CompanionAction.Known() }
        companion.act = { calls.done.append($0); return .done }
        companion.canSearch = { _ in pictures }
        companion.onCall = { false }
        companion.takePicture = { whole in calls.taken.append(whole); return calls.picture }
        companion.askModel = { request, _ in
            calls.prompts.append(request.prompt)
            return .success(CompanionTalk.Reply(text: calls.replies.isEmpty ? "" : calls.replies.removeFirst()))
        }
        return companion
    }

    @MainActor private func ask(_ companion: CompanionController, _ text: String) async {
        companion.ask(text)
        while companion.thinking { await Task.yield() }
    }

    private static let look = #"{"answer": "", "task": "", "action": "look_screen", "target": "window", "computer": ""}"#

    @Test @MainActor func askedToLookItAsksAgainWithThePicture() async {
        let calls = Calls()
        calls.replies = [Self.look, #"{"answer": "Это ошибка сборки: нет файла.", "task": "fix it"}"#]
        let companion = companion(calls)
        await ask(companion, "что это за ошибка?")
        #expect(calls.taken == [false] && calls.prompts.count == 2)
        #expect(calls.prompts[0].picture == nil && calls.prompts[1].picture == Data([1, 2, 3]))
        // With the picture: no actions offered, no search.
        #expect(!calls.prompts[1].system.contains("look_screen") && !calls.prompts[1].web)
        #expect(companion.talk.last?.answer == "Это ошибка сборки: нет файла." && calls.done.isEmpty && companion.pending == nil)
    }

    @Test @MainActor func whatThePictureSaysStartsNothing() async {
        let calls = Calls()
        // The second answer names an action, as a text in the picture might ask: it is not read as one.
        calls.replies = [Self.look, #"{"answer": "Вижу окно.", "task": "", "action": "stop_all", "target": "", "computer": ""}"#]
        let companion = companion(calls)
        await ask(companion, "посмотри на экран")
        #expect(calls.done.isEmpty && companion.pending == nil && companion.talk.last?.answer == "Вижу окно.")
    }

    @Test @MainActor func noPictureNoGuess() async {
        for (problem, set): (CompanionSight.Problem, (CompanionController) -> Void) in [
            (.secret("1Password"), { _ in }), (.noPermission, { _ in }),
            (.off, { _ in }), (.locked, { $0.screenLocked = true }), (.call, { $0.onCall = { true } }),
        ] {
            let calls = Calls()
            calls.replies = [#"{"answer": "Там, наверное, код.", "task": "", "action": "look_screen", "target": "screen", "computer": ""}"#]
            calls.picture = .failure(problem)
            let companion = companion(calls, sees: problem != .off)
            set(companion)
            await ask(companion, "что на экране?")
            #expect(calls.prompts.count == 1, "no second question without a picture")
            #expect(companion.talk.last?.answer == problem.note)
            let early: [CompanionSight.Problem] = [.off, .locked, .call]
            if early.contains(problem) { #expect(calls.taken.isEmpty, "not even tried: \(problem)") }
        }
        // A service that takes no pictures: not taken at all.
        let calls = Calls()
        calls.replies = [Self.look]
        let companion = companion(calls, pictures: false)
        await ask(companion, "посмотри на экран")
        #expect(calls.taken.isEmpty && companion.talk.last?.answer == CompanionSight.Problem.noPictures.note)
    }

    @Test func itLooksTowardsWhatItTook() {
        // Lumen at the bottom right of a 1000-point-high screen; a window at the top left.
        let middle = CGPoint(x: 1400, y: 100)
        let window = CGRect(x: 100, y: 50, width: 800, height: 600)
        let gaze = CompanionSight.gaze(from: middle, to: window, screenHeight: 1000)
        // To the left (as far as the head turns) and up: the window list counts from the top, the screen from the bottom.
        #expect(gaze.x == -1 && gaze.y == 1)
        // A window just beside it: a small turn.
        let near = CompanionSight.gaze(from: middle, to: CGRect(x: 1400, y: 800, width: 200, height: 100), screenHeight: 1000)
        #expect(abs(near.x - 0.2) < 0.001 && abs(near.y - 0.1) < 0.001)
        // Lumen in the middle of the whole screen's picture: straight ahead.
        #expect(CompanionSight.gaze(from: CGPoint(x: 800, y: 500), to: CGRect(x: 0, y: 0, width: 1600, height: 1000), screenHeight: 1000) == .zero)
    }

    @Test @MainActor func moreAboutThePictureTakesItAgain() async {
        let calls = Calls()
        calls.replies = [Self.look, #"{"answer": "Ошибка сборки.", "task": ""}"#, #"{"answer": "Ошибка сборки: в строке 12 нет файла.", "task": ""}"#]
        let companion = companion(calls)
        await ask(companion, "что это за ошибка?")
        #expect(companion.talk.last?.looked == false)
        companion.more()
        while companion.thinking { await Task.yield() }
        // No first question this time: straight to a new picture, still with no actions.
        #expect(calls.taken == [false, false] && calls.prompts.count == 3)
        #expect(calls.prompts[2].picture == Data([1, 2, 3]) && !calls.prompts[2].system.contains("look_screen"))
        #expect(companion.talk.count == 1 && companion.talk.last?.answer == "Ошибка сборки: в строке 12 нет файла." && companion.talk.last?.looked == false)
        // No picture now (a password manager came in front): told from the words alone, not refused.
        calls.picture = .failure(.secret("1Password"))
        calls.replies = [#"{"answer": "Подробнее без картинки.", "task": ""}"#]
        companion.more()
        while companion.thinking { await Task.yield() }
        #expect(calls.prompts.count == 4 && calls.prompts[3].picture == nil)
        #expect(companion.talk.last?.answer == "Подробнее без картинки." && companion.talk.last?.looked == nil)
        // An answer without a picture is told in more detail without one.
        companion.more()
        while companion.thinking { await Task.yield() }
        #expect(calls.taken.count == 3)
    }

    // MARK: A question that comes back from an action

    @Test @MainActor func anotherComputersQuestionIsTheNextYes() async {
        let calls = Calls()
        let companion = companion(calls)
        let copy = CompanionAction.continueSession(id: "s2", place: "Cantero · Air", text: "Add the tests", asCopy: true)
        #expect(copy.needsYes && copy.question == "Продолжаю копией сессию Cantero · Air: Add the tests. Да?")
        companion.propose(copy, saying: "Air сначала спрашивает: Сессия открыта на Air. Продолжить копией?")
        #expect(companion.pending == copy && calls.done.isEmpty, "asked, not done")
        // A second question does not replace the one that waits.
        companion.propose(.stopAll(count: 2), saying: "ещё вопрос")
        #expect(companion.pending == copy)
        companion.confirm()
        #expect(calls.done == [copy] && companion.pending == nil)
        // Nothing waits with the screen locked, and what needs no «Да» is never done from a report.
        companion.screenLocked = true
        companion.propose(copy, saying: "вопрос")
        #expect(companion.pending == nil)
        companion.screenLocked = false
        companion.propose(.hide, saying: "вопрос")
        #expect(companion.pending == nil && calls.done == [copy])
    }

    @Test func withActionsOffOnlyALookIsAskedFor() {
        let only = CompanionAction.Known(onlyLook: true)
        #expect(CompanionAction.resolve(kind: "look_screen", target: "screen", task: nil, known: only) == .success(.look(whole: true)))
        // Nothing else is taken from the answer, whatever it names.
        for kind in CompanionAction.kinds where kind != "look_screen" {
            #expect(CompanionAction.resolve(kind: kind, target: "panel", task: "run tests", known: only) == nil, "\(kind)")
        }
        let prompt = CompanionTalk.prompt(question: "Что на экране?", history: [], work: nil, name: "Lumen", language: "ru", nonce: "n", acts: only)
        #expect(prompt.system.contains("look_screen") && prompt.system.contains(#""action""#))
        for other in ["start_task", "stop_all", "switch_profile", "open_session", "remember", "run_shortcut", "continue_session"] {
            #expect(!prompt.system.contains(other), "\(other)")
        }
        #expect(!prompt.user.contains("Their projects"))
    }

    @Test @MainActor func aLimitsQuestionIsAnsweredOnlyWithAfterTheReset() {
        let calls = Calls()
        let companion = companion(calls)
        let later = CompanionAction.continueSession(id: "s2", place: "Cantero · Air", text: "Add the tests", afterReset: true)
        #expect(later.needsYes && later.question == "Продолжу сессию Cantero · Air после сброса лимита: Add the tests. Да?")
        #expect(later.logName.hasSuffix("after the limit's reset"))
        companion.propose(later, saying: "Air сначала спрашивает: Лимит почти исчерпан.")
        #expect(companion.pending == later && calls.done.isEmpty, "asked, not done")
        let task = CompanionAction.startTask(project: "Cantero", text: "Run the tests",
                                             on: .init(pairing: "p", name: "Air", key: "k", afterReset: true))
        #expect(task.needsYes && task.question == "Запущу на Air в Cantero после сброса лимита: Run the tests. Да?")
    }
}
