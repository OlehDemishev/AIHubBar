import AppKit
import Foundation
import Observation

/// A command from the «Быстрые команды» library (SPEC-profiles §4.3). Stored in UserDefaults.
struct QuickCommand: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// A shell command in the background; the result arrives as a notification.
        case script
        /// A shell command typed into a new Terminal window.
        case terminal
        /// A shortcut from the Shortcuts app, by name.
        case shortcut
        /// A link, file, folder or app.
        case open

        var title: String {
            switch self {
            case .script: String(localized: "Скрипт в фоне")
            case .terminal: String(localized: "Скрипт в Терминале")
            case .shortcut: String(localized: "Ярлык из «Команд»")
            case .open: String(localized: "Открыть ссылку, файл или папку")
            }
        }
    }

    /// What running a command does, worked out without running it.
    enum Invocation: Equatable, Sendable {
        case process(executable: String, arguments: [String])
        case terminal(String)
        case open(URL)
        case invalid
    }

    var id: String = UUID().uuidString.lowercased()
    var title: String
    var symbol: String = "bolt"
    var kind: Kind
    var value: String
    /// Ask «Запустить?» first.
    var confirm = false
    /// A global shortcut that runs it from any app; older libraries have none.
    var hotKey: KeyCombo?

    var invocation: Invocation {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .invalid }
        switch kind {
        case .script: return .process(executable: "/bin/zsh", arguments: ["-lc", value])
        case .terminal: return .terminal(value)
        case .shortcut: return .process(executable: "/usr/bin/shortcuts", arguments: ["run", value])
        case .open:
            if value.contains("://"), let url = URL(string: value) { return .open(url) }
            return .open(URL(fileURLWithPath: PathText.expand(value)))
        }
    }

    /// A starting library: harmless examples to edit or delete.
    static let examples = [
        QuickCommand(title: String(localized: "Загрузки"), symbol: "arrow.down.circle", kind: .open, value: "~/Downloads"),
        QuickCommand(title: String(localized: "Мой IP в сети"), symbol: "network", kind: .script, value: "ipconfig getifaddr en0 || ipconfig getifaddr en1"),
    ]
}

/// One of the «Быстрые переключатели» (SPEC-profiles §4.4). Each runs only when the person clicks it.
enum QuickToggle: String, Codable, CaseIterable, Sendable {
    case darkMode, desktopIcons, lockScreen, displaySleep, ejectDisks, emptyTrash
    /// «Скрыть остров» (SPEC-notch §5), for a screen recording or a demo; shown only while the island is installed.
    case notchIsland
    /// Notifications to Telegram, held back until switched on again (asked by Oleh 2026-11-19: a quick way to stop
    /// them from the panel); shown only while the Telegram module is installed. Requests and the bot's replies go on.
    case telegram
    /// «Спрятать Люмена» (SPEC-companion §8), for a screen recording or a demo; shown only while the companion is installed.
    case companion

    /// Under the tile in the panel; the full title is its hover hint.
    var shortTitle: String {
        switch self {
        case .darkMode: String(localized: "Тема")
        case .desktopIcons: String(localized: "Значки")
        case .lockScreen: String(localized: "Замок")
        case .displaySleep: String(localized: "Экран")
        case .ejectDisks: String(localized: "Диски")
        case .emptyTrash: String(localized: "Корзина")
        case .notchIsland: String(localized: "Остров")
        case .telegram: "Telegram"
        case .companion: String(localized: "Люмен")
        }
    }

    var title: String {
        switch self {
        case .darkMode: String(localized: "Тёмная тема")
        case .desktopIcons: String(localized: "Значки на рабочем столе")
        case .lockScreen: String(localized: "Заблокировать экран")
        case .displaySleep: String(localized: "Погасить экран")
        case .ejectDisks: String(localized: "Извлечь диски")
        case .emptyTrash: String(localized: "Очистить корзину")
        case .notchIsland: String(localized: "Остров у чёлки")
        case .telegram: String(localized: "Уведомления в Telegram")
        case .companion: String(localized: "Люмен на рабочем столе")
        }
    }

    var symbol: String {
        switch self {
        case .darkMode: "circle.lefthalf.filled"
        case .desktopIcons: "menubar.dock.rectangle"
        case .lockScreen: "lock"
        case .displaySleep: "display"
        case .ejectDisks: "eject"
        case .emptyTrash: "trash"
        case .notchIsland: "laptopcomputer"
        case .telegram: "paperplane"
        case .companion: "sparkle"
        }
    }

    /// The toggles that make sense with these modules: the island's only while it is installed.
    static func available(installed: [ModuleKind]) -> [QuickToggle] {
        allCases.filter {
            ($0 != .notchIsland || installed.contains(.notch)) && ($0 != .telegram || installed.contains(.telegram))
                && ($0 != .companion || installed.contains(.companion))
        }
    }

    /// What switching it off takes away, when the title doesn't say. `CreateDesktop = false` stops Finder drawing the
    /// desktop at all, so the files, the context menu and drag selection go with the icons; Oleh took that for a broken Mac.
    var offNote: String? {
        switch self {
        case .desktopIcons: String(localized: "Пока значки выключены, на рабочем столе не видно файлов, не работают меню правой кнопки и выделение мышкой. Файлы остаются в папке «Рабочий стол».")
        case .telegram: String(localized: "Уведомления в Telegram выключены, пока не включите снова. Запросы разрешений и ответы бота приходят.")
        default: nil
        }
    }

    /// The tile's hover hint: the title, its state, and what «off» takes away. The desktop's note is a warning and
    /// is said beforehand too; Telegram's states a fact («выключены»), so it would contradict «включено» above it.
    /// Under the tile, with the companion's own name when the person gave it one.
    func shortTitle(companion name: String) -> String {
        self == .companion ? name : shortTitle
    }

    func title(companion name: String) -> String {
        self == .companion ? String(localized: "\(name) на рабочем столе") : title
    }

    func hint(isOn: Bool?, companion name: String = CompanionWake.name(nil)) -> String {
        var hint = title(companion: name)
        if let isOn {
            hint += isOn ? String(localized: " — включено") : String(localized: " — выключено")
        }
        if let note = offNote, isOn == false || self == .desktopIcons {
            hint += "\n" + note
        }
        return hint
    }

    /// Can't be undone: asked first.
    var needsConfirmation: Bool { self == .emptyTrash }
}

/// Runs quick commands and toggles, one at a time each, and keeps the last result to show.
@MainActor
@Observable
final class QuickToolsController {
    struct Result: Equatable {
        var text: String
        var isError: Bool
    }

    private(set) var running: Set<String> = []
    private(set) var results: [String: Result] = [:]
    /// Toggle states that can be read: dark mode, desktop icons.
    private(set) var darkMode = false
    private(set) var desktopIconsShown = true
    /// For the island toggle: «Скрыть остров» lives in the module's settings.
    @ObservationIgnored private let settings: AppSettings?

    init(settings: AppSettings? = nil) {
        self.settings = settings
    }

    func refreshStates() {
        darkMode = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String == "Dark"
        desktopIconsShown = UserDefaults(suiteName: "com.apple.finder")?.object(forKey: "CreateDesktop") as? Bool ?? true
    }

    func isOn(_ toggle: QuickToggle) -> Bool? {
        switch toggle {
        case .darkMode: darkMode
        case .desktopIcons: desktopIconsShown
        case .notchIsland: settings.map { !$0.notch.hidden }
        case .telegram: settings.map { !$0.telegramBot.isMuted(now: .now) }
        case .companion: settings.map { !$0.companion.hidden }
        default: nil
        }
    }

    /// A shortcut press: what the panel button does. The panel may be closed, so «Спрашивать перед запуском» asks in
    /// an alert; `ask` stands in for it in tests.
    /// From a hot key or the «Команды» app, where there is no button to press twice: a command marked «Спрашивать
    /// перед запуском» asks first. False when the person said no.
    @discardableResult
    func runFromHotKey(_ command: QuickCommand, ask: ((QuickCommand) -> Bool)? = nil) -> Bool {
        if command.confirm {
            guard !asking else { return false }
            asking = true
            defer { asking = false }
            guard (ask ?? Self.askToRun)(command) else { return false }
        }
        run(command)
        return true
    }

    @ObservationIgnored private var asking = false

    private static func askToRun(_ command: QuickCommand) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Запустить «\(command.title)»?")
        alert.informativeText = command.value
        alert.addButton(withTitle: String(localized: "Запустить"))
        alert.addButton(withTitle: String(localized: "Отмена"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    func run(_ command: QuickCommand) {
        guard !running.contains(command.id) else { return }
        let invocation = command.invocation
        switch invocation {
        case .invalid:
            results[command.id] = Result(text: String(localized: "Команда пустая — заполните её в Настройках → «Что показывать»."), isError: true)
        case let .open(url):
            let opened = NSWorkspace.shared.open(url)
            results[command.id] = opened ? nil : Result(text: String(localized: "Не открылось: \(url.isFileURL ? url.path : url.absoluteString)"), isError: true)
        case let .terminal(line):
            running.insert(command.id)
            Task {
                defer { running.remove(command.id) }
                do {
                    try await TerminalLauncher.run(line)
                    results[command.id] = nil
                } catch {
                    results[command.id] = Result(text: error.localizedDescription, isError: true)
                }
            }
        case let .process(executable, arguments):
            running.insert(command.id)
            Task {
                defer { running.remove(command.id) }
                let result = await Self.execute(command, executable, arguments)
                results[command.id] = result
                Notifier.post(id: "quick-\(command.id)", title: command.title, body: result.text)
            }
        }
    }

    /// From the Telegram bot's menu (SPEC-telegram §2): runs it on this Mac and returns how it went; the bot replies
    /// instead of a notification.
    func runForBot(_ command: QuickCommand) async -> (ok: Bool, text: String) {
        switch command.invocation {
        case .invalid:
            return (false, String(localized: "Команда пустая — заполните её в Настройках → «Что показывать»."))
        case let .open(url):
            return NSWorkspace.shared.open(url)
                ? (true, String(localized: "Открыто на Mac"))
                : (false, String(localized: "Не открылось: \(url.isFileURL ? url.path : url.absoluteString)"))
        case let .terminal(line):
            do {
                try await TerminalLauncher.run(line)
                return (true, String(localized: "Открыто в Терминале на Mac"))
            } catch {
                return (false, error.localizedDescription)
            }
        case let .process(executable, arguments):
            guard !running.contains(command.id) else { return (false, String(localized: "Уже выполняется")) }
            running.insert(command.id)
            defer { running.remove(command.id) }
            let result = await Self.execute(command, executable, arguments)
            results[command.id] = result
            return (!result.isError, result.text)
        }
    }

    /// A script or shortcut in the home folder, up to 10 minutes; its last line or the error.
    private static func execute(_ command: QuickCommand, _ executable: String, _ arguments: [String]) async -> Result {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let result = try? await ProcessRunner.run(executable, arguments, currentDirectory: home, timeout: .seconds(600))
        let output = summary(stdout: result?.stdoutText ?? "", stderr: result.map { String(decoding: $0.stderr, as: UTF8.self) } ?? "")
        let failed = result?.exitCode != 0
        let text = failed ? String(localized: "Ошибка (код \(result.map { Int($0.exitCode) } ?? -1))") + (output.isEmpty ? "" : ": \(output)")
            : (output.isEmpty ? String(localized: "Готово") : output)
        AppLog.action("Quick command «\(command.title)»: exit \(result.map { "\($0.exitCode)" } ?? "none")", says: (failed ? String(localized: "Быстрая команда «\(command.title)» завершилась с ошибкой") : String(localized: "Быстрая команда «\(command.title)» выполнена")))
        return Result(text: text, isError: failed)
    }

    /// The last non-empty line of the output, short enough for a notification.
    nonisolated static func summary(stdout: String, stderr: String) -> String {
        let text = stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? stderr : stdout
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.count > 140 ? String(line.prefix(139)) + "…" : line
    }

    func perform(_ toggle: QuickToggle) {
        if toggle == .notchIsland {
            settings?.notch.hidden.toggle()
            return
        }
        if toggle == .companion {
            settings?.companion.hidden.toggle()
            return
        }
        if toggle == .telegram {
            guard let settings else { return }
            // On again also ends «Тишина на 1 ч»; off lasts until the tile (or «Снять тишину») is pressed.
            settings.telegramBot.toggleMute(now: .now)
            AppLog.action("Telegram notifications \(settings.telegramBot.mutedUntil == nil ? "on" : "off") from the panel", says: (settings.telegramBot.mutedUntil == nil ? String(localized: "Уведомления Telegram включены") : String(localized: "Уведомления Telegram выключены")))
            return
        }
        guard !running.contains(toggle.rawValue) else { return }
        running.insert(toggle.rawValue)
        Task {
            defer {
                running.remove(toggle.rawValue)
                refreshStates()
            }
            let error: String?
            switch toggle {
            case .darkMode:
                error = await Self.osascript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
            case .desktopIcons:
                refreshStates()
                let show = !desktopIconsShown
                _ = try? await ProcessRunner.run("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", show ? "true" : "false"], timeout: .seconds(10))
                _ = try? await ProcessRunner.run("/usr/bin/killall", ["Finder"], timeout: .seconds(10))
                error = nil
            case .lockScreen:
                error = await ScreenLock.lock() ? nil : String(localized: "Не удалось заблокировать экран")
            case .displaySleep:
                error = await Self.displaySleep()
            case .ejectDisks:
                let ejected = Self.ejectDisks()
                error = nil
                results[toggle.rawValue] = Result(text: ejected == 0 ? String(localized: "Нечего извлекать") : String(localized: "Извлечено дисков: \(ejected)"), isError: false)
            case .emptyTrash:
                error = await Self.osascript("tell application \"Finder\" to empty trash")
            case .notchIsland, .telegram, .companion:
                error = nil
            }
            if let error {
                results[toggle.rawValue] = Result(text: error, isError: true)
            } else if toggle != .ejectDisks {
                results[toggle.rawValue] = nil
            }
        }
    }

    /// The first run asks for the Automation permission (System Events, Finder).
    static func osascript(_ line: String) async -> String? {
        guard let result = try? await ProcessRunner.run("/usr/bin/osascript", ["-e", line], timeout: .seconds(60)) else {
            return String(localized: "Не удалось выполнить")
        }
        guard result.exitCode != 0 else { return nil }
        let message = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.contains("-1743") ? String(localized: "Нет разрешения: Системные настройки → Конфиденциальность → Автоматизация → AI Hub Bar") : message
    }

    static func displaySleep() async -> String? {
        let result = try? await ProcessRunner.run("/usr/bin/pmset", ["displaysleepnow"], timeout: .seconds(10))
        return result?.exitCode == 0 ? nil : String(localized: "Не удалось погасить экран")
    }

    /// External and removable volumes, ejected the way Finder does it.
    private static func ejectDisks() -> Int {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var ejected = 0
        for volume in volumes where volume.path != "/" {
            guard let values = try? volume.resourceValues(forKeys: Set(keys)),
                  values.volumeIsEjectable == true || values.volumeIsRemovable == true || values.volumeIsInternal == false else { continue }
            if (try? NSWorkspace.shared.unmountAndEjectDevice(at: volume)) != nil { ejected += 1 }
        }
        return ejected
    }
}
