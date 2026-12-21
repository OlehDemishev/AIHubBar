import Foundation

/// The menu at the bottom and quick commands.
extension TelegramBotController {
    // MARK: - The menu and quick commands

    /// The quick commands the bot offers: none while «Быстрые команды» is hidden (`commandsWithdrawn`).
    var offeredCommands: [QuickCommand] { commandsWithdrawn() ? [] : settings.quickCommands }

    /// The screens the bot offers: «Мак» not while it is hidden (`macScreenWithdrawn`).
    var offeredScreens: [BotScreen] { BotScreen.menuScreens.filter { $0 != .mac || !macScreenWithdrawn() } }

    /// The menu at the bottom for the current profile; a hidden «Мак» is left out of this copy, the saved config keeps it.
    var currentMenu: BotMenu {
        var config = settings.telegramBot.menu(for: currentProfile()?.id)
        if macScreenWithdrawn() { config.items.removeAll { $0 == BotMenuItem.screen(.mac).id } }
        return BotMenu(config, commands: offeredCommands)
    }

    /// A «Мак» press of a keyboard sent before the screen was hidden (also the old «🧹 Мак»).
    func isWithdrawnMacButton(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return macScreenWithdrawn() && (text == BotMenu.title(.mac) || text == "🧹 " + String(localized: "Мак"))
    }

    /// A ▶️ press of a keyboard sent before «Быстрые команды» was hidden, from any profile's menu: every quick command
    /// button starts with ▶️ and no screen's does.
    func isWithdrawnCommand(_ text: String) -> Bool {
        commandsWithdrawn() && text.trimmingCharacters(in: .whitespaces).hasPrefix("▶️ ")
    }

    /// An old quick command button: says the module is off, runs nothing, and 🏠 brings the menu without it.
    func refuseCommand() async {
        _ = await send(BotMessage(html: "🔒 " + RunMessage.escape(String(localized: "Модуль «Быстрые команды» выключен"))))
        await show(.home, tapID: nil)
    }

    /// The menu the bot's ⚙️ edits: the current profile's own, if it has one, else the common one.
    private var editedProfile: String? {
        currentProfile().flatMap { settings.telegramBot.hasOwnMenu($0.id) ? $0.id : nil }
    }

    func editMenu(_ change: (inout BotMenuConfig) -> Void) {
        var config = settings.telegramBot.menu(for: editedProfile)
        change(&config)
        settings.telegramBot.setMenu(config, for: editedProfile)
    }

    var menuScreen: BotMessage {
        let profile = editedProfile.flatMap { _ in currentProfile()?.name }
        return BotScreens.menuSetup(settings.telegramBot.menu(for: editedProfile), commands: offeredCommands, profile: profile,
                                    screens: offeredScreens)
    }

    /// The profile changed: if its menu differs from the one in the chat, 🏠 brings the new one.
    func profileChanged() {
        guard isActive(), answersHere, !chatID.isEmpty, let sentMenu, sentMenu != currentMenu.entries.map(\.item) else { return }
        Task { await show(.home, tapID: nil) }
    }

    /// «Где меню» changed: the keyboard at the bottom comes back with 🏠, or goes away with a note where the menu is.
    func applyMenuPlacement() async {
        guard !chatID.isEmpty else { return }
        if settings.telegramBot.bottomMenu == false {
            var note = BotMessage(html: "☰ " + RunMessage.escape(usesSharedBot
                ? String(localized: "Меню — в кнопке «Меню» слева от поля ввода: там всё приложение.")
                : String(localized: "Меню — в кнопке «Меню» слева от поля ввода.")))
            note.removesMenu = true
            _ = await send(note)
            sentMenu = nil
        } else {
            await show(.home, tapID: nil)
        }
    }

    /// «Обновить меню в Telegram» in Settings.
    func refreshMenu() async {
        guard !chatID.isEmpty else { status = String(localized: "Сначала привяжите чат"); return }
        status = await show(.home, tapID: nil) ? String(localized: "Отправлено") : String(localized: "Не отправилось: проверьте токен и ID чата")
    }

    /// A quick command from the menu: over the shared bot only with its switch on, and then always asked first (§7);
    /// otherwise asked first when the command says so.
    func askOrRun(_ id: String) async {
        guard !commandsWithdrawn() else { return await refuseCommand() }
        guard let command = settings.quickCommands.first(where: { $0.id == id }) else { return }
        if usesSharedBot, settings.telegramBot.commandsOverShared != true {
            _ = await send(BotMessage(html: "🔒 " + RunMessage.escape(String(localized: "Быстрые команды через общий бот выключены. На Mac: Настройки → Модули → Telegram → «Быстрые команды через общий бот»."))))
            return
        }
        if command.confirm || usesSharedBot {
            _ = await send(BotScreens.confirmCommand(command))
        } else {
            await run(commandID: id)
        }
    }

    func run(commandID id: String) async {
        guard !commandsWithdrawn() else { return await refuseCommand() }
        guard let command = settings.quickCommands.first(where: { $0.id == id }) else { return }
        if usesSharedBot, settings.telegramBot.commandsOverShared != true { return }
        AppLog.action("Telegram: quick command started", says: String(localized: "Telegram: быстрая команда запущена"))
        Task {
            let result = await runCommand(command)
            _ = await send(BotMessage(html: BotScreens.commandResult(command, ok: result.ok, text: result.text)))
        }
    }
}
