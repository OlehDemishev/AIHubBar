import Foundation

/// The demo copy's scene `companion` (`scripts/demo.sh companion`): Lumen on the desktop with a sample conversation, so
/// the chat, the comic bubble and the break reminder (SPEC-companion-life stage 1) can be seen and recorded without a
/// model or a microphone. `AIHUBBAR_DEMO_COMPANION` picks the moment: `chat` (default), `thinking`, `break`, `actions`
/// — the skeleton's actions one after another (SPEC-companion-life stage 2) — `walk`, strolls along the bottom of the
/// screen one after another (stage 3), `windows`, strolls to the windows on the screen (stage 4), `icons`, hops over the Dock's icons and hangs under the menu bar in turn
/// (stage 5; the copy has no Accessibility permission, so the icons are pretend ones along the Dock's strip), `ride`, long strolls from one
/// side of the screen to the other by the elevator (stage 7; with a second screen — to that screen and back, stage 12), `tools`, strolls onto the windows' top edges by the ladder
/// or the grapnel (stage 8), or `rest`, standing in a mood that lasts, to measure
/// what that costs (§11); `AIHUBBAR_DEMO_FIGURE` the figure. Answers
/// to new questions are canned and written out word by word. The samples are not translated: Russian in a Russian
/// copy, English otherwise.
@MainActor
enum DemoCompanion {
    static let momentVariable = "AIHUBBAR_DEMO_COMPANION"
    static let figureVariable = "AIHUBBAR_DEMO_FIGURE"

    static func show(in app: AppContainer) {
        // Only the conversation's bubble: the sample sessions' requests and waits keep to the mood.
        app.settings.companion.events = []
        if let figure = ProcessInfo.processInfo.environment[figureVariable].flatMap(CompanionFigure.init(rawValue:)) {
            app.settings.companion.figure = figure
        }
        let russian = Locale.preferredLanguages.first?.hasPrefix("ru") ?? false
        app.companion.askModel = { _, partial in
            let answer = russian
                ? "Можно. Скажите, что сделать, и я предложу это как задачу — запустите её кнопкой."
                : "Sure. Tell me what to do and I'll propose it as a task — start it with the button."
            var shown = ""
            for word in answer.split(separator: " ") {
                try? await Task.sleep(for: .milliseconds(140))
                shown += (shown.isEmpty ? "" : " ") + word
                partial(shown)
            }
            return .success(CompanionTalk.Reply(text: answer))
        }
        let moment = ProcessInfo.processInfo.environment[momentVariable] ?? "chat"
        let now = Date.now
        let talk = russian ? [
            CompanionExchange(question: "Как там мои сессии?",
                              answer: "Две работают: «Атлас» пишет тесты, «Маяк» собирает сборку. Одна ждёт вашего ответа — про миграцию базы.",
                              at: now.addingTimeInterval(-90)),
            CompanionExchange(question: "А лимит?",
                              answer: "Пятичасовое окно занято на 57 %, сброс через 3 ч 20 мин. Если не спешить, хватит до вечера.",
                              at: now.addingTimeInterval(-40)),
        ] : [
            CompanionExchange(question: "How are my sessions?",
                              answer: "Two are working: «Atlas» writes tests, «Beacon» builds. One waits for your answer about the database migration.",
                              at: now.addingTimeInterval(-90)),
            CompanionExchange(question: "And the limit?",
                              answer: "The five-hour window is 57 % used, it resets in 3 h 20 min. Enough until the evening if you take it easy.",
                              at: now.addingTimeInterval(-40)),
        ]
        app.companion.showDemo(talk: talk, moment: moment, question: russian ? "А что можешь сделать сам?" : "What can you do yourself?")
        AppLog.info("Demo: Lumen, moment «\(moment)»")
    }
}
