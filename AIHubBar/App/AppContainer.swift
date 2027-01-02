import AppKit
import SwiftUI

/// A module's background service: it works only while `isActive` says so.
@MainActor
protocol ModuleService: AnyObject {
    var isActive: () -> Bool { get set }
}

extension UsageStore: ModuleService {}
extension HubLimitsStore: ModuleService {}
extension SystemMonitor: ModuleService {}
extension KeepAwakeController: ModuleService {}
extension ClipboardHistory: ModuleService {}
extension NotesStore: ModuleService {}
extension NotchIsland: ModuleService {}
extension CompanionController: ModuleService {}
extension LayoutSwitcher: ModuleService {}
extension VersionKeeper: ModuleService {}
extension QuickPromptController: ModuleService {}
extension TelegramBotController: ModuleService {}
extension SkillStore: ModuleService {}

/// «Claude is working», counted one way for the menu bar, the widget and «Не спать».
@MainActor
struct ClaudeActivity {
    let sessions: SessionStore
    let runs: RunStore

    var runningSessions: Int { sessions.items.filter { $0.state == .running }.count }
    /// Sessions working plus background runs.
    var working: Int { runningSessions + runs.running.count }
    var isWorking: Bool { !runs.running.isEmpty || sessions.items.contains { $0.state == .running } }
}

/// Everything the app is made of, created and wired once at launch (docs/specs/SPEC-refactor.md §6): the stores and
/// controllers, the hooks between them, and what starts in the background. `AIHubBarApp` only lays out the scenes
/// and gives every window the same environment (`appEnvironment`).
@MainActor
final class AppContainer {
    let loginItem = LoginItemController()
    let settings: AppSettings
    let store: ProjectStore
    let launcher: LaunchController
    let sessions: SessionStore
    let antigravityWaits: AntigravityWaitWatcher
    let telegramApprovals: TelegramApprovals
    let remoteMachines: RemoteMachines
    /// Shows the tasks agents start through MCP, for «Отменить» or «Запустить» (`AgentTaskGate`).
    let agentTasks = AgentTaskWatch()
    let newComputerHint: NewComputerHint
    let telegramBot: TelegramBotController
    let widgetStatus: WidgetStatusWriter
    let hooks: HookController
    let runs: RunStore
    /// Claude Code sessions AI Hub Bar runs itself (SPEC-remote-sessions stage 2).
    let hosted: HostedSessions
    let requests: AppRequests
    let usage: UsageStore
    let hub: HubLimitsStore
    let claudeAccounts: ClaudeAccountsStore
    let sessionChanges = SessionChangesStore()
    let phones: MobilePhones
    /// The computers this one sees through the relay (SPEC-computers-relay).
    let links: MobileLinks
    let account: MobileAccount
    let modelPrices = ModelPriceStore()
    let claudeConfig: ClaudeConfigStore
    let weeklySummary: WeeklySummarySender
    let monitor: SystemMonitor
    let keepAwake: KeepAwakeController
    let quickTools: QuickToolsController
    let commandHotKeys: CommandHotKeys
    let clipboard: ClipboardHistory
    let notesStore: NotesStore
    let notchIsland: NotchIsland
    let companion: CompanionController
    let layoutSwitcher: LayoutSwitcher
    let quickPrompt: QuickPromptController
    let notifications = NotificationPermission()
    let modes: ProfileStore
    let services: AIServiceStore
    let folders: FolderProjectStore
    let engine: CommandEngine
    let versionKeeper: VersionKeeper
    let batches: BatchRunner
    let calendar: CalendarStore
    let skills: SkillStore

    init() {
        // «Панель» edits the current profile after a start; «Профили» points it at another one for a while.
        UserDefaults.standard.removeObject(forKey: StorageKey.panelProfile)
        // Unit tests run inside this app: it gets throwaway settings and profiles, never the person's own
        // (docs/specs/SPEC-refactor.md §2.4).
        let settings = AppSettings(defaults: TestHost.isActive ? TestHost.defaults : .standard)
        // Applies the current mode to the settings before anything reads them.
        let modes = TestHost.isActive ? ProfileStore(settings: settings, directory: TestHost.modesDirectory) : ProfileStore(settings: settings)
        self.modes = modes
        // The demo copy (`DemoMode`): a profile of its own, sample data, and nothing that reaches outside it.
        let live = !DemoMode.isActive
        if !live { DemoMode.addProfile(to: modes) }
        let services = AIServiceStore(settings: settings)
        self.services = services
        let folders = FolderProjectStore(settings: settings)
        self.folders = folders
        let calendar = CalendarStore(settings: settings, modes: modes)
        self.calendar = calendar
        skills = SkillStore(settings: settings)
        let store = ProjectStore(settings: settings)
        self.settings = settings
        self.store = store
        self.claudeConfig = ClaudeConfigStore(settings: settings, projects: store)
        let requests = AppRequests()
        self.requests = requests
        let sessions = SessionStore()
        self.sessions = sessions
        let antigravityWaits = AntigravityWaitWatcher()
        antigravityWaits.isActive = { [modes] in modes.isOn(.sessions) }
        self.antigravityWaits = antigravityWaits
        let remoteMachines = RemoteMachines(settings: settings, sessions: sessions)
        remoteMachines.isActive = { [modes] in modes.isOn(.sessions) }
        self.remoteMachines = remoteMachines
        let phones = MobilePhones()
        self.phones = phones
        links = MobileLinks(phones: phones, sessions: sessions, remote: remoteMachines)
        links.projectFolder = { [store] name in store.projects.first { $0.name == name }?.path }
        account = MobileAccount(phones: phones)
        let newComputerHint = NewComputerHint(settings: settings, isActive: { [modes] in modes.isOn(.sessions) })
        self.newComputerHint = newComputerHint
        newComputerHint.schedule()
        let telegramApprovals = TelegramApprovals(settings: settings, sessions: sessions)
        self.telegramApprovals = telegramApprovals
        let usage = UsageStore(settings: settings, sessions: sessions)
        self.usage = usage
        let hub = HubLimitsStore(settings: settings)
        self.hub = hub
        let claudeAccounts = ClaudeAccountsStore(settings: settings)
        self.claudeAccounts = claudeAccounts
        claudeAccounts.isActive = { [modes] in modes.isOn(.limits) }
        let monitor = SystemMonitor(settings: settings)
        self.monitor = monitor
        let keepAwake = KeepAwakeController(settings: settings, defaults: TestHost.isActive ? TestHost.defaults : .standard)
        // «Не спать» hidden (`Availability.macTools`): «пока работает Claude» (its switch in «Сессии агентов») and
        // `whileSeen` (in «Компьютеры») still hold; nothing else does.
        keepAwake.isWithdrawn = { [modes] in modes.isWithdrawn(.keepAwake) }
        KeepAwakeController.settleSurvivingRule(settings: settings, modes: modes)
        let clipboard = ClipboardHistory(settings: settings)
        self.clipboard = clipboard
        let notesStore = NotesStore(settings: settings)
        self.notesStore = notesStore
        self.keepAwake = keepAwake
        let notchIsland = NotchIsland(settings: settings)
        self.notchIsland = notchIsland
        let companion = CompanionController(settings: settings)
        self.companion = companion
        let layoutSwitcher = LayoutSwitcher(settings: settings)
        self.layoutSwitcher = layoutSwitcher
        let runs = RunStore(settings: settings)
        self.runs = runs
        let hosted = HostedSessions()
        hosted.claudePath = { [settings] in ClaudeLocator.resolve(configured: settings.claudePath) }
        hosted.isRunElsewhere = { [runs] id in runs.running.contains { $0.continues == id || $0.id == id } }
        self.hosted = hosted
        let engine = CommandEngine(settings: settings, runs: runs)
        self.engine = engine
        let versionKeeper = VersionKeeper(settings: settings, folders: folders)
        self.versionKeeper = versionKeeper
        engine.beforeRun = { [versionKeeper] path, title in versionKeeper.takeBeforeRun(projectPath: path, title: title) }
        engine.tracksVersions = { [versionKeeper] in versionKeeper.isActive() }
        skills.recordSpend = { [engine] in engine.record($0) }
        runs.tracksVersions = { [versionKeeper] in versionKeeper.isActive() }
        let launcher = LaunchController(settings: settings, store: store, runs: runs, usage: usage)
        let telegramBot = TelegramBotController(settings: settings, sessions: sessions, runs: runs, usage: usage, approvals: telegramApprovals)
        telegramBot.remote = remoteMachines
        telegramBot.links = links
        links.toTelegram = { [settings] html in Telegram.notify(.backgroundResults, html: html, settings: settings) }
        self.telegramBot = telegramBot
        telegramApprovals.botReads = { [telegramBot] token in telegramBot.reads(token) }
        self.weeklySummary = WeeklySummarySender(settings: settings, usage: usage, runs: runs, hub: hub, sessions: sessions, projects: store)
        self.launcher = launcher
        let batches = BatchRunner(engine: engine)
        self.batches = batches
        batches.profile = { [modes] id in modes.modes.first { $0.id == id } }
        batches.isHeld = { [launcher] in launcher.guardHold != nil }
        batches.nightStart = { [settings] now in NightQueue.nextStart(hour: settings.nightStartHour, now: now) }
        batches.resetsAt = { [usage] in usage.snapshot?.session?.resetsAt }
        batches.announce = { [settings] batch in
            let summary = batch.summary
            Notifier.post(id: "batch-\(batch.id)", title: summary.title, body: summary.body)
            Telegram.notify(.backgroundResults, html: "📦 <b>\(RunMessage.escape(summary.title))</b>\n\(RunMessage.escape(summary.body))", settings: settings)
        }
        let quickPrompt = QuickPromptController(settings: settings, launcher: launcher, services: services)
        self.quickPrompt = quickPrompt
        let hooks = HookController(settings: settings)
        self.hooks = hooks
        // Each module's service works only while its module does (SPEC-settings §1): one table, not a closure each.
        let moduleServices: [(ModuleKind, any ModuleService)] = [
            (.limits, usage), (.limits, hub), (.resources, monitor), (.keepAwake, keepAwake), (.clipboard, clipboard),
            (.notes, notesStore), (.notch, notchIsland), (.companion, companion), (.layout, layoutSwitcher), (.quickPrompt, quickPrompt),
            (.versions, versionKeeper),
            (.telegram, telegramBot),
            (.skills, skills),
        ]
        for (kind, service) in moduleServices {
            service.isActive = { [modes] in modes.isOn(kind) }
        }
        // The Mac's utilities hidden (`Availability.macTools`): their loops never start, whoever asks — opening the
        // panel starts the monitor's, for one.
        monitor.isWithdrawn = { [modes] in modes.isWithdrawn(.resources) }
        clipboard.isWithdrawn = { [modes] in modes.isWithdrawn(.clipboard) }
        layoutSwitcher.isWithdrawn = { [modes] in modes.isWithdrawn(.layout) }
        if !live {
            // Shown, but never refreshed: a refresh would ask the services for this Mac's real limits.
            usage.isActive = { false }
            hub.isActive = { false }
            claudeAccounts.isActive = { false }
        }
        Notifier.frequency = { [settings, modes] kind in
            if let module = kind.module, modes.isSilenced(module) { return .off }
            return settings.frequency(kind)
        }
        notchIsland.openRequests = { [sessions] in
            sessions.approvals.values.sorted { $0.created < $1.created }.map { request in
                let project = sessions.items.first { $0.id == request.sessionID }?.session.displayProject ?? request.project ?? "Claude"
                return NotchEvent.request(request, project: project, now: Date(timeIntervalSince1970: request.created))
            }
        }
        notchIsland.sessionItems = { [sessions] in sessions.items }
        // «Учитывать другие компьютеры» off: only this Mac's sessions, requests and tasks (SPEC-companion §3).
        let companionItems = { [sessions, settings] in
            sessions.items.filter { settings.companion.otherComputers || $0.session.machine == nil }
        }
        companion.openRequests = { [notchIsland, sessions, settings] in
            guard !settings.companion.otherComputers else { return notchIsland.openRequests() }
            let others = Set(sessions.approvals.values.filter { $0.machineID != nil }.map { "request-\($0.id)" })
            return notchIsland.openRequests().filter { !others.contains($0.id) }
        }
        companion.islandOn = { [modes] in modes.isOn(.notch) }
        companion.readInputs = { [sessions, runs, remoteMachines, monitor, usage, hub, settings, modes] in
            var inputs = CompanionInputs()
            let others = settings.companion.otherComputers
            let items = companionItems()
            inputs.requests = sessions.approvals.values.filter { others || $0.machineID == nil }.count
            inputs.waiting = items.filter { $0.state == .waiting }.count
            let ids = Set(items.map(\.id))
            inputs.stuck = sessions.stuckAlerts.entries.keys.filter(ids.contains).count
            let working = items.filter { $0.state == .running }
            let remoteRuns = others ? remoteMachines.runs.values.joined().filter { $0.state == .running }.count : 0
            inputs.running = working.count + runs.running.count + remoteRuns
            inputs.fullestContext = working.compactMap(\.context).max()
            let now = Date.now
            inputs.taskWay = runs.running.compactMap { $0.way(at: now) }.max()
            // The Mac's memory and disk count only with «Ресурсы» on, as its alerts do.
            if modes.isOn(.resources), let snapshot = monitor.snapshot {
                inputs.resourcesLow = snapshot.pressure == .critical || snapshot.diskFree < Int64(settings.resourceDiskBelowGB) * 1_000_000_000
            }
            inputs.limitPercent = MainService.current(usage: usage, hub: hub, settings: settings)?.firstLimit?.percent
            return inputs
        }
        // Where this Mac's sessions run, for Lumen's walks to their windows (SPEC-companion-life §5): only the name of
        // the terminal program each hook reported.
        companion.sessionPrograms = { [sessions] in
            let local = sessions.items.filter { $0.session.machine == nil }
            return CompanionSessionPrograms(
                asking: local.filter { sessions.approvals[$0.id].map { $0.machineID == nil } ?? false }.compactMap(\.session.termProgram),
                waiting: local.filter { $0.state == .waiting }.compactMap(\.session.termProgram),
                working: local.filter { $0.state == .running }.compactMap(\.session.termProgram),
                workingFolders: local.filter { $0.state == .running }.map { URL(fileURLWithPath: $0.session.projectPath ?? $0.session.cwd) })
        }
        // The notch (or the pill) of each screen where the island shows an event now: Lumen leaps into it (§4.Г).
        companion.islandEvents = { [notchIsland] in
            notchIsland.places.indices.filter { notchIsland.banner(on: $0) != nil }.map { notchIsland.places[$0].geometry.notch }
        }
        companion.menuBarItem = { PanelOpener.itemFrame }
        companion.workStates = { [runs, remoteMachines, settings] in
            var states = Dictionary(companionItems().map { ($0.id, $0.state) }) { first, _ in first }
            for run in runs.runs.suffix(50) {
                states["run:\(run.id)"] = run.state == .running ? .running : run.state == .succeeded ? .done : .error
            }
            if settings.companion.otherComputers {
                for (machine, list) in remoteMachines.runs {
                    for run in list.suffix(20) {
                        states["run:\(machine):\(run.id)"] = run.state == .running ? .running : run.state == .succeeded ? .done : .error
                    }
                }
            }
            return states
        }
        companion.sessionLines = {
            companionItems().filter { [.waiting, .running].contains($0.state) }.prefix(3).map { item in
                // Another computer's session carries its name: «AIHubBar · Air».
                "\(item.session.placeTitle) · \(item.session.actionText ?? item.state.title)"
            }
        }
        companion.summary = { [usage, hub, runs, settings] in
            let main = MainService.current(usage: usage, hub: hub, settings: settings)
            var lines: [String] = []
            if main?.firstLimit?.percent != nil { lines.append(NotchText.earSummary(.sessionLimit, main: main, sessions: [], background: 0)) }
            if !runs.running.isEmpty { lines.append(NotchText.earSummary(.background, main: main, sessions: [], background: runs.running.count)) }
            return lines
        }
        companion.readLimits = { [usage, hub] in
            // Claude's own limits and every other service's, as the panel's rings show them.
            let claude = usage.snapshot.map {
                ServiceUsage.claude($0, forecast: usage.forecast, pace: usage.pace, week: usage.weekUsage, error: usage.lastError)
            }
            var limits: [String: Double] = [:]
            for service in [claude].compactMap({ $0 }) + hub.usages {
                for ring in service.rings { if let percent = ring.percent { limits["\(service.title) · \(ring.title)"] = percent } }
            }
            return limits
        }
        companion.scale = { [settings] in settings.panelTextSize.scale }
        // What a question to Lumen knows about the work: names, states and first lines only (SPEC-companion §5.2).
        companion.readWork = { [companion, runs, remoteMachines, settings] in
            var work = CompanionTalk.Work()
            work.sessions = companionItems().filter { $0.state != .ended }.map { item in
                CompanionTalk.Work.Session(place: item.session.placeTitle, state: item.state.title,
                                           action: item.session.actionText, task: item.session.task)
            }
            work.tasks = runs.running.map { "\($0.project): \($0.task)" }
            if settings.companion.otherComputers {
                for (machine, list) in remoteMachines.runs {
                    let name = settings.remoteMachines.first { $0.id == machine }?.name ?? machine
                    work.tasks += list.filter { $0.state == .running }.map { "\(($0.folder as NSString).lastPathComponent) · \(name): \($0.task ?? "")" }
                }
            }
            work.limits = companion.summary()
            return work
        }
        companion.askModel = { [engine, services, settings] request, partial in
            let claude = AgentLocator.detect("claude")
            guard let route = CompanionTalk.route(request.service, claudeCode: claude != nil, keys: services.hasKey) else {
                return .failure(CompanionTalk.Refusal(code: "nobody"))
            }
            let prompt = request.prompt
            let reply: Swift.Result<(text: String, spend: SpendRecord?, searched: Bool, sources: [String]?), CompanionTalk.Refusal>
            // A picture goes only where it is taken: Claude Code and the Anthropic API.
            if prompt.picture != nil, case .other = route { return .failure(CompanionTalk.Refusal(code: "no-pictures")) }
            switch route {
            case .claudeCode, .anthropic:
                let who: SkillReviewer.Who
                if route == .claudeCode, let claude {
                    who = .claudeCode(claude)
                } else if let key = await APIKeyStore.read(.anthropic), !key.isEmpty {
                    who = .api(key)
                } else {
                    return .failure(CompanionTalk.Refusal(code: "nobody"))
                }
                let scratch = FileManager.default.temporaryDirectory.appending(path: "aihubbar-companion-\(UUID().uuidString)")
                // The text so far goes to the bubble as it is written (SPEC-companion §5.2).
                let onText: @Sendable (String) -> Void = { text in Task { @MainActor in partial(text) } }
                switch await SkillReviewer.ask(prompt, who: who, model: request.model.id, scratch: scratch, onText: onText) {
                case .success(let answer):
                    // The API's tokens count in «Экономика AI» like the app's other model calls, as the companion's (§5.3).
                    let spend = route == .anthropic ? SpendRecord(date: .now, provider: .anthropic, model: answer.model, inputTokens: answer.inputTokens,
                                                                  outputTokens: answer.outputTokens, source: SpendRecord.companion) : nil
                    reply = .success((answer.text, spend, answer.searched, nil))
                case .failure(let refusal):
                    reply = .failure(CompanionTalk.Refusal(code: refusal.code))
                }
            case .other(let provider):
                do {
                    let model = settings.aiServices.model(provider) ?? ""
                    func spend(_ input: Int, _ output: Int) -> SpendRecord {
                        SpendRecord(date: .now, provider: provider, model: model,
                                    inputTokens: input, outputTokens: output, source: SpendRecord.companion)
                    }
                    // OpenAI's and Gemini's own search (§8, stage 2), the answer whole; refused — asked the plain way.
                    if prompt.web, CompanionWebSearch.supports(provider, baseURL: settings.aiServices.baseURL(provider)),
                       case .answered(let answer) = try await CompanionWebSearch.ask(provider, config: settings.aiServices,
                                                                                     system: prompt.system, user: prompt.user) {
                        reply = .success((answer.text, spend(answer.inputTokens, answer.outputTokens), answer.searched,
                                          answer.searched ? answer.sources : nil))
                    } else {
                        // The other services' answers are shown as they are written too (SPEC-companion §5.2).
                        let answer = try await APIClient.stream(provider, config: settings.aiServices, prompt: prompt.user, system: prompt.system,
                                                                maxTokens: prompt.maxTokens) { text in Task { @MainActor in partial(text) } }
                        reply = .success((answer.text, spend(answer.inputTokens, answer.outputTokens), false, nil))
                    }
                } catch {
                    reply = .failure(CompanionTalk.Refusal(code: error.localizedDescription))
                }
            }
            switch reply {
            case .success(let answer):
                if let spend = answer.spend { engine.record(spend) }
                let service = switch route {
                case .claudeCode: "Claude Code"
                case .anthropic: "Anthropic API"
                case .other(let provider): provider.title
                }
                AppLog.action("Companion answered a question via \(service) (\(request.model.rawValue))\(answer.searched ? " with a web search" : "")\(prompt.picture == nil ? "" : " with a picture of the screen")",
                              says: String(localized: "\(settings.companion.displayName): ответ на вопрос (\(service))"))
                return .success(CompanionTalk.Reply(text: answer.text, searched: answer.searched, sources: answer.sources))
            case .failure(let refusal):
                return .failure(refusal)
            }
        }
        companion.readNotes = { [settings] question in
            // The main account's notes and those of accounts with a config folder of their own.
            let roots = await MainActor.run { [CompanionMemory.claudeProjects] + settings.claudeAccounts.map { CompanionMemory.claudeProjects(configDir: $0.expandedDir) } }
            return await Task.detached(priority: .userInitiated) { CompanionMemory.claudeNotes(in: roots, for: question) }.value
        }
        AppDelegate.readAloud = { [companion] text in companion.readAloud(text, from: "the Service") }
        companion.readPast = { await Task.detached(priority: .userInitiated) { ActionJournal.load() }.value }
        companion.readLeft = { [companion, sessions, runs, remoteMachines, settings] in
            let others = settings.companion.otherComputers
            let items = sessions.items.filter { others || $0.session.machine == nil }
            var left = CompanionLeft()
            left.requests = companion.readInputs().requests
            left.waiting = items.filter { $0.state == .waiting }.map(\.session.placeTitle)
            left.working = items.filter { $0.state == .running }.map(\.session.placeTitle)
            left.tasks = runs.running.map { "\($0.project): \($0.task)" }
            if others {
                for (machine, list) in remoteMachines.runs {
                    let name = settings.remoteMachines.first { $0.id == machine }?.name ?? machine
                    left.tasks += list.filter { $0.state == .running }.map { "\(($0.folder as NSString).lastPathComponent) · \(name): \($0.task ?? "")" }
                }
            }
            return left
        }
        companion.readQueue = { [launcher] in
            launcher.queued.sorted { $0.launchAt < $1.launchAt }.map { launch in
                "\(launch.projectName) · \(launch.launchAt.formatted(date: .omitted, time: .shortened))"
            }
        }
        let shortcuts = CompanionShortcuts.Shelf()
        companion.readShortcuts = { shortcuts.current() }
        companion.takePicture = { whole in await CompanionEye.take(whole: whole) }
        companion.canSearch = { [services] service in
            CompanionTalk.searches(CompanionTalk.route(service, claudeCode: AgentLocator.detect("claude") != nil, keys: services.hasKey))
        }
        companion.searchesWeb = { [services, settings] service in
            let config = settings.aiServices
            return CompanionTalk.searchesWeb(CompanionTalk.route(service, claudeCode: AgentLocator.detect("claude") != nil, keys: services.hasKey),
                                             baseURL: { config.baseURL($0) })
        }
        launcher.codexPath = { [services] in services.agents[.codex]?.path }
        hosted.codexPath = { [services] in services.agents[.codex]?.path }
        hosted.antigravityPath = { [services] in services.agents[.antigravity]?.path }
        hosted.codexWindows = sessions.codexWindows
        sessions.antigravityHome = .live
        launcher.codexLimits = { [hub] in hub.usages.first { $0.hubSource == .codex }?.rings ?? [] }
        hub.mainUsage = { [usage, hub, settings] in MainService.current(usage: usage, hub: hub, settings: settings) }
        hub.claudePercent = { [usage] in [usage.snapshot?.session?.utilization, usage.snapshot?.week?.utilization].compactMap { $0 }.max() }
        notchIsland.hasEarContent = { [usage, hub, sessions, runs, settings] ear in
            switch ear {
            case .sessionLimit: MainService.current(usage: usage, hub: hub, settings: settings)?.firstLimit != nil
            case .weekLimit: MainService.current(usage: usage, hub: hub, settings: settings)?.secondLimit != nil
            case .otherAI: NotchText.fullestOther(MainService.others(usage: usage, hub: hub, settings: settings)) != nil
            case .sessions: sessions.items.contains { $0.state == .waiting || $0.state == .running }
            case .background: !runs.running.isEmpty
            case .none: false
            }
        }
        Notifier.island = { [notchIsland] id, kind, title, body, target in
            notchIsland.notification(id: id, kind: kind, title: title, body: body, target: target)
        }
        Notifier.companion = { [companion] id, kind, title, body, target in
            companion.notification(id: id, kind: kind, title: title, body: body, target: target)
        }
        sessions.approvalsEnabled = { [settings] in settings.approvalsFromApp }
        self.widgetStatus = WidgetStatusWriter { [sessions, runs, store, keepAwake, modes] in
            WidgetStatus(
                waiting: sessions.items.filter { $0.state == .waiting }.map(\.session.displayProject),
                waitingSessions: sessions.items.filter { $0.state == .waiting }
                    .map { WidgetStatus.Session(id: $0.id, project: $0.session.displayProject) },
                running: ClaudeActivity(sessions: sessions, runs: runs).working,
                problems: store.projects.filter { $0.health == .red }.map(\.name),
                // The switch, as in the panel and the bot (#251): its «off» only ends the manual hold, so a rule keeping
                // the Mac awake must not show it on, or the tap would do nothing.
                keepAwake: modes.isOn(.keepAwake) && keepAwake.manualUntil != nil,
                keepAwakeInstalled: modes.isOn(.keepAwake)
            )
        }
        keepAwake.claudeWorking = { [sessions, runs] in
            ClaudeActivity(sessions: sessions, runs: runs).isWorking
        }
        keepAwake.seen = { [phones, runs] in (!phones.phones.isEmpty, phones.connected, !runs.running.isEmpty) }
        phones.onConnectedChange = { [keepAwake] in keepAwake.evaluate() }
        modes.didApply = { [telegramBot] in
            telegramBot.profileChanged()
            // A first profile turns the limits on: the loop would otherwise wait out its 5 minutes.
            if usage.snapshot == nil { Task { await usage.refresh() } }
            if hub.limits.isEmpty { Task { await hub.refresh() } }
            Task { await store.refresh() }
            Task { await folders.refresh() }
            Task { await calendar.refresh() }
            hooks.refresh()
            remoteMachines.sync()
        }
        AppDelegate.willTerminate = {
            keepAwake.releaseOnQuit()
            // Not asked (an update, a logout): they go on at the next launch.
            if !hosted.quitting { hosted.quit(keep: true) }
        }
        AppDelegate.shouldTerminate = { HostedQuit.ask(hosted) }
        SessionActions.openConversation = { [hosted, requests] id in
            guard hosted.isHosted(id) else { return false }
            MainRoute.shared.conversation = id
            UserDefaults.standard.set(MainSection.sessions.rawValue, forKey: MainSection.storageKey)
            requests.openWindow(.main)
            return true
        }
        GlobalHotKey.action = { QuickSearch.show() }
        QuickSearch.open = { [requests] in requests.openWindow(.search) }
        quickPrompt.openWindow = { [requests] in requests.openWindow(.quickPrompt) }
        quickPrompt.openSettings = { [requests] in
            SettingsRoute.open(module: .quickPrompt)
            requests.openWindow(.settings)
        }
        let quickTools = QuickToolsController(settings: settings)
        self.quickTools = quickTools
        telegramBot.runCommand = { [quickTools] command in await quickTools.runForBot(command) }
        telegramBot.currentProfile = { [modes] in modes.current.map { ($0.id, $0.name) } }
        telegramApprovals.handledElsewhere = { [telegramBot] in telegramBot.handlesRequests }
        telegramBot.launcher = launcher
        // The panel's switch (#251): the manual hold, not any rule that keeps the Mac awake.
        telegramBot.keepAwakeState = { [modes, keepAwake] in modes.isOn(.keepAwake) ? keepAwake.manualUntil != nil : nil }
        telegramBot.setKeepAwake = { [modes, keepAwake] on in
            // An old button after the module went off or was hidden: nothing to switch.
            guard modes.isOn(.keepAwake) else { return }
            if on { keepAwake.holdManually(for: 3600) } else { keepAwake.stopManual() }
        }
        telegramBot.projectList = { [store] in store.projects }
        telegramBot.limitServices = { [usage, hub] in
            (usage.snapshot.map { [ServiceUsage.claude($0, forecast: usage.forecast, week: usage.weekUsage, error: usage.lastError)] } ?? []) + hub.usages
        }
        self.commandHotKeys = CommandHotKeys(settings: settings) { [modes] in modes.isOn(.quickCommands) }
        commandHotKeys.quickPromptOn = { [modes] in modes.isOn(.quickPrompt) }
        IntentBridge.settings = settings
        IntentBridge.quickTools = quickTools
        IntentBridge.sessions = sessions
        IntentBridge.projects = { [store] in store.projects }
        IntentBridge.keepAwake = { [modes, keepAwake] choice in
            guard modes.isOn(.keepAwake) else { return nil }
            switch choice {
            case .hour: keepAwake.holdManually(for: 3600)
            case .untilOff: keepAwake.holdManually(for: nil)
            case .off: keepAwake.stopManual()
            }
            return KeepAwakeText.status(keepAwake.reason)
        }
        IntentBridge.startTask = { [launcher] text, project in
            let path = project.launchTarget.path
            // A launch under way in this project would drop the new task without a word.
            guard !launcher.working.contains(path) else {
                return String(localized: "Не запущено: в этом проекте уже запускается другая задача.")
            }
            launcher.launch(.customTask(text), in: project, mode: .background)
            // The launcher answers through the project's message: started, a question about the limit, or an error.
            for _ in 0..<40 {
                if let message = launcher.messages[path] {
                    // A question nobody can answer from Shortcuts means nothing started.
                    let asks = launcher.pendingLimit[path] != nil || launcher.pendingConfirmation[path] != nil
                    return asks ? String(localized: "Не запущено. \(message.text)") : message.text
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return String(localized: "Запускается: \(project.name)")
        }
        layoutSwitcher.openSettings = { [requests] in
            SettingsRoute.open(module: .layout)
            requests.openWindow(.settings)
        }
        if MainWindowFeature.isOn {
            AppDelegate.reopen = { [requests] in requests.openWindow(.main) }
            GlobalHotKey.mainWindowAction = { [requests] in requests.openWindow(.main) }
            DockPresence.setting = { [settings] in settings.dockIcon }
            // Once the app has started: `NSApp` doesn't exist yet here.
            Task { @MainActor in DockPresence.update() }
        }
        AppDelegate.openFile = { url in
            modes.prepareImport(from: url)
            SettingsRoute.open(.modes)
            requests.openWindow(.settings)
        }
        AppLog.info("AI Hub Bar \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") started")
        // Unit tests use the app as their host; keep it from scanning projects in the background.
        if !TestHost.isActive, !live {
            DemoMode.show(in: self)
        }
        if !TestHost.isActive {
            if live {
                store.start()
                followBetaUpdates()
                Updates.start()
                sessions.start()
                hosted.sent.begin()
                hosted.restore()
                remoteMachines.start()
                agentTasks.start()
                antigravityWaits.start()
                telegramApprovals.start()
                widgetStatus.start { [keepAwake, widgetStatus, modes] on in
                    // A control or a shortcut left from before the module went off or was hidden: nothing to switch.
                    guard modes.isOn(.keepAwake) else {
                        widgetStatus.update()
                        return
                    }
                    AppLog.action("Keep awake \(on ? "on" : "off") from the widget or Control Center", says: (on ? String(localized: "«Не спать» включено") : String(localized: "«Не спать» выключено")))
                    if on { keepAwake.holdManually(for: nil) } else { keepAwake.stopManual() }
                    widgetStatus.update()
                } onRefreshLimits: { [usage, hub] in
                    AppLog.info("Limits refresh from the widget")
                    Task { await usage.refresh() }
                    Task { await hub.refresh() }
                }
                runs.start()
                requests.listen()
                usage.start()
                hub.start()
                claudeAccounts.start()
                telegramBot.start()
                phones.appState = MobileAppState(
                    settings: settings, sessions: sessions, runs: runs, usage: usage, limits: hub, projects: store,
                    launcher: launcher, services: services, remote: remoteMachines, prices: modelPrices, hosted: hosted)
                phones.appState?.keepsAwake = { [keepAwake] in keepAwake.reason != nil }
                // Lumen on the phone (README «The companion»): its look, a question as the bubble's, its OpenAI voice.
                phones.appState?.companion = Mobile.CompanionSide(
                    row: { [settings, companion] in
                        let own = settings.companion
                        return Mobile.CompanionRow(name: own.displayName, figure: own.figure.rawValue, answers: companion.isActive(),
                                                   // The wire knows `system` and `openai`: Piper's and Gemini's
                                                   // voices stay the Mac's own, and the phone says the answer in its voice.
                                                   voice: own.voiceEngine == .openai ? "openai" : "system")
                    },
                    ask: { [companion] ask, part in
                        await companion.answerAway(ask.text, history: Mobile.companionHistory(ask.history), detailed: ask.detailed, part: part)
                    },
                    speech: { [settings] text in
                        let (voice, base) = await MainActor.run { (settings.companion.openAIVoice, settings.aiServices.baseURL(.openai)) }
                        return await Mobile.openAISpeech(text, voice: voice, baseURL: base)
                    })
                phones.appState?.resumeLaterContinues()
                phones.start()
                links.start()
                phones.onKnockRequest = { [requests] in requests.openWindow(.pairRequest) }
                phones.onLANKnock = { name in
                    Notifier.post(id: "lan-knock", title: String(localized: "«\(name)» в этой сети просит код"),
                                  body: String(localized: "Кликните, чтобы показать код. Не знаете этот компьютер — закройте уведомление."),
                                  target: .window(id: WindowID.pairRequest.rawValue))
                }
                account.start()
                weeklySummary.start()
                keepAwake.start()
                // The demo copy leaves the keys to the installed app.
                GlobalHotKey.register(settings.panelHotKey)
                GlobalHotKey.registerOpenPanel(settings.openPanelHotKey)
                if MainWindowFeature.isOn { GlobalHotKey.registerMainWindow(settings.mainWindowHotKey) }
                GlobalHotKey.registerIsland(settings.notch.hotKeys)
            }
            monitor.start()
            PanelOpener.otherItemWindow = { [layoutSwitcher] in layoutSwitcher.statusWindow }
            Task {
                try? await Task.sleep(for: .seconds(5))
                PanelOpener.logItem()
            }
            GlobalHotKey.islandAction = { [notchIsland] allow in notchIsland.answerByKey(allow: allow) }
            if live {
                quickPrompt.start()
                commandHotKeys.start { [quickTools] command in quickTools.runFromHotKey(command) }
                // Not in the demo copy: the clipboard and the keyboard are the person's own.
                clipboard.start()
                layoutSwitcher.start()
            }
            // Windows can only be made once the app has finished launching.
            DispatchQueue.main.async { [unowned self] in
                notchIsland.start { [unowned self] index in
                    AnyView(NotchIslandView(index: index).appEnvironment(self))
                }
                companion.start { [unowned self] in
                    AnyView(CompanionView(controller: companion).appEnvironment(self))
                }
            }
            // The shell lookup first: the scan reports which agents it found.
            Task {
                await AgentLocator.refreshShellPaths()
                await services.scan()
            }
            folders.start()
            versionKeeper.start()
            // A first start: the assistant sets up the first profile (SPEC-modes §5).
            // The menu bar label, which opens windows, has to be on screen first.
            if modes.needsAssistant {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    requests.openWindow(.assistant)
                }
            }
            calendar.start()
            skills.start()
            if live {
                launcher.start()
                batches.start()
                // After the menu bar item is up, so the alert is not the first thing of a login.
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    CrashReports.checkAtLaunch()
                }
            }
            // A click on a notification and on the island's banner do the same.
            let handle: (NotificationAction.Resolution) -> Void = { resolution in
                switch resolution {
                case let .showSession(id):
                    if let session = sessions.sessionNow(id) { SessionActions.show(session) }
                case let .decide(requestID, allow):
                    sessions.decide(requestID: requestID, allow: allow)
                case let .decideAgentTask(id, allow):
                    AgentTaskFiles.decide(id, allow: allow)
                case let .openURL(url):
                    NSWorkspace.shared.open(url)
                case let .openRunLog(id):
                    runs.selectedLogRunID = id
                    requests.openWindow(.runLog)
                case let .openFile(path):
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                case let .openChanges(projectPath, before):
                    versionKeeper.shown = .init(projectPath: projectPath, before: before)
                    requests.openWindow(.versions)
                case let .openWindow(id):
                    // The id comes from a notification or a widget link, stored as text.
                    if let window = WindowID(rawValue: id) { requests.openWindow(window) }
                case let .openSkill(id):
                    // The panel reads it when it opens and shows the skill's card.
                    self.skills.pendingSkill = id
                    PanelOpener.toggle()
                case let .handOver(ids):
                    launcher.handOver(ids: ids)
                case .nothing:
                    break
                }
            }
            NotificationRouter.shared.install(handle)
            notchIsland.perform = handle
            companion.perform = handle
            companion.openQuickPrompt = { [quickPrompt] in quickPrompt.show() }
            companion.sendAsTask = { [quickPrompt] task in quickPrompt.show(text: task) }
            // What Lumen may do when told to (SPEC-companion-acts §2): only these, each one a command the app already has.
            // A session row of another computer → the link to it: its own, or the link of the same computer when the row
            // came over SSH (a computer reached both ways goes through the link).
            let linkOf: @MainActor (SessionMachine) -> String? = { [links, remoteMachines] machine in
                if let pairing = links.pairing(forMachine: machine.id) { return pairing }
                guard let computer = remoteMachines.computerIDs[machine.id] else { return nil }
                return links.links.first { $0.computer.caseInsensitiveCompare(computer) == .orderedSame }?.id
            }
            companion.readKnown = { [store, modes, runs, sessions, links, settings, hosted, remoteMachines, services] in
                var known = CompanionAction.Known()
                known.projects = store.projects.map(\.name)
                known.profiles = modes.modes.map { .init(id: $0.id, name: $0.name) }
                known.tasks = runs.running.map { .init(id: $0.id, name: $0.project) }
                known.taskTitles = Dictionary(runs.running.map { ($0.id, $0.commandTitle + " " + $0.task) }, uniquingKeysWith: { first, _ in first })
                // The Mac's quick switches a voice may ask for: never the tiles that delete or unmount.
                known.switches = CompanionAction.Switch.offered(tiles: QuickToggle.available(installed: modes.activeModules),
                                                                 macTools: !modes.isWithdrawn(.toggles))
                known.keepsAwake = modes.isOn(.keepAwake)
                known.hostsSessions = AgentKind.conversational.contains { services.agents[$0] != nil }
                known.sessions = sessions.items
                    .filter { $0.state != .ended && (settings.companion.otherComputers || $0.session.machine == nil) }
                    .map { .init(id: $0.id, name: $0.session.placeTitle) }
                // Sessions AI Hub Bar runs itself — here or on a linked computer — and ended ones that can go on.
                known.writable = sessions.items.compactMap { item in
                    let session = item.session
                    guard [.claudeCode, .codex].contains(session.agent) else { return nil }
                    if let machine = session.machine {
                        // Any session there: one its hub does not run and is open, that computer offers to continue as a copy.
                        guard settings.companion.otherComputers, linkOf(machine) != nil else { return nil }
                    } else {
                        guard hosted.isHosted(session.id) || item.state == .ended else { return nil }
                    }
                    return .init(id: item.id, name: session.placeTitle)
                }
                // Sessions of a computer reached only over SSH: no message goes into them from here (said so when asked).
                if settings.companion.otherComputers {
                    known.sshSessions = sessions.items.compactMap { item in
                        guard [.claudeCode, .codex].contains(item.session.agent), let machine = item.session.machine,
                              remoteMachines.computerIDs[machine.id] != nil || settings.remoteMachines.contains(where: { $0.id == machine.id }),
                              linkOf(machine) == nil else { return nil }
                        return .init(id: item.id, name: item.session.placeTitle)
                    }
                }
                // Other computers that take a background task for Claude Code right now: linked, then added over SSH.
                var notReady: [String: CompanionAction.Known.NotReady] = [:]
                let linked: [CompanionAction.Known.Computer] = links.links.compactMap { link in
                    guard link.online, let computer = links.computer(link.id) else { notReady[link.name] = .offline; return nil }
                    guard computer.hasClaude else { notReady[link.name] = .noClaude; return nil }
                    guard computer.backgroundAllowed else { notReady[link.name] = .noBackground; return nil }
                    let projects = computer.startable.compactMap { project in
                        project.key.map { CompanionAction.Known.Named(id: $0, name: project.name) }
                    }
                    return projects.isEmpty ? nil : .init(pairing: link.id, name: link.name, projects: projects, computer: link.computer)
                }
                // Over SSH: answering now, Claude Code there, background tasks allowed, a project that is not the home folder.
                let startable = remoteMachines.startable
                let ssh: [CompanionAction.Known.Computer] = settings.remoteMachines.filter(\.isOn).compactMap { machine in
                    guard let place = startable.first(where: { $0.machine.id == machine.id }) else {
                        notReady[machine.title] = remoteMachines.links[machine.id] == .connected ? .noClaude : .offline
                        return nil
                    }
                    guard place.agents.claude else { notReady[machine.title] = .noClaude; return nil }
                    guard place.agents.background else { notReady[machine.title] = .noBackground; return nil }
                    let projects = place.projects.filter { !$0.isHome }.map { CompanionAction.Known.Named(id: $0.path, name: $0.name) }
                    return projects.isEmpty ? nil : .init(pairing: "", name: machine.title, projects: projects,
                                                          computer: remoteMachines.computerIDs[machine.id] ?? "", ssh: machine.id)
                }
                known.computers = CompanionAction.merge(linked: linked, ssh: ssh)
                // One that takes tasks one way is not refused for the other.
                for computer in known.computers { notReady[computer.name] = nil }
                known.notReady = notReady
                return known
            }
            companion.act = { [store, modes, runs, launcher, requests, companion, sessions, links, quickPrompt, hosted, quickTools, keepAwake, remoteMachines, services, settings] action in
                switch action {
                case .setSwitch(let which, let on):
                    let tile: QuickToggle = switch which {
                    case .darkMode: .darkMode
                    case .lockScreen: .lockScreen
                    case .displayOff: .displaySleep
                    case .telegram: .telegram
                    case .island: .notchIsland
                    }
                    quickTools.refreshStates()
                    // The tile flips; asked for the state it is in already, nothing is pressed.
                    if which.hasState, quickTools.isOn(tile) == on {
                        return .failed(on ? String(localized: "Это уже включено.") : String(localized: "Это уже выключено."))
                    }
                    quickTools.perform(tile)
                case .keepAwake(let minutes):
                    keepAwake.holdManually(for: minutes.map { TimeInterval($0 * 60) })
                case .letSleep:
                    keepAwake.stopManual()
                case .openProject(let name, let terminal):
                    guard let project = store.projects.first(where: { $0.name == name }) else {
                        return .failed(CompanionAction.Problem.noProject(name).note ?? "")
                    }
                    if terminal { ProjectActions.openInTerminal(project.path) } else { ProjectActions.openInFinder(project.path) }
                case .startSession(let name, let text):
                    guard let project = store.projects.first(where: { $0.name == name }) else {
                        return .failed(CompanionAction.Problem.noProject(name).note ?? "")
                    }
                    Task { @MainActor in
                        do {
                            // The one the last session was started with, else the first there is.
                            let here = AgentKind.conversational.filter { services.agents[$0] != nil }
                            let agent = settings.quickPrompt.lastSessionAgent.flatMap { here.contains($0) ? $0 : nil } ?? here.first ?? .claudeCode
                            let id = try await hosted.start(agent, folder: project.path, project: project.name, text: text)
                            companion.report(String(localized: "Сессия в \(name) начата."))
                            // Its window comes forward once the list has it.
                            try? await Task.sleep(for: .seconds(1))
                            if let item = sessions.items.first(where: { $0.id == id }) { SessionActions.show(item.session) }
                        } catch {
                            companion.report(error.localizedDescription)
                        }
                    }
                    return .said(String(localized: "Начинаю сессию в \(name)…"))
                case .open(.panel):
                    PanelOpener.open()
                case .open(.settings):
                    companion.openSettings()
                case .openTopic(let id, let inSettings):
                    guard let topic = HelpTopic(rawValue: id) else { return .failed(String(localized: "Не получилось открыть окно.")) }
                    NSApp.activate()
                    if inSettings, let pane = topic.settings {
                        SettingsRoute.open(pane)
                        requests.openWindow(.settings)
                    } else {
                        UserDefaults.standard.set(topic.rawValue, forKey: StorageKey.helpTopic)
                        requests.openWindow(.help)
                    }
                case .open(let place) where MainSection(rawValue: place.rawValue) != nil && WindowID(rawValue: place.rawValue) == nil:
                    // The main window on that section.
                    UserDefaults.standard.set(place.rawValue, forKey: MainSection.storageKey)
                    NSApp.activate()
                    requests.openWindow(.main)
                case .open(let place):
                    guard let window = WindowID(rawValue: place.rawValue) else { return .failed(String(localized: "Не получилось открыть окно.")) }
                    NSApp.activate()
                    requests.openWindow(window)
                case .openSession(let id, let place):
                    guard let item = sessions.items.first(where: { $0.id == id }) else {
                        return .failed(CompanionAction.Problem.noSession(place).note ?? "")
                    }
                    SessionActions.show(item.session)
                case .startTask(let name, let text, let remote?) where remote.ssh != nil:
                    // Over SSH, as «Новая задача» sends it there: the helper runs `claude -p` in that folder.
                    let machineID = remote.ssh ?? ""
                    guard let place = remoteMachines.startable.first(where: { $0.machine.id == machineID }), place.agents.claude else {
                        return .failed(CompanionAction.Problem.computerNotReady(remote.name, .offline).note ?? "")
                    }
                    guard place.agents.background else {
                        return .failed(CompanionAction.Problem.computerNotReady(remote.name, .noBackground).note ?? "")
                    }
                    guard place.projects.contains(where: { $0.path == remote.key && !$0.isHome }) else {
                        return .failed(CompanionAction.Problem.noProject(name).note ?? "")
                    }
                    Task { @MainActor in
                        if let failure = await remoteMachines.startRun(machineID: machineID, folder: remote.key, task: text) {
                            companion.report(String(localized: "Не запустилась на «\(remote.name)»: \(failure)"))
                        } else {
                            companion.report(String(localized: "Запущено на \(remote.name)."))
                        }
                    }
                    return .said(String(localized: "Отправляю на \(remote.name)…"))
                case .startTask(let name, let text, let remote?):
                    // Through the link, as «Новая задача» sends it; the answer comes later.
                    Task { @MainActor in
                        switch await links.startTask(on: remote.pairing, project: remote.key, agent: "claude", text: text,
                                                     whenLimit: remote.afterReset ? "after_reset" : nil) {
                        case .started(let run):
                            companion.report(run == nil && remote.afterReset ? String(localized: "Запустится на \(remote.name) после сброса лимита.")
                                : String(localized: "Запущено на \(remote.name)."))
                        case .question("limit", let question) where !remote.afterReset:
                            // A limit there: the next «Да?» is to start after its reset — «сейчас» is only by hand.
                            var later = remote
                            later.afterReset = true
                            companion.propose(.startTask(project: name, text: text, on: later),
                                              saying: String(localized: "\(remote.name) сначала спрашивает: \(question)"))
                        case .question(_, let question):
                            // The other computer asks first (a limit, a busy folder): «Новая задача» answers it.
                            companion.report(String(localized: "\(remote.name) сначала спрашивает: \(question)"))
                            quickPrompt.show(computer: "link:" + remote.pairing, project: name, text: text)
                        case .failed(let why):
                            companion.report(why)
                        }
                    }
                    return .said(String(localized: "Отправляю на \(remote.name)…"))
                case .startTask(let name, let text, nil):
                    guard let project = store.projects.first(where: { $0.name == name }) else {
                        return .failed(CompanionAction.Problem.noProject(name).note ?? "")
                    }
                    launcher.launch(ClaudeCommand.customTask(text), in: project, mode: .background)
                case .stopTask(let id, let project):
                    guard runs.run(id: id)?.state == .running else { return .failed(CompanionAction.Problem.noTask(project).note ?? "") }
                    runs.stop(id)
                case .stopAll:
                    if runs.stopAll() == 0 { return .failed(CompanionAction.Problem.nothingRuns.note ?? "") }
                case .switchProfile(let id, _):
                    modes.select(id)
                case .runShortcut(let name):
                    // The system runs it; how it ended comes as one more line.
                    Task { @MainActor in
                        let ended = await CompanionShortcuts.run(name)
                        if ended.ok, let answer = ended.answer {
                            // What the shortcut gave back (the home's state): its text is DATA for the next question.
                            companion.report(String(localized: "Команда «\(name)» ответила: \(answer)"), data: true)
                        } else if ended.ok {
                            companion.report(String(localized: "Команда «\(name)» выполнена."))
                        } else {
                            companion.report(String(localized: "Команда «\(name)» не выполнилась."))
                        }
                    }
                    return .said(String(localized: "Запускаю команду «\(name)»."))
                case .continueSession(let id, let place, let text, let asCopy, let afterReset):
                    guard let item = sessions.items.first(where: { $0.id == id }) else {
                        return .failed(CompanionAction.Problem.noSession(place).note ?? "")
                    }
                    let session = item.session
                    if let machine = session.machine {
                        // Through the link: into a session its hub runs, or an ended one going on there.
                        guard let pairing = linkOf(machine) else {
                            // Reached only over SSH: the helper there neither writes into a session nor continues it.
                            return .failed(CompanionAction.Problem.sessionOverSSH(place).note ?? "")
                        }
                        let writable = links.sessionRow(id, on: pairing)?.writable == true
                        Task { @MainActor in
                            if writable {
                                companion.report(await links.intoSession(id, text: text, on: pairing) ?? String(localized: "Сообщение в сессии \(place)."))
                                return
                            }
                            let (answer, note) = await links.continueSession(on: pairing, session: session, text: text, whenLimit: afterReset ? "after_reset" : nil,
                                                                                  ifOpen: asCopy ? "fork" : nil)
                            switch answer {
                            case .started:
                                companion.report(note ?? String(localized: "Сессия \(place) продолжается."))
                            case .question("session_open", let question) where !asCopy:
                                // The session is open there: its question is the next «Да?» — a copy goes on, the open one stays.
                                companion.propose(.continueSession(id: id, place: place, text: text, asCopy: true, afterReset: afterReset),
                                                  saying: String(localized: "\(machine.name) сначала спрашивает: \(question)"))
                            case .question("limit", let question) where !afterReset:
                                // A limit there: the next «Да?» is to go on after its reset — «сейчас» is only by hand.
                                companion.propose(.continueSession(id: id, place: place, text: text, asCopy: asCopy, afterReset: true),
                                                  saying: String(localized: "\(machine.name) сначала спрашивает: \(question)"))
                            case .question(_, let question):
                                // Another question of that computer's (a limit): answered by hand, at the session.
                                companion.report(String(localized: "\(machine.name) сначала спрашивает: \(question)") + " "
                                    + String(localized: "Ответить можно в «Компьютерах»: «Продолжить…» у этой сессии."))
                            case .failed(let why):
                                companion.report(why)
                            }
                        }
                        return .said(String(localized: "Отправляю в сессию \(place)…"))
                    }
                    if hosted.isHosted(id) {
                        return hosted.send(id, text) ? .said(String(localized: "Сообщение в сессии \(place)."))
                            : .failed(String(localized: "Сессия \(place) не приняла сообщение."))
                    }
                    guard item.state == .ended else { return .failed(CompanionAction.Problem.sessionElsewhere(place).note ?? "") }
                    Task { @MainActor in
                        do {
                            try await hosted.resume(session, text: text)
                            companion.report(String(localized: "Сессия \(place) продолжается."))
                        } catch {
                            companion.report(error.localizedDescription)
                        }
                    }
                    return .said(String(localized: "Продолжаю сессию \(place)…"))
                case .hide, .calmer, .remember, .forget, .readClipboard, .look, .whatIsLeft, .remind, .cancelReminders, .repeatLast, .voice:
                    break
                }
                return .done
            }
            // Hold the talk key (SPEC-companion §5.1): registered by the companion while its setting is on.
            companion.registerTalkKey = { GlobalHotKey.registerTalk($0) }
            GlobalHotKey.talkAction = { [companion] pressed in
                if pressed { companion.startTalking() } else { companion.stopTalking() }
            }
            companion.openSettings = { [requests] in
                SettingsRoute.open(module: .companion)
                NSApp.activate()
                requests.openWindow(.settings)
            }
            notchIsland.needsSetup = { [requests] in
                NSApp.activate()
                requests.openWindow(.notchSetup)
            }
            AppDelegate.openLink = { url in
                guard let resolution = WidgetLink.resolve(url) else {
                    AppLog.error("Unknown link \(url.absoluteString)")
                    return
                }
                AppLog.info("Widget link \(url.absoluteString)")
                // A session that has ended since the widget drew it: the search lists what runs now.
                if case let .showSession(id) = resolution, sessions.sessionNow(id) == nil {
                    handle(.openWindow(id: WindowID.search.rawValue))
                } else {
                    handle(resolution)
                }
            }
        }
    }

    /// What the menu bar item shows now.
    var menuBarData: MenuBarData {
        var data = MenuBarData()
        data.showsAlert = store.report?.hasRedProject ?? false
        data.waiting = sessions.waitingCount
        data.running = ClaudeActivity(sessions: sessions, runs: runs).runningSessions
        data.background = runs.running.count
        data.queued = launcher.queued.count
        // The two numbers are the main service's: Claude, or another one for whoever has no Claude.
        let main = MainService.current(usage: usage, hub: hub, settings: settings)
        data.session = main?.firstLimit?.percent
        data.week = main?.secondLimit?.percent
        data.limitsStale = main?.isStale ?? false
        data.modelWeeks = Dictionary((usage.snapshot?.otherWindows ?? []).map { ($0.key, $0.utilization) }) { first, _ in first }
        data.sessionResetsAt = main?.firstLimit?.resetsAt
        if case let .runsOutAt(date) = main?.forecast { data.forecastRunsOut = date }
        // «Диск» hidden (`Availability.macTools`): the free space is not read for it.
        if modes.menuBar.element(.disk).enabled, !modes.isWithdrawn(element: .disk) {
            data.diskFreeBytes = monitor.snapshot?.diskFree ?? DiskSpace.freeBytes()
        }
        data.deadline = calendar.nearest().map { CalendarText.menuBar($0) }
        data.cpu = monitor.snapshot?.cpu
        data.memory = monitor.snapshot?.memoryPercent
        data.keepingAwake = keepAwake.reason != nil
        data.keepAwakeSwitchedOn = keepAwake.manualUntil != nil
        data.otherAI = MainService.others(usage: usage, hub: hub, settings: settings)
        data.modeName = modes.current?.name
        data.modeIcon = modes.current?.icon
        return data
    }

    /// Sparkle's channel and the features not released yet (`Availability`) follow «Бета-версии» wherever it changes
    /// (Settings, an import), not from a `didSet` in `AppSettings`.
    private func followBetaUpdates() {
        let beta = withObservationTracking { settings.betaUpdates } onChange: { [weak self] in
            Task { @MainActor in self?.followBetaUpdates() }
        }
        Updates.beta = beta
        Availability.Beta.shared.isOn = beta
    }
}

extension View {
    /// Every store and controller, for any window or view the app shows — nothing can be forgotten in one scene.
    func appEnvironment(_ app: AppContainer) -> some View {
        modifier(AppEnvironment(app: app))
    }
}

private struct AppEnvironment: ViewModifier {
    let app: AppContainer

    func body(content: Content) -> some View {
        content
            .environment(app.loginItem)
            .environment(app.settings)
            .environment(app.store)
            .environment(app.launcher)
            .environment(app.sessions)
            .environment(app.notchIsland)
            .environment(app.telegramApprovals)
            .environment(app.remoteMachines)
            .environment(app.telegramBot)
            .environment(app.hooks)
            .environment(app.runs)
            .environment(app.hosted)
            .environment(app.requests)
            .environment(app.usage)
            .environment(app.hub)
            .environment(app.claudeAccounts)
            .environment(app.sessionChanges)
            .environment(app.phones)
            .environment(app.links)
            .environment(app.account)
            .environment(app.claudeConfig)
            .environment(app.weeklySummary)
            .environment(app.monitor)
            .environment(app.keepAwake)
            .environment(app.quickTools)
            .environment(app.commandHotKeys)
            .environment(app.clipboard)
            .environment(app.notesStore)
            .environment(app.versionKeeper)
            .environment(app.notchIsland)
            .environment(app.layoutSwitcher)
            .environment(app.quickPrompt)
            .environment(app.notifications)
            .environment(app.modes)
            .environment(app.services)
            .environment(app.folders)
            .environment(app.engine)
            .environment(app.batches)
            .environment(app.calendar)
            .environment(app.skills)
            .environment(app.modelPrices)
            .environment(app.companion)
    }
}
