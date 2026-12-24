import Foundation

/// The setup assistant's work in progress (SPEC-modes §5): a mode being assembled block by block, plus the global
/// settings the assistant also asks about (menu bar, panel blocks, reminders). Nothing is saved until «Готово».
struct AssistantDraft: Equatable, Sendable {
    enum Step: String, CaseIterable, Sendable {
        case welcome, template, modules, folder, stages, metrics, calendar, service, commands, launch, menuBar, name, finish

        var title: String {
            switch self {
            case .welcome: String(localized: "Добро пожаловать в AI Hub Bar")
            case .template: String(localized: "Чем вы занимаетесь?")
            case .folder: String(localized: "Где лежат проекты?")
            case .stages: String(localized: "Этапы")
            case .metrics: String(localized: "Что показывать в строке проекта")
            case .calendar: String(localized: "Календарь")
            case .service: String(localized: "Сервис AI")
            case .commands: String(localized: "Команды")
            case .launch: String(localized: "Где запускать и что разрешить")
            case .modules: String(localized: "Что будет в панели")
            case .menuBar: String(localized: "Строка меню")
            case .name: String(localized: "Название и значок")
            case .finish: String(localized: "Всё готово")
            }
        }
    }

    /// What the chosen folder holds, for suggesting the source.
    struct FolderAnalysis: Equatable, Sendable {
        var repositories = 0
        var folders = 0
        var files = 0

        var suggestsGit: Bool { repositories > 0 && repositories * 2 >= folders }

        var text: String {
            if folders == 0, files == 0 { return String(localized: "Папка пуста — проекты появятся, когда вы их создадите.") }
            var parts: [String] = []
            if repositories > 0 { parts.append(String(localized: "git-репозиториев: \(repositories)")) }
            if folders - repositories > 0 { parts.append(String(localized: "обычных папок: \(folders - repositories)")) }
            if files > 0 { parts.append(String(localized: "файлов: \(files)")) }
            return String(localized: "Внутри ") + parts.joined(separator: ", ") + "."
        }

        static func of(_ path: String) -> FolderAnalysis {
            let fm = FileManager.default
            let children = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? []
            var analysis = FolderAnalysis()
            for child in children {
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    analysis.folders += 1
                    if fm.fileExists(atPath: child.appending(path: ".git").path) { analysis.repositories += 1 }
                } else {
                    analysis.files += 1
                }
            }
            return analysis
        }
    }

    var firstLaunch: Bool
    /// nil = «С нуля».
    var templateID: String?
    var mode: Profile
    var menuBar: MenuBarConfig
    /// Built-in modules unticked here (limits, sessions); the rest follow the profile's own settings.
    var hiddenModules: Set<ModuleKind>
    var reminderHours: [Int]
    var analysis: FolderAnalysis?
    var step: Step
    /// A first launch asks only what can't be guessed; the rest comes with «Настроить подробнее».
    private(set) var detailed: Bool
    /// What «Проекты» and «Ближайшее» had before they were switched off, to bring it back when switched on again.
    private var savedSource: ProjectSource?
    private var savedCalendar: CalendarMode?
    /// Optional modules ticked here; they are installed with the profile.
    private(set) var extraModules: [ModuleKind] = []

    init(firstLaunch: Bool, menuBar: MenuBarConfig, hiddenModules: Set<ModuleKind> = [], reminderHours: [Int]) {
        self.firstLaunch = firstLaunch
        mode = Self.blank
        self.menuBar = menuBar
        self.hiddenModules = hiddenModules
        self.reminderHours = reminderHours
        detailed = !firstLaunch
        step = firstLaunch ? .welcome : .template
    }

    static let blank = Profile(
        name: String(localized: "Новый профиль"), icon: "sparkle", template: "custom", source: .folders(String(localized: "~/Documents/Проекты")), card: .projectMD,
        stages: [String(localized: "в работе"), String(localized: "готово")], metrics: ["words", "lastActivity"], launchMode: .background, permissions: .filesOnly,
        calendar: .dates
    )

    /// The steps that apply: the project steps only with «Проекты» (SPEC-profiles §5); cards, stages, metrics,
    /// calendar and commands only for folder projects. The short path of a first launch stops after the folder.
    var steps: [Step] {
        Step.allCases.filter { step in
            switch step {
            case .welcome, .finish: firstLaunch
            case .template, .modules: true
            case .folder: hasProjects
            case .service, .launch: detailed && hasProjects
            case .stages, .metrics, .calendar, .commands: detailed && mode.source.isFolders
            case .menuBar, .name: detailed
            }
        }
    }

    /// «Настроить подробнее» on the last screen of the short path.
    mutating func showAllSteps() {
        let short = steps
        detailed = true
        step = steps.first { !short.contains($0) } ?? step
    }

    // MARK: Modules (SPEC-profiles §5)

    var hasProjects: Bool { mode.source != .none }

    /// The modules the assistant offers; the modules in beta testing stay in Settings, the hidden ones (the Mac's
    /// utilities and «Быстрые команды», `Availability.macTools`) go nowhere.
    /// «Остров у чёлки» only on a Mac with a notch; «Компаньон» on every Mac (SPEC-companion §8).
    @MainActor static var offeredModules: [ModuleKind] {
        ([.limits, .sessions, .skills, .projects, .upcoming, .resources, .keepAwake, .quickCommands, .toggles, .clipboard, .notes, .versions]
            + (NotchGeometry.macHasNotch ? [.notch] : []) + [.companion]
            + [ModuleKind.layout, .quickPrompt, .telegram].filter { !$0.isBeta })
            .filter { !$0.isWithdrawn }
    }

    func hasModule(_ kind: ModuleKind) -> Bool {
        switch kind {
        case .limits, .sessions: !hiddenModules.contains(kind)
        case .projects: hasProjects
        case .upcoming: mode.calendar != .off && mode.source.isFolders
        case .resources, .keepAwake, .quickCommands, .toggles, .clipboard, .notes, .notch, .layout, .quickPrompt, .telegram, .versions, .skills, .companion: extraModules.contains(kind)
        }
    }

    /// «Ближайшее» needs folder projects (their cards and content plans hold the dates).
    func canChange(_ kind: ModuleKind) -> Bool {
        kind != .upcoming || mode.source.isFolders
    }

    mutating func setModule(_ kind: ModuleKind, _ on: Bool) {
        switch kind {
        case .limits, .sessions: if on { hiddenModules.remove(kind) } else { hiddenModules.insert(kind) }
        case .projects:
            if on {
                mode.source = savedSource ?? Self.blank.source
                if let savedCalendar { mode.calendar = savedCalendar }
            } else if hasProjects {
                savedSource = mode.source
                savedCalendar = mode.calendar
                mode.source = .none
                mode.calendar = .off
            }
        case .upcoming:
            if on {
                mode.calendar = savedCalendar.flatMap { $0 == .off ? nil : $0 } ?? .dates
            } else {
                savedCalendar = mode.calendar
                mode.calendar = .off
            }
        case .resources, .keepAwake, .quickCommands, .toggles, .clipboard, .notes, .notch, .layout, .quickPrompt, .telegram, .versions, .skills, .companion:
            extraModules.removeAll { $0 == kind }
            if on { extraModules.append(kind) }
        }
    }

    /// «Компаньон»'s cost notice was answered with «Включить» (Oleh, 2026-12-24).
    var agreedToCompanionCost = false

    /// Whether the assistant is about to switch «Компаньон» on without that yes: it is ticked — by hand or by a
    /// template — and the profiles don't have it yet (`installed`: they do, and the assistant leaves it as it is).
    func mustAskCompanionCost(installed: Bool) -> Bool {
        extraModules.contains(.companion) && !agreedToCompanionCost && !installed
    }

    /// «Включить» or «Отмена» under the notice: «Отмена» unticks it.
    mutating func answerCompanionCost(_ agreed: Bool) {
        if agreed { agreedToCompanionCost = true } else { setModule(.companion, false) }
    }

    var index: Int { steps.firstIndex(of: step) ?? 0 }
    var isFirst: Bool { index == 0 }
    var isLast: Bool { step == steps.last }

    mutating func next() {
        let all = steps
        if let i = all.firstIndex(of: step), i + 1 < all.count { step = all[i + 1] }
    }

    mutating func back() {
        let all = steps
        if let i = all.firstIndex(of: step), i > 0 { step = all[i - 1] }
    }

    /// A template replaces the mode but keeps a folder already chosen.
    /// `hasNotch`: this Mac has a screen with a notch (`NotchGeometry.macHasNotch`); `macTools`: the Mac's utilities
    /// are offered (`Availability.macTools`), else none of them comes ticked.
    mutating func choose(_ template: ProfileTemplate?, hasNotch: Bool = false, macTools: Bool = Availability.macTools) {
        let folder = mode.source.folder
        templateID = template?.id
        mode = template?.mode ?? Self.blank
        mode.id = UUID().uuidString.lowercased()
        savedSource = nil
        savedCalendar = nil
        // A template's own optional modules come ticked, its hidden built-in blocks unticked; a developer's Mac
        // shouldn't fall asleep in the middle of Claude's work (SPEC-profiles §4.2).
        let templateModules = template?.mode.modules ?? []
        extraModules = templateModules.map(\.kind).filter { !$0.isBuiltIn && !$0.isWithdrawn(macTools: macTools) }
        if template?.id == "developer", macTools, !extraModules.contains(.keepAwake) { extraModules.append(.keepAwake) }
        // …and on a MacBook with a notch the island shows what Claude is doing (SPEC-notch §6).
        if template?.id == "developer", hasNotch, !extraModules.contains(.notch) { extraModules.append(.notch) }
        // …and on a Mac without one, Lumen does it on the desktop (SPEC-companion §8).
        if template?.id == "developer", !hasNotch, !extraModules.contains(.companion) { extraModules.append(.companion) }
        // A writer's drafts are kept from the first day (SPEC-content §6): the templates with folder projects.
        if template?.mode.source.isFolders == true, !extraModules.contains(.versions) { extraModules.append(.versions) }
        hiddenModules = Set(templateModules.filter { !$0.shown && [.limits, .sessions].contains($0.kind) }.map(\.kind))
        mode.modules = nil
        if let folder, analysis != nil { setFolder(folder, analysis: analysis) }
        if template?.id == "developer" { menuBar = .make(.limits) }
    }

    /// The folder and the source it suggests: git repositories → the built-in scanner, otherwise folder projects.
    mutating func setFolder(_ path: String, analysis: FolderAnalysis?) {
        self.analysis = analysis
        let folder = PathText.tilde(path)
        if let analysis, analysis.suggestsGit {
            mode.source = .gitBuiltin(projects: folder)
            if mode.card == .projectMD { mode.card = .statusMD }
            mode.permissions = .code
        } else if case .inbox = mode.source {
            mode.source = .inbox(folder)
        } else {
            mode.source = .folders(folder)
            if mode.card == .statusMD { mode.card = .projectMD }
            if mode.permissions == .code { mode.permissions = .filesOnly }
        }
    }
}
