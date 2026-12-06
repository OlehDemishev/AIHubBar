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
    /// «Спрятать на час».
    case hide
    /// «Гуляет по экрану» → «Спокойно».
    case calmer
    /// A background task for Claude Code in one of the person's projects.
    case startTask(project: String, text: String)
    /// «Остановить все» of the background tasks.
    case stopAll(count: Int)
    case switchProfile(id: String, name: String)

    /// Changes something outside the companion: done only after a «Да».
    var needsYes: Bool {
        switch self {
        case .open, .hide, .calmer: false
        case .startTask, .stopAll, .switchProfile: true
        }
    }

    /// What the app has, to check an action against.
    struct Known: Equatable, Sendable {
        var projects: [String] = []
        var profiles: [(id: String, name: String)] = []
        var running = 0

        static func == (a: Known, b: Known) -> Bool {
            a.projects == b.projects && a.running == b.running && a.profiles.map(\.id) == b.profiles.map(\.id)
                && a.profiles.map(\.name) == b.profiles.map(\.name)
        }
    }

    /// Why an action the model named is not done.
    enum Problem: Error, Equatable, Sendable {
        /// Not on the list: nothing happens and nothing is said — the answer stands as it is.
        case unknown
        case noProject(String)
        case noProfile(String)
        case noText
        case nothingRuns

        var note: String? {
            switch self {
            case .unknown: nil
            case .noProject(let name): name.isEmpty
                ? String(localized: "Не понял, в каком проекте. Назовите проект.")
                : String(localized: "Не нашёл проект «\(name)».")
            case .noProfile(let name): String(localized: "Не нашёл профиль «\(name)».")
            case .noText: String(localized: "Не понял, что запустить.")
            case .nothingRuns: String(localized: "Фоновых задач сейчас нет.")
            }
        }
    }

    /// The kinds the model may name, as the prompt lists them.
    static let kinds = ["open", "hide", "calmer", "start_task", "stop_all", "switch_profile"]
    static let longestTask = 2000

    /// The action behind what the model named: nil — it named none.
    static func resolve(kind: String?, target: String?, task: String?, known: Known) -> Result<CompanionAction, Problem>? {
        let kind = (kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kind.isEmpty, kind != "none" else { return nil }
        switch kind {
        case "open":
            guard let place = Place(rawValue: target.lowercased()) else { return .failure(.unknown) }
            return .success(.open(place))
        case "hide": return .success(.hide)
        case "calmer": return .success(.calmer)
        case "start_task":
            let text = (task ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failure(.noText) }
            guard let project = match(target, in: known.projects) else { return .failure(.noProject(target)) }
            return .success(.startTask(project: project, text: String(text.prefix(longestTask))))
        case "stop_all":
            return known.running > 0 ? .success(.stopAll(count: known.running)) : .failure(.nothingRuns)
        case "switch_profile":
            guard let name = match(target, in: known.profiles.map(\.name)),
                  let profile = known.profiles.first(where: { $0.name == name }) else { return .failure(.noProfile(target)) }
            return .success(.switchProfile(id: profile.id, name: profile.name))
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
        case .startTask(let project, let text): String(localized: "Запускаю в \(project): \(text). Да?")
        case .stopAll(let count): String(localized: "Останавливаю все фоновые задачи (\(count)). Да?")
        case .switchProfile(_, let name): String(localized: "Включаю профиль «\(name)». Да?")
        case .open, .hide, .calmer: ""
        }
    }

    /// For the log, in English, without the task's text.
    var logName: String {
        switch self {
        case .open(let place): "open \(place.rawValue)"
        case .hide: "hide"
        case .calmer: "calmer"
        case .startTask(let project, _): "start a task in \(project)"
        case .stopAll(let count): "stop all (\(count))"
        case .switchProfile(_, let name): "switch the profile to \(name)"
        }
    }

    /// For «Журнал», in the person's words.
    var journalName: String {
        switch self {
        case .startTask(let project, let text): String(localized: "задача в \(project): \(text)")
        case .stopAll: String(localized: "остановить все фоновые задачи")
        case .switchProfile(_, let name): String(localized: "профиль «\(name)»")
        case .open, .hide, .calmer: logName
        }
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
