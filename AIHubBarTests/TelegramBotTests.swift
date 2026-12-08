import Foundation
import Testing
@testable import AIHubBar

/// The «Telegram» bot (docs/specs/SPEC-telegram.md): updates, button data, commands and screens. No real tokens here.
struct TelegramBotTests {
    private func data(_ results: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true, "result": results])
    }

    // MARK: Updates

    @Test func readsMessagesAndPresses() throws {
        let (updates, next) = BotUpdate.parse(try data([
            ["update_id": 5, "message": ["message_id": 1, "date": 1_700_000_000, "text": "/menu",
                                         "chat": ["id": 42, "type": "private"], "from": ["id": 42]]],
            ["update_id": 6, "callback_query": ["id": "c1", "data": "nav:mac", "from": ["id": 42],
                                                "message": ["message_id": 9, "chat": ["id": 42, "type": "private"]]]],
            // Kinds the bot doesn't read still move the offset.
            ["update_id": 8, "edited_message": ["text": "x"]],
            ["update_id": 7, "message": ["message_id": 2, "chat": ["id": 42, "type": "private"]]],
        ]))
        #expect(next == 9)
        #expect(updates == [
            BotUpdate(updateID: 5, chatID: "42", fromID: "42", isPrivate: true, date: Date(timeIntervalSince1970: 1_700_000_000), kind: .message(text: "/menu", messageID: 1)),
            BotUpdate(updateID: 6, chatID: "42", fromID: "42", isPrivate: true, date: nil, kind: .press(callbackID: "c1", data: "nav:mac", messageID: 9)),
        ])
        #expect(BotUpdate.parse(Data("garbage".utf8)).updates.isEmpty)
        #expect(BotUpdate.parse(Data(#"{"ok":false,"error_code":409}"#.utf8)).nextOffset == nil)
    }

    @Test func onlyTheBoundPrivateChat() throws {
        let (updates, _) = BotUpdate.parse(try data([
            ["update_id": 1, "message": ["text": "/clean", "chat": ["id": 42, "type": "private"], "from": ["id": 42]]],
            // A stranger who found the bot.
            ["update_id": 2, "message": ["text": "/clean", "chat": ["id": 99, "type": "private"], "from": ["id": 99]]],
            // The owner, but in a group the bot was added to.
            ["update_id": 3, "message": ["text": "/clean", "chat": ["id": -100, "type": "group"], "from": ["id": 42]]],
            // A press on an old message that came without it.
            ["update_id": 4, "callback_query": ["id": "c", "data": "nav:home", "from": ["id": 42]]],
        ]))
        #expect(updates.map { $0.isFrom(chat: "42") } == [true, false, false, true])
        #expect(!updates[0].isFrom(chat: ""))
    }

    @Test func oldMessagesAreStale() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func message(minutesAgo: Double?) -> BotUpdate {
            BotUpdate(updateID: 1, chatID: "1", fromID: "1", isPrivate: true,
                      date: minutesAgo.map { now.addingTimeInterval(-$0 * 60) }, kind: .message(text: "/report", messageID: nil))
        }
        #expect(!message(minutesAgo: 29).isStale(now: now))
        #expect(message(minutesAgo: 31).isStale(now: now))
        #expect(!message(minutesAgo: nil).isStale(now: now))
    }

    // MARK: Button data

    @Test func routesRoundTrip() {
        let routes: [BotRoute] = BotScreen.allCases.map(BotRoute.show) + [
            .report(ai: true, hours: nil), .report(ai: false, hours: nil), .report(ai: true, hours: 3),
            .cleanupCheck, .cleanupAsk, .cleanupRun, .allCommands, .answer(requestID: "0f3a9c", allow: true),
            .answer(requestID: "0f3a9c", allow: false), .menuToggle(.screen(.reports)),
            .menuToggle(.command("0f3a9c2e-1111-4222-8333-444455556666")), .menuColumns(2), .menuColumns(3), .menuDone,
            .runCommand("0f3a9c2e-1111-4222-8333-444455556666"), .requestDetails("0f3a9c"), .limitAlerts(true), .limitAlerts(false),
            .taskProject("0a1b2c3d"), .taskGo, .taskCancel, .taskForce, .taskAfterReset, .taskWorktree,
            .runLog("0f3a9c2e-1111-4222-8333-444455556666"), .runStopAsk("0f3a9c2e-1111-4222-8333-444455556666"),
            .runStop("0f3a9c2e-1111-4222-8333-444455556666"), .runReview("0f3a9c2e-1111-4222-8333-444455556666"),
            .runHandOver("0f3a9c2e-1111-4222-8333-444455556666"), .event(.limitAlerts), .event(.weeklySummary),
            .quiet(nil), .quiet(QuietHours(from: 23, to: 8)), .mute(true), .mute(false), .keepAwake(true), .keepAwake(false),
            .choose(requestID: "0f3a9c2e-1111-4222-8333-444455556666", option: 0), .choose(requestID: "0f3a9c", option: 3),
        ]
        for route in routes {
            #expect(BotRoute(data: route.data) == route)
            #expect(route.data.utf8.count <= 64 && route.data.allSatisfy(\.isASCII))
        }
        // The approvals bot's buttons keep working.
        #expect(BotRoute(data: "allow:0f3a9c") == .answer(requestID: "0f3a9c", allow: true))
    }

    @Test func rejectsTamperedData() {
        for data in ["", "nav", "nav:nowhere", "nav:home:x", "rep:ai:0", "rep:ai:169", "rep:ai:three", "cln:rm", "cln",
                     "allow:../../x", "allow:", "drop:0f3a9c", String(repeating: "a", count: 65),
                     "mt:screen:menu", "mt:screen:nowhere", "mt:cmd:../x", "mt:", "mc:4", "md:x", "run:", "run:a b", "run:../x", "req:", "req:../x", "lim:maybe", "tsk:p:xyz", "tsk:p:0a1b2c3", "tsk:maybe", "rx:", "rx:../x", "ev:x", "qh:5:6", "qh:23", "mute:2", "ka:on"] {
            #expect(BotRoute(data: data) == nil, "\(data)")
        }
    }

    /// Only a confirmed cleanup cleans; screens and the confirmation itself do nothing.
    @Test func whatCountsAsAnAction() {
        #expect(!BotRoute.show(.home).isAction && !BotRoute.cleanupAsk.isAction && !BotRoute.allCommands.isAction)
        #expect(BotRoute.cleanupRun.isAction && BotRoute.cleanupCheck.isAction && BotRoute.report(ai: false, hours: nil).isAction)
        #expect(BotRoute.answer(requestID: "a", allow: true).isAction)
        #expect(BotRoute.runCommand("a").isAction && !BotRoute.menuToggle(.screen(.mac)).isAction && !BotRoute.menuDone.isAction)
    }

    // MARK: The bottom menu

    private let deploy = QuickCommand(id: "0f3a9c2e-1111-4222-8333-444455556666", title: "Собрать <Cantero>", kind: .script, value: "make")
    private let downloads = QuickCommand(id: "aa00bb11-1111-4222-8333-444455556666", title: "Загрузки", kind: .open, value: "~/Downloads")

    @Test func bottomMenuStaysAndReadsBack() throws {
        let menu = BotMenu(BotMenuConfig(), commands: [])
        let markup = menu.replyMarkup
        #expect(markup["is_persistent"] as? Bool == true && markup["resize_keyboard"] as? Bool == true)
        let rows = try #require(markup["keyboard"] as? [[[String: String]]])
        #expect(rows.map { $0.map { $0["text"] } } == [["🏠 Главная", "🤖 Сессии"], ["🚀 Задача", "⏳ Лимиты"], ["📊 Отчёты", "🧹 Мак"], ["⚙️ Настройки", "❓ Команды"]])
        for screen in BotScreen.menuScreens {
            #expect(menu.item(forText: BotMenu.title(screen)) == .screen(screen))
        }
        #expect(menu.item(forText: " 🧹 Мак ") == .screen(.mac))
        #expect(menu.item(forText: "Мак") == nil && menu.item(forText: "/menu") == nil)
    }

    @Test func ownMenuWithQuickCommands() throws {
        var config = BotMenuConfig(items: ["screen:mac", "cmd:\(deploy.id)", "cmd:deleted-command", "screen:nowhere", "cmd:\(downloads.id)"], columns: 3)
        let menu = BotMenu(config, commands: [deploy, downloads])
        // 🏠 comes back first; a deleted command and an unknown screen drop out.
        #expect(menu.entries.map(\.title) == ["🏠 Главная", "🧹 Мак", "▶️ Собрать <Cantero>", "▶️ Загрузки"])
        #expect(menu.rows.map(\.count) == [3, 1])
        #expect(menu.item(forText: "▶️ Загрузки") == .command(downloads.id))
        // Two commands with one title stay apart.
        let twin = QuickCommand(id: "bb00cc11-1111-4222-8333-444455556666", title: "Загрузки", kind: .open, value: "~")
        config.items.append("cmd:\(twin.id)")
        let twins = BotMenu(config, commands: [deploy, downloads, twin])
        #expect(twins.item(forText: "▶️ Загрузки 2") == .command(twin.id))
        #expect(BotMenu(BotMenuConfig(items: [], columns: 7), commands: []).columns == 3)
    }

    @Test func homeCantBeRemovedAndOrderMoves() {
        var config = BotMenuConfig()
        config.toggle(.screen(.home))
        #expect(config.contains(.screen(.home)) && config.items.first == "screen:home")
        config.toggle(.screen(.reports))
        #expect(!config.contains(.screen(.reports)))
        config.toggle(.command(deploy.id))
        config.move(.command(deploy.id), by: -1)
        #expect(config.items == ["screen:home", "screen:sessions", "screen:task", "screen:limits", "screen:mac", "screen:settings", "cmd:\(deploy.id)", "screen:help"])
        config.move(.command(deploy.id), by: -10)
        #expect(config.items.first == "cmd:\(deploy.id)")
    }

    @Test func profilesCanHaveTheirOwnMenu() {
        var settings = TelegramBotSettings()
        #expect(settings.menu(for: "work") == BotMenuConfig())
        var common = BotMenuConfig()
        common.columns = 3
        settings.setMenu(common, for: nil)
        settings.setOwnMenu(true, for: "texts")
        #expect(settings.hasOwnMenu("texts") && settings.menu(for: "texts").columns == 3)
        settings.setMenu(BotMenuConfig(items: ["screen:home"], columns: 2), for: "texts")
        #expect(settings.menu(for: "texts").items == ["screen:home"] && settings.menu(for: "work").columns == 3)
        settings.setOwnMenu(false, for: "texts")
        #expect(settings.profileMenus == nil && settings.menu(for: "texts").columns == 3)
        // Back to the default four: nothing stored.
        settings.setMenu(BotMenuConfig(), for: nil)
        #expect(settings.menu == nil)
    }

    @Test func menuSetupScreen() {
        var config = BotMenuConfig()
        config.items.append("cmd:\(deploy.id)")
        let screen = BotScreens.menuSetup(config, commands: [deploy, downloads], profile: "Тексты <x>")
        let titles = screen.buttons.flatMap { $0 }.map(\.title)
        #expect(titles.contains("✅ 📊 Отчёты") && titles.contains("✅ ▶️ Собрать <Cantero>") && titles.contains("☐ ▶️ Загрузки"))
        #expect(!titles.contains { $0.contains("Главная") })
        #expect(screen.html.contains("Тексты &lt;x&gt;"))
        #expect(screen.buttons.flatMap { $0 }.map(\.route).contains(.menuColumns(3)))
        #expect(screen.buttons.last?.first?.route == .menuDone)
    }

    @Test func commandConfirmationAndResult() {
        #expect(BotScreens.confirmCommand(deploy).buttons[0].map(\.route) == [.runCommand(deploy.id), .show(.home)])
        #expect(BotScreens.confirmCommand(deploy).html.contains("Собрать &lt;Cantero&gt;"))
        #expect(BotScreens.commandResult(deploy, ok: false, text: "a < b").contains("❌ <b>Собрать &lt;Cantero&gt;</b>\n<code>a &lt; b</code>"))
        #expect(!BotScreens.commandResult(downloads, ok: true, text: "").contains("<code>"))
    }

    /// A message has inline buttons or the bottom menu, never both.
    @Test func menuCarrierHasNoInlineButtons() {
        var message = BotScreens.home(BotHomeState(macName: "Mac", working: 0, waiting: 0, runs: 0), now: .now)
        #expect(message.replyMarkup["inline_keyboard"] != nil)
        message.menu = BotMenu(BotMenuConfig(), commands: [])
        #expect(message.replyMarkup["inline_keyboard"] == nil && message.replyMarkup["keyboard"] != nil)
    }

    // MARK: Commands

    @Test func commandsAsInBotPy() {
        #expect(BotCommand(text: "hello") == nil)
        #expect(BotCommand(text: "/menu") == .menu)
        #expect(BotCommand(text: "/start") == .start(code: nil))
        #expect(BotCommand(text: "/start 123456") == .start(code: "123456"))
        #expect(BotCommand(text: "/report") == .report(ai: true, hours: nil))
        #expect(BotCommand(text: "/report@my_bot 3") == .report(ai: true, hours: 3))
        #expect(BotCommand(text: "/status 1,5") == .report(ai: false, hours: 1.5))
        #expect(BotCommand(text: "/report 1000") == .report(ai: true, hours: 168))
        #expect(BotCommand(text: "/report 0") == .report(ai: true, hours: 0.25))
        #expect(BotCommand(text: "/report three") == .badHours)
        #expect(BotCommand(text: "/report nan") == .badHours)
        #expect(BotCommand(text: "/clean") == .clean(check: false))
        #expect(BotCommand(text: "/clean check") == .clean(check: true))
        #expect(BotCommand(text: "/HELP") == .help)
        #expect(BotCommand(text: "/rm") == .unknown)
        #expect(BotCommand(text: "/cancel") == .cancel)
        #expect(BotCommand.menuList.map(\.command) == ["menu", "report", "status", "clean", "run", "journal", "help"])
        #expect(BotCommand(text: "/run Air app go") == .remoteRun("Air app go"))
    }

    // MARK: Screens

    @Test func homeShowsTheMacAndEscapes() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let screen = BotScreens.home(BotHomeState(
            macName: "Mac <mini>",
            session: UsageWindow(key: "five_hour", title: "", utilization: 41.6, resetsAt: now.addingTimeInterval(130 * 60)),
            week: UsageWindow(key: "seven_day", title: "", utilization: 12, resetsAt: nil),
            working: 2, waiting: 1, runs: 3
        ), now: now)
        #expect(screen.html.contains("Mac &lt;mini&gt;"))
        #expect(screen.html.contains("42 %") && screen.html.contains("12 %") && screen.html.contains("2 ч 10 мин"))
        #expect(screen.html.contains("2 работают, 1 ждут") && screen.html.contains("Фоновые задачи: 3"))
        #expect(screen.buttons.flatMap { $0 }.map(\.route) == [.show(.sessions), .show(.task), .show(.limits), .show(.reports), .show(.mac), .show(.home), .show(.help)])
        let rows = try #require(screen.replyMarkup["inline_keyboard"] as? [[[String: String]]])
        #expect(rows.first?.map { $0["callback_data"] } == ["nav:sessions", "nav:task"])
    }

    @Test func homeWithoutLimits() {
        let screen = BotScreens.home(BotHomeState(macName: "Mac", working: 0, waiting: 0, runs: 0), now: .now)
        #expect(screen.html.contains("лимиты ещё не загружены"))
    }

    @Test func reportsScreen() {
        let screen = BotScreens.reports(job: "Готовлю <отчёт>", otherBot: true)
        #expect(screen.html.contains("_daily-report/config.json") && screen.html.contains("Готовлю &lt;отчёт&gt;"))
        #expect(screen.buttons[1].map(\.route) == [.report(ai: true, hours: 1), .report(ai: true, hours: 3), .report(ai: true, hours: 24)])
        #expect(!BotScreens.reports(job: nil, otherBot: false).html.contains("config.json"))
    }

    @Test func cleanupAsksFirst() {
        #expect(BotScreens.mac(freeBytes: nil, job: nil).buttons[0].map(\.route) == [.cleanupCheck, .cleanupAsk])
        #expect(BotScreens.cleanupConfirm.buttons[0].map(\.route) == [.cleanupRun, .show(.mac)])
    }

    @Test func helpOffersAllCommandsWhenThereAreSome() {
        #expect(BotScreens.help(hasAllCommands: true).buttons.first?.first?.route == .allCommands)
        #expect(BotScreens.help(hasAllCommands: false).buttons.flatMap { $0 }.map(\.route) == [.show(.menu), .show(.home)])
        #expect(BotScreens.help(hasAllCommands: false).html.contains("/clean"))
    }

    @Test func cleanupOutputIsCutAndEscaped() {
        let output = (1...30).map { "  line <\($0)>" }.joined(separator: "\n")
        let html = BotScreens.cleanupOutput(output)
        #expect(html.hasPrefix("<pre>line &lt;1&gt;\n") && html.contains("line &lt;25&gt;") && !html.contains("line &lt;26&gt;"))
        #expect(html.contains("ещё 5 строк"))
        #expect(BotScreens.cleanupOutput("").contains("нет вывода"))
        #expect(BotScreens.failure("Отчёт не получился", output: "a\nb <c>").contains("<code>a\nb &lt;c&gt;</code>"))
    }

    @Test func hoursSinceTheMorningReport() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        func at(_ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: hour, minute: minute)))
        }
        #expect(BotScreens.hoursSinceMorning(now: try at(13, 0), calendar: calendar) == 3)
        // Right after the report and before it: since yesterday's.
        #expect(abs(BotScreens.hoursSinceMorning(now: try at(10, 3), calendar: calendar) - 24.05) < 0.001)
        #expect(BotScreens.hoursSinceMorning(now: try at(8, 0), calendar: calendar) == 22)
        #expect(BotScreens.hoursText(0.5) == "30 мин")
        #expect(BotScreens.hoursText(3) == "3 ч")
        #expect(BotScreens.hoursText(1.5).hasPrefix("1") && BotScreens.hoursText(1.5).hasSuffix("5 ч"))
    }
}

/// Stage 2 (docs/specs/SPEC-telegram.md §8): 🤖 sessions with permission requests, ⏳ limits.
struct TelegramSessionsLimitsTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let request = ApprovalRequest(id: "0f3a9c", sessionID: "s1", project: "Ambo", tool: "Bash",
                                          summary: "rm -rf build && echo <ok>", created: 1_699_999_000, pid: nil)

    @Test func waitingSessionsComeFirst() {
        let screen = BotScreens.sessions([
            BotSessionLine(project: "ClaudePult", agent: "Claude", waiting: false, detail: "Правит TelegramBot.swift", since: now.addingTimeInterval(-120)),
            BotSessionLine(project: "Ambo <x>", agent: "Codex", waiting: true, detail: "Ждёт ответа", since: nil),
        ], requests: [], canAnswer: true, now: now)
        let lines = screen.html.split(separator: "\n").map(String.init)
        #expect(lines[1].hasPrefix("✋ <b>Ambo &lt;x&gt;</b> · Codex"))
        #expect(screen.html.contains("⚙️ <b>ClaudePult</b> · Claude"))
        #expect(screen.buttons.flatMap { $0 }.map(\.route) == [.show(.sessions), .show(.home)])
        #expect(BotScreens.sessions([], requests: [], canAnswer: true, now: now).html.contains("Сессий сейчас нет"))
    }

    @Test func requestsAreNumberedWithAnswers() {
        let lines = [BotRequestLine(id: "0f3a9c", project: "Ambo", tool: "Bash", summary: "rm -rf <build>"),
                     BotRequestLine(id: "1b2c3d", project: "Cantero", tool: "Edit", summary: "")]
        let screen = BotScreens.sessions([], requests: lines, canAnswer: true, now: now)
        #expect(screen.html.contains("1. <b>Ambo</b>: Bash — <code>rm -rf &lt;build&gt;</code>"))
        #expect(screen.buttons[0].map(\.route) == [.answer(requestID: "0f3a9c", allow: true), .answer(requestID: "0f3a9c", allow: false), .requestDetails("0f3a9c")])
        #expect(screen.buttons[1].map(\.title) == ["✅ 2", "❌ 2", "ℹ️ 2"])
        // Not allowed to answer from here: details only, and why.
        let locked = BotScreens.sessions([], requests: lines, canAnswer: false, now: now)
        #expect(locked.buttons[0].map(\.route) == [.requestDetails("0f3a9c")] && locked.html.contains("🔒"))
    }

    @Test func requestMessageAndItsEnd() {
        let open = BotScreens.request(request, project: "Ambo", canAnswer: true)
        #expect(open.html.contains("<b>Ambo</b>") && open.html.contains("&lt;ok&gt;"))
        #expect(open.buttons[0].map(\.route) == [.answer(requestID: "0f3a9c", allow: true), .answer(requestID: "0f3a9c", allow: false), .requestDetails("0f3a9c")])
        #expect(BotScreens.request(request, project: "Ambo", canAnswer: false).buttons[0].map(\.route) == [.requestDetails("0f3a9c")])
        #expect(BotScreens.requestClosed(request, project: "Ambo", outcome: true).html.hasSuffix("✅ Разрешено"))
        #expect(BotScreens.requestClosed(request, project: "Ambo", outcome: false).html.hasSuffix("❌ Отклонено"))
        #expect(BotScreens.requestClosed(request, project: "Ambo", outcome: nil).buttons.isEmpty)
        let details = BotScreens.requestDetails(request, project: "Ambo", task: "Почини <сборку>", folder: "/tmp/ambo", canAnswer: true)
        #expect(details.html.contains("<pre>rm -rf build &amp;&amp; echo &lt;ok&gt;</pre>") && details.html.contains("Почини &lt;сборку&gt;"))
        #expect(details.buttons.count == 2)
    }

    /// A question with options (`AskUserQuestion`, Codex's `requestUserInput`): never «Разрешить»; one question with one
    /// answer gets its options as buttons, anything else is answered in AI Hub Bar or on the phone.
    @Test func aQuestionShowsItsOptionsNotAllow() {
        var question = ApprovalRequest(id: "0f3a9c", sessionID: "s1", project: "Ambo", tool: "AskUserQuestion", summary: "Где хранить кэш?",
                                       created: 0, pid: nil, agent: "claude",
                                       questions: [ApprovalQuestion(question: "Где хранить кэш?", header: "Кэш", multi: false,
                                                                    options: [.init(label: "В памяти", description: "Быстро"), .init(label: "На диске")])])
        let open = BotScreens.request(question, project: "Ambo", canAnswer: true)
        #expect(open.html.contains("Claude спрашивает") && open.html.contains("<b>Где хранить кэш?</b>") && open.html.contains("1. В памяти — Быстро"))
        #expect(open.buttons.map { $0.map(\.route) } == [[.choose(requestID: "0f3a9c", option: 0)], [.choose(requestID: "0f3a9c", option: 1)],
                                                         [.answer(requestID: "0f3a9c", allow: false)], [.requestDetails("0f3a9c")]])
        #expect(open.buttons[0][0].title == "1. В памяти")
        #expect(!open.buttons.joined().contains { $0.route == .answer(requestID: "0f3a9c", allow: true) })
        #expect(TelegramApprovalText.choices(question) == ["В памяти", "На диске"])
        #expect(BotScreens.requestClosed(question, project: "Ambo", outcome: true).html.hasSuffix("✅ Ответ на вопрос"))
        let details = BotScreens.requestDetails(question, project: "Ambo", task: "кэш", folder: "/tmp/ambo", canAnswer: true)
        #expect(details.buttons.first?.first?.route == .choose(requestID: "0f3a9c", option: 0) && details.html.contains("2. На диске"))

        // Several answers: no option buttons, «Отклонить» and where to answer.
        question.questions?[0].multi = true
        #expect(TelegramApprovalText.choices(question) == nil)
        let several = BotScreens.request(question, project: "Ambo", canAnswer: true)
        #expect(several.buttons.map { $0.map(\.route) } == [[.answer(requestID: "0f3a9c", allow: false)], [.requestDetails("0f3a9c")]])
        #expect(several.html.contains(TelegramApprovalText.answerElsewhere))
        #expect(Availability.Released.phoneApp || !several.html.contains("телефон"), "no phone until its app is out")
        #expect(BotScreens.request(question, project: "Ambo", canAnswer: false).buttons.map { $0.map(\.route) } == [[.requestDetails("0f3a9c")]])

        // In the list: ❌ and ℹ️ only.
        let screen = BotScreens.sessions([], requests: [BotRequestLine(id: "0f3a9c", project: "Ambo", tool: "Claude спрашивает",
                                                                       summary: "Где?", question: true)], canAnswer: true, now: now)
        #expect(screen.buttons[0].map(\.title) == ["❌ 1", "ℹ️ 1"])

        // The separate approvals bot: «Отклонить» only.
        let rows = TelegramApprovalText.keyboard(question)["inline_keyboard"] as? [[[String: String]]]
        #expect(rows?.joined().map { $0["callback_data"] } == ["deny:0f3a9c"])
        #expect(BotRoute(data: "opt:4:0f3a9c") == nil && BotRoute(data: "opt:-1:0f3a9c") == nil && BotRoute(data: "opt:1:../x") == nil)
    }

    @Test func limitsOfEveryService() {
        let screen = BotScreens.limits([
            BotLimitService(title: "Claude", windows: [
                .init(title: "Сессия", percent: 42, resetsAt: now.addingTimeInterval(130 * 60), runsOutAt: now.addingTimeInterval(60 * 60)),
                .init(title: "Неделя", percent: 12),
            ]),
            BotLimitService(title: "OpenRouter", windows: [.init(title: "Баланс", detail: "$4.20")]),
            BotLimitService(title: "Gemini", windows: [], error: "Нет ключа", isStale: true),
        ], alertsOn: true, thresholds: [50, 80, 95], now: now)
        #expect(screen.html.contains("Сессия <code>▓▓▓▓░░░░░░</code> 42 %") && screen.html.contains("2 ч 10 мин"))
        #expect(screen.html.contains("кончится к") && screen.html.contains("Баланс $4.20"))
        #expect(screen.html.contains("⚠️ Нет ключа") && screen.html.contains("устарело"))
        #expect(screen.html.contains("50/80/95 %"))
        #expect(screen.buttons[0].first?.route == .limitAlerts(false))
        #expect(BotScreens.limits([], alertsOn: false, thresholds: [80], now: now).buttons[0].first?.route == .limitAlerts(true))
        #expect(BotScreens.bar(0) == "░░░░░░░░░░" && BotScreens.bar(100) == "▓▓▓▓▓▓▓▓▓▓" && BotScreens.bar(140) == "▓▓▓▓▓▓▓▓▓▓")
    }
}

/// Stage 3 (docs/specs/SPEC-telegram.md §8): 🚀 a task in the background, run control.
struct TelegramTasksTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func run(_ id: String, _ state: BackgroundRun.State, pr: String? = nil, paused: Bool = false) -> BotRunLine {
        BotRunLine(id: id, project: "Ambo <x>", task: "Почини сборку", state: state, paused: paused,
                   startedAt: now.addingTimeInterval(-12 * 60), pullRequestURL: pr)
    }

    @Test func projectKeysAreShortAndStable() {
        let key = BotRoute.projectKey("/Users/me/Projects/Ambo")
        #expect(key.count == 8 && key.allSatisfy(\.isHexDigit))
        #expect(key == BotRoute.projectKey("/Users/me/Projects/Ambo") && key != BotRoute.projectKey("/Users/me/Projects/Ambo2"))
        #expect(BotRoute(data: BotRoute.taskProject(key).data) == .taskProject(key))
    }

    @Test func taskScreenListsProjectsAndRuns() {
        let screen = BotScreens.task(
            projects: [BotTaskProject(key: "0a1b2c3d", name: "Ambo"), BotTaskProject(key: "0a1b2c3e", name: "Cantero"), BotTaskProject(key: "0a1b2c3f", name: "ClaudePult")],
            runs: [run("r-1", .running), run("r-2", .running, paused: true), run("r-3", .succeeded, pr: "https://github.com/me/ambo/pull/41")],
            locked: false, now: now
        )
        #expect(screen.buttons[0].map(\.route) == [.taskProject("0a1b2c3d"), .taskProject("0a1b2c3e")])
        #expect(screen.buttons[1].map(\.route) == [.taskProject("0a1b2c3f")])
        #expect(screen.buttons[2].map(\.route) == [.runLog("r-1"), .runStopAsk("r-1")])
        #expect(screen.html.contains("1. ⚙️ <b>Ambo &lt;x&gt;</b>: Почини сборку · 12 мин") && screen.html.contains("2. ⏸"))
        #expect(screen.html.contains("<a href=\"https://github.com/me/ambo/pull/41\">PR #41</a>"))
    }

    @Test func lockedOverTheSharedBot() {
        let screen = BotScreens.task(projects: [BotTaskProject(key: "0a1b2c3d", name: "Ambo")], runs: [run("r-1", .running)], locked: true, now: now)
        #expect(screen.html.contains("🔒"))
        #expect(!screen.buttons.flatMap { $0 }.contains { if case .taskProject = $0.route { true } else { false } })
        #expect(screen.buttons[0].map(\.route) == [.runLog("r-1")])
    }

    @Test func theTaskIsShownBackFirst() {
        let confirm = BotScreens.taskConfirm(project: "Ambo", text: "Почини <сборку>")
        #expect(confirm.html.contains("<blockquote>Почини &lt;сборку&gt;</blockquote>"))
        #expect(confirm.buttons[0].map(\.route) == [.taskGo, .taskCancel])
        #expect(BotScreens.taskQuestion("Сессия 92 %", limit: true).buttons.flatMap { $0 }.map(\.route) == [.taskForce, .taskAfterReset, .taskCancel])
        #expect(BotScreens.taskQuestion("Claude уже работает", limit: false).buttons[0].map(\.route) == [.taskWorktree, .taskCancel])
        #expect(BotRoute.taskGo.isAction && BotRoute.runStop("a").isAction && !BotRoute.taskProject("0a1b2c3d").isAction && !BotRoute.runStopAsk("a").isAction)
    }

    @Test func logTailAndStop() {
        let entries = (1...20).map { StreamJSON.Entry(id: $0, kind: $0 == 20 ? .result : .tool, text: "шаг <\($0)>\nвторая строка") }
        let log = BotScreens.runLog(run("r-1", .running), entries: entries)
        #expect(log.html.contains("шаг &lt;9&gt;") && !log.html.contains("шаг &lt;8&gt;") && log.html.contains("✅ шаг &lt;20&gt; вторая строка"))
        #expect(log.buttons[0].map(\.route) == [.runLog("r-1"), .runStopAsk("r-1")])
        #expect(BotScreens.runLog(run("r-3", .failed), entries: []).buttons[0].map(\.route) == [.runLog("r-3")])
        #expect(BotScreens.runStopConfirm(run("r-1", .running)).buttons[0].map(\.route) == [.runStop("r-1"), .show(.task)])
    }

    /// «Проверить в …» and «Передать Codex» under the log, only when the run allows them.
    @Test func reviewAndHandOverFromTheLog() {
        var done = run("r-2", .succeeded)
        #expect(BotScreens.runLog(done, entries: []).buttons.count == 2, "no extra row without them")
        done.reviewer = "Codex"
        var failed = run("r-3", .failed)
        failed.handOverTo = "Codex"
        #expect(BotScreens.runLog(done, entries: []).buttons[1].map(\.route) == [.runReview("r-2")])
        #expect(BotScreens.runLog(failed, entries: []).buttons[1].map(\.route) == [.runHandOver("r-3")])
        #expect(BotScreens.runLog(done, entries: []).buttons.last?.map(\.route) == [.show(.task)])
        #expect(BotRoute.runReview("a").isAction && BotRoute.runHandOver("a").isAction)
        #expect(BotRoute(data: "rv:../x") == nil)
    }
}

/// Stage 4 (docs/specs/SPEC-telegram.md §8): ⚙️ in the bot, quiet hours, an hour of silence, «Не спать».
struct TelegramSettingsTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: hour, minute: minute))!
    }

    @Test func quietHoursAcrossMidnight() {
        var settings = TelegramBotSettings()
        #expect(!settings.isQuiet(now: at(23), calendar: calendar))
        settings.quietHours = QuietHours(from: 23, to: 8)
        #expect(settings.isQuiet(now: at(23, 30), calendar: calendar) && settings.isQuiet(now: at(3), calendar: calendar))
        #expect(!settings.isQuiet(now: at(8), calendar: calendar) && !settings.isQuiet(now: at(22, 59), calendar: calendar))
        settings.quietHours = QuietHours(from: 0, to: 9)
        #expect(settings.isQuiet(now: at(0), calendar: calendar) && !settings.isQuiet(now: at(9), calendar: calendar))
    }

    @Test func anHourOfSilence() {
        var settings = TelegramBotSettings()
        settings.mutedUntil = at(15)
        #expect(settings.isQuiet(now: at(14, 30), calendar: calendar))
        #expect(!settings.isQuiet(now: at(15, 1), calendar: calendar))
    }

    @Test func settingsScreen() {
        let screen = BotScreens.settings(events: [(.backgroundResults, true), (.calendarReminders, false)],
                                         quiet: QuietHours(from: 23, to: 8), mutedUntil: at(15), morningHour: 10, now: at(14))
        let titles = screen.buttons.flatMap { $0 }.map(\.title)
        #expect(titles.contains("✅ Итоги фоновых задач") && titles.contains("☐ Напоминания календаря"))
        #expect(titles.contains("● 23–08") && titles.contains("○ Без тихих часов"))
        #expect(screen.html.contains("23:00–08:00") && screen.html.contains("10:00"))
        #expect(screen.buttons.flatMap { $0 }.map(\.route).contains(.mute(false)))
        let calm = BotScreens.settings(events: [], quiet: nil, mutedUntil: nil, morningHour: nil, now: at(14))
        #expect(calm.buttons.flatMap { $0 }.map(\.route).contains(.mute(true)) && !calm.html.contains("🌅"))
        #expect(calm.buttons.flatMap { $0 }.map(\.title).contains("● Без тихих часов"))
    }

    @Test func keepAwakeOnTheMacScreen() {
        #expect(!BotScreens.mac(freeBytes: nil, job: nil).buttons.flatMap { $0 }.map(\.route).contains(.keepAwake(true)))
        #expect(BotScreens.mac(freeBytes: nil, job: nil, keepAwake: false).buttons[1].map(\.route) == [.keepAwake(true)])
        #expect(BotScreens.mac(freeBytes: nil, job: nil, keepAwake: true).buttons[1].map(\.route) == [.keepAwake(false)])
        #expect(BotRoute.keepAwake(true).isAction && !BotRoute.event(.requests).isAction && !BotRoute.mute(true).isAction)
    }
}

/// `/journal`: «Журнал» in the chat — the last records, newest first, short enough for one message.
struct TelegramJournalTests {
    private func event(_ minutesAgo: Double, _ detail: String, project: String? = nil, now: Date) -> JournalEvent {
        JournalEvent(id: UUID().uuidString, at: now.addingTimeInterval(-minutesAgo * 60), kind: .other, origin: .telegram, keys: [],
                     project: project, computer: nil, title: nil, detail: detail, result: nil)
    }

    @Test func commandTakesACount() {
        #expect(BotCommand(text: "/journal") == .journal(count: BotCommand.journalCount))
        #expect(BotCommand(text: "/journal 5") == .journal(count: 5))
        #expect(BotCommand(text: "/журнал 500") == .journal(count: BotCommand.journalMax))
        #expect(BotCommand(text: "/log 0") == .journal(count: 1))
        #expect(BotCommand(text: "/journal many") == .journal(count: BotCommand.journalCount))
        #expect(BotCommand.menuList.contains { $0.command == "journal" })
    }

    @Test func newestFirstAndOnlyTheLastOnes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let events = [event(30, "Первое", now: now), event(20, "Второе <b>", project: "ClaudePult", now: now), event(10, "Третье", now: now)]
        let html = BotScreens.journal(events, count: 2, now: now).html
        #expect(!html.contains("Первое"))
        let second = try #require(html.range(of: "Второе &lt;b&gt; — ClaudePult"))
        let third = try #require(html.range(of: "Третье"))
        #expect(third.lowerBound < second.lowerBound)
    }

    @Test func emptyAndLong() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(BotScreens.journal([], count: 15, now: now).html.contains("пусто"))
        let many = (0..<30).reversed().map { event(Double($0), String(repeating: "x", count: 150) + "\($0)", now: now) }
        let html = BotScreens.journal(many, count: 30, now: now, limit: 1000).html
        #expect(html.count <= 1000)
        #expect(html.contains("x0"))
        #expect(!html.contains("x29"))
    }
}
