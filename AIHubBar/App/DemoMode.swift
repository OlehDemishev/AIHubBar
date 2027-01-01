import Foundation

/// The demo copy, for recording news about a release: the app filled with sample data, with nothing of the person's
/// own on screen and nothing asked from any service.
///
/// Nobody can switch it on from the app. `scripts/demo.sh` makes a copy with its own bundle id and a throwaway home
/// folder and starts it; only that copy is a demo. The installed app, with its real id, never is. In the copy the
/// stores get `DemoData` instead of their refresh loops, and nothing that reaches outside starts: no limits requests,
/// no Keychain, no Telegram, no updates, no global keys, no clipboard or keyboard watching.
///
/// What it shows changes with each release: see `DemoData.version` and docs/RELEASE.md → «Demo».
enum DemoMode {
    static let bundleID = "com.demishev.aihubbar.demo"
    static let sceneVariable = "AIHUBBAR_DEMO_SCENE"

    /// What the copy shows. `scripts/demo.sh <scene>` picks one.
    enum Scene: String, CaseIterable {
        /// Claude is the main service; Codex, Copilot and Antigravity are the others.
        case standard = "default"
        /// No Claude on this Mac: Codex leads the panel and the menu bar (0.11).
        case codexMain = "codex-main"
        /// A profile of folder projects — campaigns with a content plan — so «Календарь», «Версии» and «Сравнение»
        /// have something to show: `DemoContent`.
        case content = "content"
        /// The standard data with Lumen on the desktop in a conversation (SPEC-companion-life stage 1): `DemoCompanion`.
        case companion = "companion"
    }

    private static var isDemoCopy: Bool { Bundle.main.bundleIdentifier == bundleID }
    /// The copy's settings are its own through the bundle id; its files are only with a home folder of its own.
    private static var hasOwnHome: Bool { ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil }

    static let isActive = isDemoCopy && hasOwnHome && !TestHost.isActive
    /// The copy started by hand, without `scripts/demo.sh`: it would read and write the person's real files.
    static let isMisconfigured = isDemoCopy && !hasOwnHome && !TestHost.isActive

    static var scene: Scene {
        ProcessInfo.processInfo.environment[sceneVariable].flatMap(Scene.init(rawValue:)) ?? .standard
    }

    /// A window to open right after the start (`scripts/demo.sh --open limits`), for a recording of that window alone.
    static let windowVariable = "AIHUBBAR_DEMO_OPEN"
    static var windowToOpen: WindowID? {
        ProcessInfo.processInfo.environment[windowVariable].flatMap(WindowID.init(rawValue:))
    }

    /// A state of Settings to show for pictures (`AIHUBBAR_DEMO_STATE`), the copy only, so that a picture needs no
    /// press (a locked screen takes none): `import` — a settings file waiting for its confirmation; `remote-choose`
    /// and `remote-checks` — «Добавить компьютер» open on its first step or on its checks with sample results;
    /// `command` — a profile's last command opened, its page scrolled to the end.
    static let stateVariable = "AIHUBBAR_DEMO_STATE"
    static var shownState: String? {
        guard isActive else { return nil }
        return ProcessInfo.processInfo.environment[stateVariable]
    }

    /// The assistant as on a first launch, opened at one of its steps (`AIHUBBAR_DEMO_ASSISTANT=folder` with
    /// `AIHUBBAR_DEMO_OPEN=assistant`), for pictures of every step. The copy only.
    static let assistantVariable = "AIHUBBAR_DEMO_ASSISTANT"
    static var assistantStep: AssistantDraft.Step? {
        guard isActive else { return nil }
        return ProcessInfo.processInfo.environment[assistantVariable].flatMap(AssistantDraft.Step.init(rawValue:))
    }

    /// A profile, so the panel has its blocks and the assistant stays closed: the «Developer (GitHub)» template, or
    /// «Соцсети и маркетинг» over the sample campaigns in the scene `content`.
    @MainActor
    static func addProfile(to modes: ProfileStore) {
        guard modes.modes.isEmpty else { return }
        let templates = ProfileTemplate.loadAll()
        let content = scene == .content
        guard let template = templates.first(where: { $0.id == (content ? "social" : "developer") }) ?? templates.first else {
            AppLog.error("Demo: no profile template")
            return
        }
        modes.addFromAssistant(template.makeMode(folder: content ? DemoContent.directory : DemoData.projectsDirectory))
        // 0.14: the Skills Catalog, on the sample skills below.
        modes.setOn(.skills, true)
        if scene == .companion { modes.setOn(.companion, true) }
    }

    /// Puts the sample data into the stores. They are not started in the copy, so it stays as shown.
    @MainActor
    static func show(in app: AppContainer) {
        let data = DemoData.make(scene: scene, now: .now)
        app.usage.showDemo(snapshot: data.snapshot, history: data.history, week: data.week, days: data.days,
                           breakdowns: data.breakdowns)
        app.hub.showDemo(data.hubLimits)
        app.modelPrices.showDemo(ModelPriceList(fetchedAt: .now, models: DemoData.modelPrices))
        app.sessions.showDemo(items: data.sessions, approvals: data.approvals)
        app.runs.runs = data.runs
        // 0.16: another computer, shown without connecting to it.
        if app.settings.remoteMachines.isEmpty { app.settings.remoteMachines = [DemoData.remoteMachine] }
        app.remoteMachines.showDemo(machineID: DemoData.remoteMachine.id, projects: DemoData.remoteProjects,
                                    agents: RemoteSnapshot.Agents(claude: true, codex: true, background: true), runs: data.remoteRuns)
        if let report = data.report { app.store.showDemo(report) }
        writeFiles(data)
        // The catalog reads the sample skills the copy's home now holds; the agents' logs there are empty.
        Task { await app.skills.refresh() }
        // A log window opened at the start shows the first task, as after a click on its row.
        app.runs.selectedLogRunID = data.runs.first?.id
        if let run = data.remoteRuns.first {
            app.remoteMachines.logTarget = .init(machineID: DemoData.remoteMachine.id, runID: run.id)
        }
        if scene == .content { DemoContent.show(in: app) }
        if scene == .companion { DemoCompanion.show(in: app) }
        if shownState == "import" {
            // The copy's own profiles as a file of its own home, waiting to be imported.
            let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Sample.aihubbar")
            if (try? ProfileStore.encode(app.modes.exportBundle()).write(to: file, options: .atomic)) != nil {
                app.modes.prepareImport(from: file)
            }
        }
        // «Компаньон» switched on as at its switch, for pictures of the cost notice.
        if shownState == "companion-notice" { app.modes.switchByHand(.companion, true) }
        if let window = windowToOpen { app.requests.openWindow(window) }
        AppLog.info("Demo: scene «\(scene.rawValue)», \(data.sessions.count) sessions, \(data.runs.count) runs, \(data.hubLimits.count) other services")
    }

    /// What the app reads from files where it is shown: who is signed in to Claude, and the runs' logs.
    private static func writeFiles(_ data: DemoData) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let identity = data.claudeIdentity {
            try? identity.write(to: home.appending(path: ".claude.json"), options: .atomic)
        }
        for (path, text) in DemoData.skills {
            let file = home.appending(path: path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file, options: .atomic)
        }
        // 0.18: the session window's conversations.
        for session in data.sessions.map(\.session) {
            guard let path = session.transcriptPath else { continue }
            let file = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = DemoConversation.jsonl(session.id, agent: session.agent, from: session.startedAt ?? session.updatedAt, to: session.updatedAt)
            try? Data(text.utf8).write(to: file, options: .atomic)
        }
        try? FileManager.default.createDirectory(at: BackgroundRun.runsDirectory, withIntermediateDirectories: true)
        for run in data.runs {
            try? Data(DemoData.log(of: run).utf8).write(to: run.logURL, options: .atomic)
        }
    }
}
