import Foundation

/// A way of working with AI Hub Bar, assembled from blocks (docs/specs/SPEC-modes.md §1, §3). Stored as JSON in
/// `~/Library/Application Support/AI Hub Bar/modes/<id>.json`; exported and imported as `*.aihubbar` files.
/// Decoding is tolerant: unknown or missing blocks fall back to defaults, so files from newer versions still open.
/// Paths are stored with `~` (portable between Macs) and expanded when a mode is applied.
struct Profile: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// SF Symbol shown in the switcher.
    var icon: String
    /// Built-in template the mode started from (`developer`, `video`, …); `custom` for a hand-made one.
    var template: String
    var source: ProjectSource
    var card: ProjectCard
    var stages: [String]
    var metrics: [String]
    /// Speech pace for «Хронометраж».
    var wordsPerMinute: Int
    /// nil = ask «Терминал / Фон» every time.
    var launchMode: LaunchMode?
    /// The service the mode's commands use by default (`AIService.id`); nil = Claude Code.
    var service: String?
    var permissions: PermissionProfile
    var calendar: CalendarMode
    /// «Цель по словам» of a folder profile: words a day in the projects' main files; 0 = no goal.
    var wordGoal: Int
    var showProjects: Bool
    /// «Общие правила» of a git profile: one rules file for all its projects (`~/Projects/CLAUDE.md`, `~`-form), whose
    /// projects keep a journal in `docs/STATUS.md`. Set, Claude's commands follow that file and the journal's Next /
    /// Needs; nil, each project's own CLAUDE.md / AGENTS.md.
    var sharedRules: String?
    /// Commands of a folder mode; «Своя задача» is always there besides these.
    var commands: [CommandTemplate]
    /// The profile's modules in panel order (SPEC-profiles §1); nil in files written before profiles.
    var modules: [ProfileModule]?
    /// The profile's own menu bar (SPEC-profiles §6); nil in files written before it, which take the current one.
    var menuBar: MenuBarConfig?

    init(
        id: String = UUID().uuidString.lowercased(), name: String, icon: String = "sparkle", template: String = "custom",
        source: ProjectSource = .none, card: ProjectCard = .none, stages: [String] = [], metrics: [String] = [], wordsPerMinute: Int = 150,
        launchMode: LaunchMode? = nil, service: String? = nil, permissions: PermissionProfile = .filesOnly, calendar: CalendarMode = .off,
        showProjects: Bool = true, sharedRules: String? = nil, commands: [CommandTemplate] = [],
        modules: [ProfileModule]? = nil, menuBar: MenuBarConfig? = nil, wordGoal: Int = 0
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.template = template
        self.source = source
        self.card = card
        self.stages = stages
        self.metrics = metrics
        self.wordsPerMinute = wordsPerMinute
        self.launchMode = launchMode
        self.service = service
        self.permissions = permissions
        self.calendar = calendar
        self.showProjects = showProjects
        self.sharedRules = sharedRules
        self.commands = commands
        self.modules = modules
        self.menuBar = menuBar
        self.wordGoal = wordGoal
    }

    enum CodingKeys: String, CodingKey {
        case id, name, icon, template, source, card, stages, metrics, wordsPerMinute, launchMode, service, permissions, calendar
        case showProjects, sharedRules, commands, modules, menuBar, wordGoal
    }

    /// The template of profiles made from the setup that ran `report.py`; they keep their shared rules.
    static let legacyReportTemplate = "developer-report"

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString.lowercased()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? String(localized: "Профиль")
        icon = (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? "sparkle"
        template = (try? c.decodeIfPresent(String.self, forKey: .template)) ?? "custom"
        source = (try? c.decodeIfPresent(ProjectSource.self, forKey: .source)) ?? .none
        card = (try? c.decodeIfPresent(ProjectCard.self, forKey: .card)) ?? .none
        stages = (try? c.decodeIfPresent([String].self, forKey: .stages)) ?? []
        metrics = (try? c.decodeIfPresent([String].self, forKey: .metrics)) ?? []
        wordsPerMinute = (try? c.decodeIfPresent(Int.self, forKey: .wordsPerMinute)) ?? 150
        launchMode = try? c.decodeIfPresent(LaunchMode.self, forKey: .launchMode)
        service = try? c.decodeIfPresent(String.self, forKey: .service)
        permissions = (try? c.decodeIfPresent(PermissionProfile.self, forKey: .permissions)) ?? .filesOnly
        calendar = (try? c.decodeIfPresent(CalendarMode.self, forKey: .calendar)) ?? .off
        showProjects = (try? c.decodeIfPresent(Bool.self, forKey: .showProjects)) ?? true
        sharedRules = (try? c.decodeIfPresent(String.self, forKey: .sharedRules)).flatMap { $0.isEmpty ? nil : $0 }
        // A profile written before «Общие правила» that ran `report.py` worked by the projects folder's CLAUDE.md.
        if !c.contains(.sharedRules), template == Self.legacyReportTemplate, let folder = source.folder {
            sharedRules = folder + "/CLAUDE.md"
        }
        commands = (try? c.decodeIfPresent([CommandTemplate].self, forKey: .commands)) ?? []
        modules = (try? c.decodeIfPresent(ModuleList.self, forKey: .modules))?.modules
        menuBar = try? c.decodeIfPresent(MenuBarConfig.self, forKey: .menuBar)
        wordGoal = max(0, (try? c.decodeIfPresent(Int.self, forKey: .wordGoal)) ?? 0)
    }

    /// Stages without the empty items a half-typed list may have.
    var stageList: [String] { stages.filter { !$0.isEmpty } }

    /// The stage that means the work is finished: the last one, as `StageChip`'s colours already treat it.
    var doneStage: String? {
        let list = stageList
        return list.count > 1 ? list.last : nil
    }

    /// `output` patterns of the commands that work on the main file: what they write is derived from it, so it never
    /// becomes the main file itself (`FolderScanner.project`). Commands on the whole project may write the main text.
    var resultPatterns: [String] {
        commands.filter { $0.input == .mainFile }.map(\.output) + [CommandTemplate.customTask.output]
    }
}

/// Where a mode's projects come from (§3).
enum ProjectSource: Codable, Equatable, Sendable {
    /// Git repositories scanned by AI Hub Bar itself (stage 6).
    case gitBuiltin(projects: String)
    /// Every subfolder is a project (stage 4).
    case folders(String)
    /// One inbox folder (stage 4).
    case inbox(String)
    case none

    var title: String {
        switch self {
        case .gitBuiltin: String(localized: "git-репозитории")
        case .folders: String(localized: "папки")
        case .inbox: String(localized: "папка «входящие»")
        case .none: String(localized: "без проектов")
        }
    }

    var isFolders: Bool {
        switch self {
        case .folders, .inbox: true
        default: false
        }
    }

    var isInbox: Bool {
        if case .inbox = self { return true }
        return false
    }

    var isGit: Bool {
        switch self {
        case .gitBuiltin: true
        default: false
        }
    }

    /// The projects folder, `~`-form.
    var folder: String? {
        switch self {
        case let .gitBuiltin(projects): projects
        case let .folders(path), let .inbox(path): path
        case .none: nil
        }
    }

    // The shape Swift writes for an enum with values, kept so files stay readable both ways. «gitReport» — the source
    // that ran `report.py`, dropped — reads as the same folder scanned by AI Hub Bar.
    private enum CodingKeys: String, CodingKey { case gitBuiltin, folders, inbox, none, gitReport }
    private enum ProjectsKey: String, CodingKey { case projects }
    private enum ValueKey: String, CodingKey { case value = "_0" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let inner = try? c.nestedContainer(keyedBy: ProjectsKey.self, forKey: .gitBuiltin) {
            self = .gitBuiltin(projects: try inner.decode(String.self, forKey: .projects))
        } else if let inner = try? c.nestedContainer(keyedBy: ProjectsKey.self, forKey: .gitReport) {
            self = .gitBuiltin(projects: try inner.decode(String.self, forKey: .projects))
        } else if let inner = try? c.nestedContainer(keyedBy: ValueKey.self, forKey: .folders) {
            self = .folders(try inner.decode(String.self, forKey: .value))
        } else if let inner = try? c.nestedContainer(keyedBy: ValueKey.self, forKey: .inbox) {
            self = .inbox(try inner.decode(String.self, forKey: .value))
        } else if c.contains(.none) {
            self = .none
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown project source"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .gitBuiltin(projects):
            var inner = c.nestedContainer(keyedBy: ProjectsKey.self, forKey: .gitBuiltin)
            try inner.encode(projects, forKey: .projects)
        case let .folders(path):
            var inner = c.nestedContainer(keyedBy: ValueKey.self, forKey: .folders)
            try inner.encode(path, forKey: .value)
        case let .inbox(path):
            var inner = c.nestedContainer(keyedBy: ValueKey.self, forKey: .inbox)
            try inner.encode(path, forKey: .value)
        case .none:
            _ = c.nestedContainer(keyedBy: ValueKey.self, forKey: .none)
        }
    }
}

enum ProjectCard: String, Codable, Sendable {
    case statusMD, projectMD, none
}

enum PermissionProfile: String, Codable, CaseIterable, Sendable {
    case code, filesOnly, filesAndWeb

    var title: String {
        switch self {
        case .code: String(localized: "Код: git, сборки, PR")
        case .filesOnly: String(localized: "Только файлы проекта")
        case .filesAndWeb: String(localized: "Файлы + поиск в интернете")
        }
    }
}

enum CalendarMode: String, Codable, CaseIterable, Sendable {
    case off, dates, contentPlan
}

extension LaunchMode: Codable {}

/// `~/…` for paths inside the home folder, so files can move between Macs.
enum PathText {
    static func tilde(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}
