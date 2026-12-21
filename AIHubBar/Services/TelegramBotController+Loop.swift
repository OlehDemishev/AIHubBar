import Foundation

/// The loop: reading the bot and what each message, command and press does.
extension TelegramBotController {
    // MARK: - The loop

    /// One read of the updates; returns how long to wait before the next one.
    func tick() async -> Double {
        if usesSharedBot { return await sharedTick() }
        if relay.isRunning {
            relay.stop()
            Telegram.shared = nil
        }
        if let expires = bindingExpires, expires < .now { cancelBinding() }
        guard isActive(), answersHere, let token, !chatID.isEmpty || bindingCode != nil else {
            isReading = false
            return 5
        }
        if commandsSetFor != token {
            commandsSetFor = token
            await setCommands()
        }
        var parameters: [String: Any] = ["timeout": 25, "allowed_updates": ["message", "callback_query"]]
        if let offset { parameters["offset"] = offset }
        let (code, data) = await api("getUpdates", parameters, timeout: 35)
        switch code {
        case 200:
            break
        case 409:
            conflict = true
            isReading = false
            status = String(localized: "Этого бота уже читает другой Mac или программа")
            return 60
        case 401, 404:
            isReading = false
            status = String(localized: "Telegram не принял токен")
            return 60
        default:
            isReading = false
            return 10
        }
        guard let data else { return 1 }
        if conflict { conflict = false; status = nil }
        isReading = true
        // Presses carry no time: right after a gap (the Mac slept, the app started) they only navigate (§4).
        let afterGap = lastRead.map { Date.now.timeIntervalSince($0) > BotUpdate.maxAge } ?? true
        lastRead = .now
        let (updates, next) = BotUpdate.parse(data)
        if let next { offset = next }
        for update in updates {
            await handle(update, afterGap: afterGap)
        }
        return 0.2
    }

    /// The shared bot: the relay pushes the updates; this waits for them like `getUpdates` would.
    private func sharedTick() async -> Double {
        guard isActive() else {
            if relay.isRunning { relay.stop() }
            isReading = false
            Telegram.shared = nil
            return 5
        }
        relay.start(name: macName)
        botName = relay.bot.map { "@" + $0 }
        // Notifications of every module go through the shared bot while this Mac is paired.
        if relay.chat == nil {
            Telegram.shared = nil
        } else if Telegram.shared == nil {
            Telegram.shared = { @MainActor [weak self] (html: String) async -> Bool in
                guard let self else { return false }
                return await self.send(BotMessage(html: html)) != nil
            }
        }
        guard relay.connected, relay.chat != nil else {
            isReading = false
            if !relay.connected, let error = relay.lastError { status = error }
            return 2
        }
        if status == relay.lastError ?? String(localized: "Нет связи с общим ботом") { status = nil }
        if greetWhenPaired {
            greetWhenPaired = false
            AppLog.action("Telegram: paired with the shared bot", says: String(localized: "Telegram: подключён общий бот"))
            _ = await send(BotMessage(html: "✅ " + RunMessage.escape(String(localized: "Чат привязан к AI Hub Bar."))))
            await show(.home, tapID: nil)
        }
        isReading = relay.answering
        let data = await relay.nextUpdates(timeout: 25)
        let updates = BotUpdate.parse(data).updates
        // The relay keeps presses for a day. After a sleep the first return is often empty (the socket dropped), so the
        // gap is remembered until something does arrive: what was pressed hours ago only navigates.
        let afterGap = Self.sharedGap(since: lastRead, now: .now, waiting: &gapWaits, arrived: !updates.isEmpty)
        lastRead = .now
        for update in updates {
            await handle(update, afterGap: afterGap)
        }
        return 0
    }

    static func takesOtherBotsAnswer(shared: Bool, waiting: Bool) -> Bool { !shared && waiting }

    /// Whether this read comes after a gap. A gap seen on an empty read stays until the first read that brings updates.
    static func sharedGap(since lastRead: Date?, now: Date, waiting: inout Bool, arrived: Bool) -> Bool {
        if lastRead.map({ now.timeIntervalSince($0) > BotUpdate.maxAge }) ?? true { waiting = true }
        let gap = waiting
        if arrived { waiting = false }
        return gap
    }

    func handle(_ update: BotUpdate, afterGap: Bool) async {
        // Six digits can be guessed by whoever knows the bot while «Привязать чат» waits: five wrong codes end it.
        if case let .message(text, _) = update.kind, update.isPrivate, let code = bindingCode,
           case let .start(sent?) = BotCommand(text: text), sent != code {
            bindingMisses += 1
            if bindingMisses >= Self.bindingTries {
                cancelBinding()
                AppLog.action("Telegram: binding ended after \(Self.bindingTries) wrong codes", says: String(localized: "Telegram: привязка остановлена после неверных кодов"), by: .app)
            }
            return
        }
        if case let .message(text, _) = update.kind, update.isPrivate, let code = bindingCode,
           BotCommand(text: text) == .start(code: code), !update.isStale(now: .now) {
            settings.telegramChatID = update.chatID
            cancelBinding()
            await reloadOwnBot(update.chatID)
            AppLog.action("Telegram chat bound", says: String(localized: "Чат Telegram привязан"))
            _ = await send(BotMessage(html: "✅ " + RunMessage.escape(String(localized: "Чат привязан к AI Hub Bar."))))
            await show(.home, tapID: nil)
            return
        }
        // Anyone else who found the bot gets nothing back.
        guard update.isFrom(chat: chatID) else { return }
        switch update.kind {
        case let .message(text, messageID):
            guard !update.isStale(now: .now) else {
                AppLog.info("Telegram: an old command skipped")
                return
            }
            // Before a waiting task can take it as its text.
            if isWithdrawnCommand(text) {
                if let messageID { await delete(messageID) }
                await refuseCommand()
                return
            }
            // An old «Мак» button while that screen is hidden: 🏠 with the menu as it is now.
            if isWithdrawnMacButton(text) {
                await show(.home, tapID: messageID)
                return
            }
            if await takeTaskText(text) { return }
            switch currentMenu.item(forText: text) {
            case let .screen(screen)?:
                await show(screen, tapID: messageID)
                return
            case let .command(id)?:
                if let messageID { await delete(messageID) }
                await askOrRun(id)
                return
            case nil:
                break
            }
            guard let command = BotCommand(text: text) else { return }
            await run(command)
        case let .press(callbackID, data, messageID):
            guard let route = BotRoute(data: data) else {
                await answerPress(callbackID, String(localized: "Кнопка устарела"))
                if let messageID { await edit(messageID, homeScreen) }
                return
            }
            if route.isAction, afterGap {
                await answerPress(callbackID, String(localized: "Устарело — откройте меню заново"))
                return
            }
            await answerPress(callbackID, nil)
            await press(route, messageID: messageID)
        }
    }

    func run(_ command: BotCommand) async {
        switch command {
        case .menu, .start:
            await show(.home, tapID: nil)
        case .cancel:
            taskDraft = nil
            _ = await send(BotMessage(html: "✖️ " + RunMessage.escape(String(localized: "Отменено"))))
        case .help:
            _ = await send(helpScreen)
        case let .remoteRun(text):
            // A task on another computer is a task: over the shared bot only with «Задачи через общий бот», like the rest.
            guard tasksAllowed else {
                _ = await send(BotMessage(html: RunMessage.escape(String(localized: "Задачи через общий бот выключены. На Mac: Настройки → Модули → Telegram → «Задачи через общий бот»."))))
                break
            }
            let reply = await ActionJournal.$origin.withValue(.telegram, operation: { await startRemoteRun(text) })
            _ = await send(BotMessage(html: RunMessage.escape(reply)))
        case let .journal(count):
            _ = await send(BotScreens.journal(ActionJournal.load(), count: count))
        case .unknown:
            _ = await send(BotMessage(html: RunMessage.escape(String(localized: "Не знаю такой команды. Все команды: /help"))))
        }
    }

    /// A screen from the bottom menu (or /menu) as a new message at the bottom of the chat. 🏠 carries the menu itself,
    /// so it is set again whenever it is shown; the menu press and the screens before it are deleted. Returns whether
    /// it was sent.
    @discardableResult
    func show(_ screen: BotScreen, tapID: Int?) async -> Bool {
        var message: BotMessage
        // The «Мак» screen hidden (`macScreenWithdrawn`): 🏠 instead of an empty screen.
        let screen = screen == .mac && macScreenWithdrawn() ? .home : screen
        switch screen {
        case .home:
            message = homeScreen
            // «Где меню» → only the Menu button: 🏠 keeps its own buttons, no keyboard at the bottom.
            if settings.telegramBot.bottomMenu != false {
                message.buttons = []
                message.menu = currentMenu
                sentMenu = currentMenu.entries.map(\.item)
            }
        case .mac: message = macScreen
        case .help: message = helpScreen
        case .menu: message = menuScreen
        case .sessions: message = sessionsScreen
        case .limits: message = limitsScreen
        case .task: message = taskScreen
        case .settings: message = settingsScreen
        }
        guard let id = await send(message) else { return false }
        if let tapID { await delete(tapID) }
        let keep = message.installsMenu ? [] : [menuCarrier].compactMap { $0 }
        for old in menuScreens where !keep.contains(old) { await delete(old) }
        menuScreens = keep
        if message.installsMenu { menuCarrier = id }
        menuScreens.append(id)
        return true
    }

    func press(_ route: BotRoute, messageID: Int?) async {
        // An old inline «Мак» or «Не спать» button while the «Мак» screen is hidden: 🏠 with the new menu.
        if macScreenWithdrawn() {
            switch route {
            case .show(.mac), .keepAwake:
                await show(.home, tapID: messageID)
                return
            default: break
            }
        }
        let screen: BotMessage
        switch route {
        case .show(.home): screen = homeScreen
        case .show(.mac): screen = macScreen
        case .show(.help): screen = helpScreen
        case .show(.menu): screen = menuScreen
        case .show(.sessions): screen = sessionsScreen
        case .show(.limits): screen = limitsScreen
        case .show(.task):
            taskDraft = nil
            screen = taskScreen
        case .show(.settings): screen = settingsScreen
        case let .event(event):
            setEvent(event, !isOn(event))
            screen = settingsScreen
        case let .quiet(hours):
            settings.telegramBot.quietHours = hours
            screen = settingsScreen
        case let .mute(on):
            settings.telegramBot.mutedUntil = on ? .now.addingTimeInterval(3600) : nil
            screen = settingsScreen
        case let .keepAwake(on):
            // An old button after «Не спать» went off or was hidden: the Mac's screen as it is now, without it.
            if keepAwakeState() != nil {
                setKeepAwake(on)
                AppLog.action("Telegram: keep awake \(on ? "on for an hour" : "off")", says: (on ? String(localized: "Telegram: «Не спать» на час") : String(localized: "Telegram: «Не спать» выключено")))
            }
            screen = macScreen
        case let .taskProject(key):
            guard tasksAllowed, let project = projectList().first(where: { BotRoute.projectKey($0.path) == key }) else {
                screen = taskScreen
                break
            }
            taskDraft = (project.path, project.name, nil, .now.addingTimeInterval(10 * 60))
            screen = BotScreens.taskAskText(project: project.name)
        case .taskCancel:
            taskDraft = nil
            screen = taskScreen
        case .taskGo, .taskForce, .taskAfterReset, .taskWorktree:
            await launchTask(route, messageID: messageID)
            return
        case let .runLog(id):
            guard let run = runs.run(id: id) else { screen = taskScreen; break }
            let text = (try? String(contentsOf: run.logURL, encoding: .utf8)) ?? ""
            screen = BotScreens.runLog(runLine(run), entries: StreamJSON.entries(fromLog: text))
        case let .runStopAsk(id):
            guard tasksAllowed, let run = runs.run(id: id), run.state == .running else { screen = taskScreen; break }
            screen = BotScreens.runStopConfirm(runLine(run))
        case let .runStop(id):
            if tasksAllowed, runs.run(id: id)?.state == .running {
                ActionJournal.$origin.withValue(.telegram) { runs.stop(id) }
                AppLog.info("Telegram: background run stopped")
            }
            screen = taskScreen
        case let .runReview(id):
            if tasksAllowed, let launcher, let run = runs.run(id: id), launcher.canReview(run) {
                launcher.review(run)
                AppLog.action("Telegram: review of a background run started", says: String(localized: "Telegram: запущена проверка фоновой задачи"))
            }
            screen = taskScreen
        case let .runHandOver(id):
            if tasksAllowed, let launcher, let run = runs.run(id: id), Handover.canHandOver(run), launcher.canHandOverPending {
                launcher.handOver(run)
                AppLog.action("Telegram: background run handed to Codex", says: String(localized: "Telegram: фоновая задача передана Codex"))
            }
            screen = taskScreen
        case let .limitAlerts(on):
            settings.limitAlertsToTelegram = on
            screen = limitsScreen
        case let .requestDetails(id):
            await sendRequestDetails(id)
            return
        case let .menuToggle(item):
            // An old ⚙️ «Меню» with a hidden quick command (`commandsWithdrawn`): its place in the menu is kept.
            let hidden = switch item {
            case .command: commandsWithdrawn()
            case .screen(.mac): macScreenWithdrawn()
            case .screen: false
            }
            if !hidden { editMenu { $0.toggle(item) } }
            screen = menuScreen
        case let .menuColumns(columns):
            editMenu { $0.columns = columns }
            screen = menuScreen
        case .menuDone:
            if let messageID { await delete(messageID) }
            await show(.home, tapID: nil)
            return
        case let .runCommand(id):
            if let messageID { await delete(messageID) }
            await run(commandID: id)
            return
        case let .answer(requestID, allow):
            guard handlesRequests else {
                // The other bot's press, read by this one (one token for both). Never over the shared bot — its relay
                // could switch the requests off here and then press «Разрешить» past «Ответы через общий бот» — and
                // only for a request that still waits.
                guard Self.takesOtherBotsAnswer(shared: usesSharedBot, waiting: sessions.approvals.values.contains { $0.id == requestID }) else { return }
                approvals.answerFromBot(requestID: requestID, allow: allow, messageID: messageID)
                return
            }
            await answer(requestID, allow: allow, messageID: messageID)
            return
        case let .choose(requestID, option):
            // Only this bot sends options: the separate approvals bot has none to press.
            guard handlesRequests else { return }
            await choose(requestID, option: option, messageID: messageID)
            return
        }
        if let messageID { await edit(messageID, screen) } else { _ = await send(screen) }
    }
}
