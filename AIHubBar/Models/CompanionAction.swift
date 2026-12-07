import Foundation

// «Компаньон» acts (docs/specs/SPEC-companion-acts.md §2): one of the app's own actions, asked for in the person's
// phrase. The model names it; the app checks it against this list and what exists, and does it — at once, or after a
// «Да». An agent's permission request, deleting, publishing and pairing are not on the list at all.

/// «Выполнять команды» in Settings → «Компаньон».
enum CompanionActs: String, Codable, CaseIterable, Sendable {
    /// Buttons only, as before 2026-12-06.
    case off
    /// What changes something is done after a «Да».
    case confirm

    var title: String {
        switch self {
        case .off: String(localized: "Нет")
        case .confirm: String(localized: "С подтверждением")
        }
    }
}

enum CompanionAction: Equatable, Sendable {
    /// A window the app can bring up.
    enum Place: String, CaseIterable, Sendable {
        case panel, main, limits, economics, computers, help, settings
    }

    case open(Place)
    /// A help page (`HelpTopic`'s id) or the Settings page it is about (SPEC-companion-acts §3).
    case openTopic(String, settings: Bool)
    /// «Спрятать на час».
    case hide
    /// «Гуляет по экрану» → «Спокойно».
    case calmer
    /// Brings a session's window forward.
    case openSession(id: String, place: String)
    /// A background task for Claude Code in one of the person's projects — on this Mac, or on a linked computer.
    case startTask(project: String, text: String, on: Remote? = nil)
    /// One running background task of this Mac.
    case stopTask(id: String, project: String)
    /// «Остановить все» of the background tasks.
    case stopAll(count: Int)
    case switchProfile(id: String, name: String)
    /// A fact for its memory (§4). `asked`: the person's own phrase said «запомни» — then at once; its own idea waits
    /// for a «Да».
    case remember(text: String, asked: Bool)
    /// A fact out of its memory: always after a «Да».
    case forget(id: String, text: String)
    /// «Прочитай, что в буфере» (§6): the clipboard's text read aloud; it goes to the voice only.
    case readClipboard
    /// «Посмотри на экран» (§7): one picture of the frontmost window, or of the whole screen, goes with the question.
    case look(whole: Bool)
    /// «Запусти команду „Вечер“» (§7): one of the person's Shortcuts, by its exact name. After a «Да», unless that
    /// shortcut is set to run without one.
    case runShortcut(name: String)
    /// «Что осталось?» (§5): what still runs and what waits, told from the app's own state.
    case whatIsLeft
    /// «Продолжи сессию Cantero: добавь тесты» (§2): a message into a session that takes one from here — one AI Hub Bar
    /// runs, here or on a linked computer — or an ended one going on with it. Always after a «Да».
    /// `afterReset`: that computer asked about a limit, and the person's «Да» was to go on once it resets — never
    /// «сейчас, несмотря на лимит», which stays a choice made by hand.
    case continueSession(id: String, place: String, text: String, asCopy: Bool = false, afterReset: Bool = false)

    /// A linked computer and the project's key there (`task.start`).
    struct Remote: Equatable, Sendable {
        var pairing: String
        var name: String
        var key: String
        /// That computer asked about a limit and the person's «Да» was to start once it resets.
        var afterReset = false
    }

    /// Changes something outside the companion: done only after a «Да», unless the person chose «Без вопроса» for it.
    var needsYes: Bool {
        switch self {
        case .open, .openTopic, .hide, .calmer, .openSession, .readClipboard, .look, .whatIsLeft: false
        case .startTask, .stopTask, .stopAll, .switchProfile, .forget, .runShortcut, .continueSession: true
        case .remember(_, let asked): !asked
        }
    }

    /// The kind as the model names it and as «Без вопроса» keeps it.
    var kind: String {
        switch self {
        case .open: "open"
        case .openTopic(_, let settings): settings ? "open_settings" : "open_help"
        case .hide: "hide"
        case .calmer: "calmer"
        case .openSession: "open_session"
        case .startTask: "start_task"
        case .stopTask: "stop_task"
        case .stopAll: "stop_all"
        case .switchProfile: "switch_profile"
        case .remember: "remember"
        case .forget: "forget"
        case .readClipboard: "read_clipboard"
        case .look: "look_screen"
        case .runShortcut: "run_shortcut"
        case .whatIsLeft: "what_is_left"
        case .continueSession: "continue_session"
        }
    }

    /// The kinds «Без вопроса» is offered for, and their names in Settings.
    static let askable = ["start_task", "stop_task", "stop_all", "switch_profile"]

    static func title(ofKind kind: String) -> String {
        switch kind {
        case "start_task": String(localized: "Запуск задачи")
        case "stop_task": String(localized: "Остановка задачи")
        case "stop_all": String(localized: "Остановить все")
        case "switch_profile": String(localized: "Смена профиля")
        default: kind
        }
    }

    /// What the app has, to check an action against.
    struct Known: Equatable, Sendable {
        struct Named: Equatable, Sendable {
            var id: String
            var name: String
        }

        struct Computer: Equatable, Sendable {
            var pairing: String
            var name: String
            /// The projects a task may start in there: the key and the name.
            var projects: [Named]
        }

        var projects: [String] = []
        var profiles: [Named] = []
        /// This Mac's running background tasks: the id and the project.
        var tasks: [Named] = []
        /// The open sessions: the id and «AIHubBar» or «AIHubBar · Air».
        var sessions: [Named] = []
        /// The sessions a message can be sent into from here, or that can go on from here: the id and the same name.
        var writable: [Named] = []
        /// Linked computers that take background tasks now.
        var computers: [Computer] = []
        /// What it remembers, as the prompt numbers them: the file and the text. Nil — the memory is off.
        var facts: [Named]?
        /// The person's Shortcuts by name. Nil — «Запускать быстрые команды» is off.
        var shortcuts: [String]?
        /// «Действия» is «Нет», «Смотреть на экран, когда прошу» is on: the one thing it may be asked for is a look.
        var onlyLook = false
        var running: Int { tasks.count }
    }

    /// Why an action the model named is not done.
    enum Problem: Error, Equatable, Sendable {
        /// Not on the list: nothing happens and nothing is said — the answer stands as it is.
        case unknown
        case noProject(String)
        case noProfile(String)
        case noText
        case nothingRuns
        case noTask(String)
        case noSession(String)
        case noComputer(String)
        case noFact
        case noShortcut(String)
        /// The session is there, but open in a terminal: only that terminal writes into it.
        case sessionElsewhere(String)
        case noMessage

        var note: String? {
            switch self {
            case .unknown: nil
            case .noProject(let name): name.isEmpty
                ? String(localized: "Не понял, в каком проекте. Назовите проект.")
                : String(localized: "Не нашёл проект «\(name)».")
            case .noProfile(let name): String(localized: "Не нашёл профиль «\(name)».")
            case .noText: String(localized: "Не понял, что запустить.")
            case .nothingRuns: String(localized: "Фоновых задач сейчас нет.")
            case .noTask(let name): String(localized: "Не нашёл одну фоновую задачу в «\(name)».")
            case .noSession(let name): String(localized: "Не нашёл сессию «\(name)».")
            case .noComputer(let name): String(localized: "Не нашёл компьютер «\(name)», который принимает задачи.")
            case .noFact: String(localized: "Не нашёл такого в памяти.")
            case .noShortcut(let name): name.isEmpty ? String(localized: "Не понял, какую быструю команду запустить.")
                : String(localized: "Не нашёл быструю команду «\(name)».")
            case .sessionElsewhere(let name): String(localized: "В сессию «\(name)» отсюда писать нельзя: она открыта в терминале.")
            case .noMessage: String(localized: "Не понял, что написать в сессию.")
            }
        }
    }

    /// The kinds the model may name, as the prompt lists them.
    static let kinds = ["open", "open_settings", "open_help", "open_session", "hide", "calmer", "start_task", "stop_task", "stop_all", "switch_profile",
                        "remember", "forget", "read_clipboard", "look_screen", "run_shortcut", "what_is_left", "continue_session"]
    static let longestTask = 2000

    /// The action behind what the model named: nil — it named none.
    /// `said`: the person's own phrase of this turn — only it can make a «remember» one that needs no «Да».
    static func resolve(kind: String?, target: String?, task: String?, computer: String? = nil,
                        known: Known, said: String = "") -> Result<CompanionAction, Problem>? {
        let kind = (kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let computer = (computer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kind.isEmpty, kind != "none" else { return nil }
        // With «Действия» «Нет» nothing but a look is taken from the answer.
        if known.onlyLook, kind != "look_screen" { return nil }
        switch kind {
        case "open":
            guard let place = Place(rawValue: target.lowercased()) else { return .failure(.unknown) }
            return .success(.open(place))
        case "open_settings", "open_help":
            // Only a page the help has; a page without settings of its own opens in the help.
            guard let topic = HelpTopic.allCases.first(where: { $0.rawValue.lowercased() == target.lowercased() }) else { return .failure(.unknown) }
            return .success(.openTopic(topic.rawValue, settings: kind == "open_settings" && topic.settings != nil))
        case "hide": return .success(.hide)
        case "read_clipboard": return .success(.readClipboard)
        case "run_shortcut":
            // Only one the person has, by its own name; with the switch off there is no such action at all.
            guard let shortcuts = known.shortcuts else { return .failure(.unknown) }
            guard let name = match(target, in: shortcuts) else { return .failure(.noShortcut(target)) }
            return .success(.runShortcut(name: name))
        case "look_screen": return .success(.look(whole: target.lowercased() == "screen"))
        case "calmer": return .success(.calmer)
        case "what_is_left": return .success(.whatIsLeft)
        case "start_task":
            let text = (task ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failure(.noText) }
            if !computer.isEmpty {
                // Another computer: only one that is linked and takes tasks, and a project it has.
                guard let name = match(computer, in: known.computers.map(\.name)),
                      let there = known.computers.first(where: { $0.name == name }) else { return .failure(.noComputer(computer)) }
                guard let project = match(target, in: there.projects.map(\.name)),
                      let found = there.projects.first(where: { $0.name == project }) else { return .failure(.noProject(target)) }
                return .success(.startTask(project: project, text: String(text.prefix(longestTask)),
                                           on: Remote(pairing: there.pairing, name: there.name, key: found.id)))
            }
            guard let project = match(target, in: known.projects) else { return .failure(.noProject(target)) }
            return .success(.startTask(project: project, text: String(text.prefix(longestTask))))
        case "open_session":
            // The session of that project; with several there, the one that waits or works first is the app's order.
            guard let place = match(target, in: known.sessions.map(\.name)),
                  let session = known.sessions.first(where: { $0.name == place }) else { return .failure(.noSession(target)) }
            return .success(.openSession(id: session.id, place: session.name))
        case "continue_session":
            // Only a session that takes a message from here; one open in a terminal is named so.
            guard let place = match(target, in: known.writable.map(\.name)),
                  let session = known.writable.first(where: { $0.name == place }) else {
                if let open = match(target, in: known.sessions.map(\.name)) { return .failure(.sessionElsewhere(open)) }
                return .failure(.noSession(target))
            }
            let text = (task ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failure(.noMessage) }
            return .success(.continueSession(id: session.id, place: session.name, text: String(text.prefix(longestTask))))
        case "stop_task":
            let names = known.tasks.map(\.name)
            guard let project = match(target, in: Array(Set(names))), names.filter({ $0 == project }).count == 1,
                  let run = known.tasks.first(where: { $0.name == project }) else {
                return .failure(known.tasks.isEmpty ? .nothingRuns : .noTask(target))
            }
            return .success(.stopTask(id: run.id, project: project))
        case "stop_all":
            return known.running > 0 ? .success(.stopAll(count: known.running)) : .failure(.nothingRuns)
        case "switch_profile":
            guard let name = match(target, in: known.profiles.map(\.name)),
                  let profile = known.profiles.first(where: { $0.name == name }) else { return .failure(.noProfile(target)) }
            return .success(.switchProfile(id: profile.id, name: profile.name))
        case "remember":
            // With the memory off there is no such action at all.
            guard known.facts != nil else { return .failure(.unknown) }
            guard let text = CompanionMemory.clean(target) else { return .failure(.noFact) }
            return .success(.remember(text: text, asked: CompanionMemory.asksToRemember(said)))
        case "forget":
            guard let facts = known.facts else { return .failure(.unknown) }
            // By its number in the list given, or by its words.
            let number = Int(target.trimmingCharacters(in: CharacterSet(charactersIn: "#№. ")))
            if let number, facts.indices.contains(number - 1) { return .success(.forget(id: facts[number - 1].id, text: facts[number - 1].name)) }
            guard number == nil, let text = match(target, in: facts.map(\.name)), let fact = facts.first(where: { $0.name == text }) else {
                return .failure(.noFact)
            }
            return .success(.forget(id: fact.id, text: fact.name))
        default:
            return .failure(.unknown)
        }
    }

    /// The one name meant: the same without case, or the only one that begins with it or holds it. Two that fit — none.
    static func match(_ wanted: String, in names: [String]) -> String? {
        let wanted = fold(wanted)
        guard !wanted.isEmpty else { return nil }
        if let exact = names.first(where: { fold($0) == wanted }) { return exact }
        let begins = names.filter { fold($0).hasPrefix(wanted) }
        if begins.count == 1 { return begins[0] }
        let holds = names.filter { fold($0).contains(wanted) }
        return begins.isEmpty && holds.count == 1 ? holds[0] : nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// What it is about to do, said back whole before the «Да» (§2).
    var question: String {
        switch self {
        case .startTask(let project, let text, let remote?) where remote.afterReset:
            String(localized: "Запущу на \(remote.name) в \(project) после сброса лимита: \(text). Да?")
        case .startTask(let project, let text, let remote?): String(localized: "Запускаю на \(remote.name) в \(project): \(text). Да?")
        case .startTask(let project, let text, nil): String(localized: "Запускаю в \(project): \(text). Да?")
        case .stopTask(_, let project): String(localized: "Останавливаю задачу в \(project). Да?")
        case .stopAll(let count): String(localized: "Останавливаю все фоновые задачи (\(count)). Да?")
        case .switchProfile(_, let name): String(localized: "Включаю профиль «\(name)». Да?")
        case .remember(let text, _): String(localized: "Запомнить: «\(text)»? Да?")
        case .forget(_, let text): String(localized: "Забыть: «\(text)»? Да?")
        case .runShortcut(let name): String(localized: "Запускаю быструю команду «\(name)». Да?")
        case .continueSession(_, let place, let text, _, true): String(localized: "Продолжу сессию \(place) после сброса лимита: \(text). Да?")
        case .continueSession(_, let place, let text, false, false): String(localized: "Пишу в сессию \(place): \(text). Да?")
        case .continueSession(_, let place, let text, true, false): String(localized: "Продолжаю копией сессию \(place): \(text). Да?")
        case .open, .openTopic, .hide, .calmer, .openSession, .readClipboard, .look, .whatIsLeft: ""
        }
    }

    /// For the log, in English, without the task's text.
    var logName: String {
        switch self {
        case .open(let place): "open \(place.rawValue)"
        case .openTopic(let topic, let settings): "open \(settings ? "the settings of" : "the help page") \(topic)"
        case .hide: "hide"
        case .calmer: "calmer"
        case .openSession(_, let place): "open the session \(place)"
        case .startTask(let project, _, let remote): "start a task in \(project)\(remote.map { " on \($0.name)" } ?? "")"
        case .stopTask(_, let project): "stop the task in \(project)"
        case .stopAll(let count): "stop all (\(count))"
        case .switchProfile(_, let name): "switch the profile to \(name)"
        // The fact itself stays out of the text log.
        case .remember: "remember a fact"
        case .forget: "forget a fact"
        case .readClipboard: "read the clipboard aloud"
        case .look(let whole): whole ? "look at the screen" : "look at the front window"
        // The shortcut's name stays out of the text log.
        case .runShortcut: "run a shortcut"
        case .whatIsLeft: "tell what is left"
        case .continueSession(_, let place, _, let asCopy, let afterReset):
            "\(asCopy ? "continue a copy of" : "write into") the session \(place)\(afterReset ? " after the limit's reset" : "")"
        }
    }

    /// For «Журнал», in the person's words.
    var journalName: String {
        switch self {
        case .startTask(let project, let text, let remote?): String(localized: "задача на \(remote.name) в \(project): \(text)")
        case .startTask(let project, let text, nil): String(localized: "задача в \(project): \(text)")
        case .stopTask(_, let project): String(localized: "остановить задачу в \(project)")
        case .stopAll: String(localized: "остановить все фоновые задачи")
        case .switchProfile(_, let name): String(localized: "профиль «\(name)»")
        case .remember(let text, _): String(localized: "запомнить: \(text)")
        case .forget(_, let text): String(localized: "забыть: \(text)")
        case .runShortcut(let name): String(localized: "быстрая команда «\(name)»")
        case .continueSession(_, let place, let text, _, _): String(localized: "в сессию \(place): \(text)")
        case .open, .openTopic, .hide, .calmer, .openSession, .readClipboard, .look, .whatIsLeft: logName
        }
    }

    /// How the app's side of an action went.
    enum Outcome: Equatable, Sendable {
        case done
        /// Done or under way, in the app's own words («Отправляю на Air…»); the rest comes with `report`.
        case said(String)
        case failed(String)
    }

    // MARK: - The answer to «Да?»

    enum Verdict: Equatable, Sendable { case yes, no, other }

    /// A yes or a no word of the app's language or English, and nothing else in the phrase (§2). Anything else is not a
    /// yes: the caller takes it as a no when spoken.
    static func verdict(_ phrase: String) -> Verdict {
        let said = phrase.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).joined(separator: " ")
        guard !said.isEmpty else { return .other }
        func set(_ localized: String, _ english: [String]) -> Set<String> {
            Set(localized.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } + english)
        }
        // One text a language: the words a person says for yes and for no, separated by commas.
        let yes = set(String(localized: "да, давай, запускай, делай, ага, конечно, да давай, да запускай"),
                      ["yes", "yeah", "yep", "do it", "go", "go ahead", "sure", "ok", "okay"])
        let no = set(String(localized: "нет, не надо, отмена, отмени, стоп, не запускай, нет не надо"),
                     ["no", "nope", "cancel", "stop", "don't", "no thanks"])
        if yes.contains(said) { return .yes }
        if no.contains(said) { return .no }
        return .other
    }
}
