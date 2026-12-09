import AppKit
import Observation
import SwiftUI

/// «Компаньон» (docs/specs/SPEC-companion.md, stage 1): Lumen, a small character in a borderless panel above ordinary
/// windows on every desktop. It never takes focus; only the character and its bubble take the mouse, everything
/// around them passes through. Its mood comes from the same stores as the panel and the island (§3); events and open
/// permission requests come as a bubble (§4). Nothing runs on a timer at rest: the idle check runs only while Lumen
/// could fall asleep, a bubble's end is one sleep, and the animation is drawn only while the window is visible (§7).
@MainActor
@Observable
final class CompanionController {
    private(set) var mood: CompanionMood = .bored
    /// The window is on screen and not covered: the animation runs only then.
    private(set) var isVisible = false
    /// The bubble opened by a click: the current event, or the sessions and the limit.
    private(set) var isOpen = false
    /// The bubble goes under the character (near the top of the screen).
    private(set) var bubbleBelow = false
    /// The character's place inside the window, from its top left.
    private(set) var characterOrigin: CGPoint = .zero
    private(set) var side: CGFloat = CompanionSize.medium.points
    /// «Разрешить» / «Отклонить» are live (the island's guard, SPEC-notch §4).
    private(set) var armed = false
    /// Being dragged: no bubble, no hover.
    private(set) var isDragging = false
    /// Set from outside only by the tests.
    var queue = NotchEventQueue()
    /// The action played over the mood now (SPEC-companion-life §3, §4); nil — only the mood.
    private(set) var action: FigureActionState?
    /// Where the pointer is from Lumen's middle, -1…1 each way: the head follows it (§4.Д).
    private(set) var look: CGPoint = .zero
    /// The walk it is on (SPEC-companion-life §4.Б): the view takes its stride from it.
    private(set) var walk: CompanionWalkState?
    /// How it holds itself where it stands (§4.В): sitting on a window, hanging under one, peeking from behind.
    private(set) var stance: CompanionStance = .standing
    /// The sign on «Ретро»'s screen while it «switches channels» (§4.З).
    private(set) var sign: FigureSignState?
    /// The Mac runs on its battery or saves energy (§12, stage 6): Lumen is drawn less often and acts and walks by
    /// itself half as often.
    private(set) var savesEnergy = false
    /// Gone into the island (§4.Г): not drawn until it jumps back out.
    private(set) var dived = false
    /// The bubble's size, measured by the view.
    private(set) var bubbleSize: CGSize = .zero
    var size: CompanionSize { settings.companion.size }
    var glows: Bool { settings.companion.glows }

    /// The bubble on screen: the current event while it lasts, or what the click opened.
    var bubbleEvent: NotchEvent? { isDragging ? nil : queue.current }
    var showsBubble: Bool { !isDragging && (isOpen || queue.current != nil || breakReminder != nil || awayOffer != nil || habitOffer != nil) }
    /// «It remembers a no» (SPEC-companion-acts §6): what it asks once about, until answered.
    private(set) var habitOffer: CompanionHabits.Offer?
    /// «Пока вас не было» and the morning (SPEC-companion-acts §5): what it offers to tell, until answered.
    private(set) var awayOffer: CompanionAway?
    /// «Напоминать о перерыве» (SPEC-companion-life §10): the reminder shows, after this many minutes of work.
    private(set) var breakReminder: Int?
    /// The bubble holds a conversation — it is spoken to, thinks or answers: the comic bubble with circles leading to it
    /// (SPEC-companion-life §9). Its other bubbles keep their plain look.
    var talksInBubble: Bool {
        showsBubble && dropped == nil && bubbleEvent == nil && breakReminder == nil && awayOffer == nil && habitOffer == nil
            && (listening || thinking || (isOpen && !remembered.isEmpty))
    }
    /// Between the character and its bubble: room for the circles in a conversation.
    var bubbleGap: CGFloat { talksInBubble ? Self.tailGap : Self.gap }
    /// A file or folder dropped on Lumen: the bubble holds its AI commands until one starts or it closes (§4).
    private(set) var dropped: URL?
    /// A file is dragged over Lumen: it leans in.
    private(set) var dropTarget = false
    /// The conversation typed in the bubble (SPEC-companion §5): kept in memory only, dropped after a silence.
    private(set) var talk: [CompanionExchange] = []
    /// A question is on its way to the model.
    private(set) var thinking = false
    /// Why the last question got no answer, in the person's words.
    private(set) var talkNote: String?
    /// The voice and the ears (SPEC-companion §5); silent until the person switches them on.
    @ObservationIgnored let voice = CompanionVoice()
    /// Piper's tool and voices on this Mac (§5.2), downloaded only from Settings.
    let piper = CompanionPiperStore()
    /// Listens for its name (SPEC-companion §5.1) while «Откликаться на имя» is on and nothing stops it.
    @ObservationIgnored let wake = CompanionWakeListener()
    /// The talk key is held or the name was heard: it takes a phrase.
    var listening: Bool { voice.isListening || wake.isAwake }
    /// What was heard so far.
    var heard: String { wake.isAwake ? wake.phrase : voice.heard }
    /// The microphone waits for the name: the small ear.
    var hearsName: Bool { wake.isOn }

    // Set by the app.
    /// Whether the module is installed.
    @ObservationIgnored var isActive: () -> Bool = { false }
    /// What the mood is made of, from the stores; idle, night, «Радуется» and «Ест» are this controller's own.
    @ObservationIgnored var readInputs: () -> CompanionInputs = { CompanionInputs() }
    /// The open permission requests, as the island has them.
    @ObservationIgnored var openRequests: () -> [NotchEvent] = { [] }
    /// The work as the summary sent with a question has it (SPEC-companion §5.2).
    @ObservationIgnored var readWork: () -> CompanionTalk.Work = { CompanionTalk.Work() }
    /// Asks the model; the app sends it through Claude Code or the Anthropic API, as the skills do. The second argument
    /// takes the model's text so far while it writes (Claude Code and the Anthropic API stream; others answer whole).
    @ObservationIgnored var askModel: @MainActor (CompanionTalk.Ask, @escaping @MainActor @Sendable (String) -> Void) async
        -> Swift.Result<CompanionTalk.Reply, CompanionTalk.Refusal> = { _, _ in
        .failure(CompanionTalk.Refusal(code: "nobody"))
    }
    /// «Отправить как задачу…»: «Быстрый запрос» with the text filled in.
    @ObservationIgnored var sendAsTask: (String) -> Void = { _ in }
    /// The projects, profiles and running tasks an action is checked against (SPEC-companion-acts §2).
    @ObservationIgnored var readKnown: () -> CompanionAction.Known = { CompanionAction.Known() }
    /// «Журнал»'s records, read off the main thread; and whether the chosen service has a search of its own (§3).
    @ObservationIgnored var readPast: @Sendable () async -> [JournalEvent] = { [] }
    @ObservationIgnored var canSearch: (CompanionTalk.Service) -> Bool = { _ in false }
    /// Whether the chosen service searches the web: Claude's, OpenAI's and Gemini's (§8, stage 2); nil — as `canSearch`.
    @ObservationIgnored var searchesWeb: ((CompanionTalk.Service) -> Bool)?
    /// Takes the one picture a question asked for (SPEC-companion-acts §7): the frontmost window, or the whole screen.
    @ObservationIgnored var takePicture: @MainActor (Bool) async -> Result<CompanionSight.Picture, CompanionSight.Problem> = { _ in .failure(.failed) }
    /// The person's Shortcuts by name (SPEC-companion-acts §7), as last read.
    @ObservationIgnored var readShortcuts: @MainActor () -> [String] = { [] }
    /// A call is on: another app has the microphone.
    @ObservationIgnored var onCall: () -> Bool = { CompanionWakeListener.otherAppUsesMicrophone() }
    /// What waits in the queues, a line a launch: the morning's summary (§5).
    @ObservationIgnored var readQueue: () -> [String] = { [] }
    /// What still runs and what waits now: «что осталось?» (§5).
    @ObservationIgnored var readLeft: () -> CompanionLeft = { CompanionLeft() }
    /// Every limit shown, by name, with how full it is: a reset while the person was away is told by name (§5).
    @ObservationIgnored var readLimits: () -> [String: Double] = { [:] }
    /// Where the moment the person was last seen at the Mac is kept between launches.
    @ObservationIgnored var seenStore: UserDefaults = .standard
    /// Where its memory is kept (§4), and Claude Code's own notes, read off the main thread.
    @ObservationIgnored var memoryDirectory = CompanionMemory.directory
    @ObservationIgnored var readNotes: @Sendable (_ question: String) async -> String? = { _ in nil }

    /// What it remembers that goes with a question; nil — «Помнить» is off.
    private func facts(for question: String) -> [CompanionMemory.Fact]? {
        settings.companion.remembers ? CompanionMemory.chosen(CompanionMemory.load(in: memoryDirectory), for: question) : nil
    }

    /// Claude Code's notes go only where they already are: to Claude Code or the Anthropic API (§4).
    private func notes(for question: String) async -> String? {
        guard settings.companion.knowsClaudeNotes, canSearch(settings.companion.service) || settings.companion.notesToOthers else { return nil }
        return await readNotes(question)
    }

    /// «Искать в интернете» for a question now.
    private var web: CompanionTalk.Web {
        guard settings.companion.searchesWeb else { return .off }
        return (searchesWeb ?? canSearch)(settings.companion.service) ? .on : .none
    }
    /// Does one of the app's actions and says how it went. What takes time (a task on another computer) answers
    /// `.said` at once and tells the rest through `report`.
    @ObservationIgnored var act: (CompanionAction) -> CompanionAction.Outcome = { _ in .done }
    /// Registers the talk key (nil: none); false when it is taken.
    @ObservationIgnored var registerTalkKey: (CompanionTalkKey?) -> Bool = { _ in true }
    /// Whether «Остров у чёлки» is on: which events get a bubble here by default (SPEC-companion §3.1).
    @ObservationIgnored var islandOn: () -> Bool = { false }
    /// The notch (or the pill) of each screen where the island shows an event now (§4.Г).
    @ObservationIgnored var islandEvents: () -> [CGRect] = { [] }
    /// AI Hub Bar's own item in the menu bar, in screen coordinates.
    @ObservationIgnored var menuBarItem: () -> CGRect? = { nil }
    /// The sessions' and background tasks' states (a task as `.running`, `.done` or `.error`), to notice what finished.
    @ObservationIgnored var workStates: () -> [String: Session.State] = { [:] }
    /// The terminals of this Mac's sessions that ask, wait and work: whose window it goes to (SPEC-companion-life §5).
    @ObservationIgnored var sessionPrograms: () -> CompanionSessionPrograms = { CompanionSessionPrograms() }
    /// The sessions and the limit in words: the tooltip and the bubble with nothing happening.
    @ObservationIgnored var summary: () -> [String] = { [] }
    /// The open bubble's first lines: up to three sessions.
    @ObservationIgnored var sessionLines: () -> [String] = { [] }
    @ObservationIgnored var perform: (NotificationAction.Resolution) -> Void = { _ in }
    @ObservationIgnored var openQuickPrompt: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}
    /// The interface scale (Settings → «Масштаб интерфейса»).
    @ObservationIgnored var scale: () -> CGFloat = { 1 }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var panel: CompanionPanel?
    @ObservationIgnored private var content: (() -> AnyView)?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var moves: UUID?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var moodTask: Task<Void, Never>?
    @ObservationIgnored private var bubbleTimer: Task<Void, Never>?
    @ObservationIgnored private var settle: Task<Void, Never>?
    /// Set from outside only by the tests.
    @ObservationIgnored var clickGuard: NotchClickGuard?
    @ObservationIgnored private var shownEventID: String?
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var lastStates: [String: Session.State]?
    @ObservationIgnored private var lastLimit: Double?
    @ObservationIgnored private var happyUntil: Date?
    @ObservationIgnored private var eatingUntil: Date?
    @ObservationIgnored private var sweatingUntil: Date?
    @ObservationIgnored private var hiddenUntil: Date?
    @ObservationIgnored private var fullScreen = false
    @ObservationIgnored private var dragOffset: CGPoint = .zero
    @ObservationIgnored private var characterFrame: CGRect = .zero
    @ObservationIgnored private var pointerOnBubble = false
    /// The drag pasteboard at the last mouse down: a new one holding files means a file drag.
    @ObservationIgnored private var dragCount = 0
    @ObservationIgnored private var fileDragging = false
    @ObservationIgnored private var talkKey: CompanionTalkKey??
    /// The conversation under way as «Журнал» ties it (`talk:` key), with «Хранить разговоры» on; a new one after a
    /// silence or «Забыть».
    @ObservationIgnored private var talkThread: String?
    @ObservationIgnored private var screenAsleep = false
    /// Set from outside only by the tests.
    @ObservationIgnored var screenLocked = false
    /// The bubble was opened by the name: it closes again if nothing follows.
    @ObservationIgnored private var openedByName = false
    /// An answer to a spoken question: once its voice ends, it listens for the next one without the name
    /// (SPEC-companion-life §8).
    @ObservationIgnored private var followUpDue = false
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var idleActionTask: Task<Void, Never>?
    /// The last pointer move seen: how fast it comes, and whether the person was away.
    @ObservationIgnored private var lastPointer: (point: CGPoint, at: Date)?
    @ObservationIgnored private var lastHighFive = Date.distantPast
    @ObservationIgnored private var breakClock = CompanionBreakClock()
    @ObservationIgnored private var walkTask: Task<Void, Never>?
    @ObservationIgnored private var wanderTask: Task<Void, Never>?
    @ObservationIgnored private var homeTask: Task<Void, Never>?
    @ObservationIgnored private var typingTask: Task<Void, Never>?
    @ObservationIgnored private var typing = CompanionTypingWatch()
    /// Where it stands away from its place — a stroll's end, the corner, the floor — and why; nil — at its place.
    @ObservationIgnored private var standing: CGRect?
    @ObservationIgnored private var awayFor: Away?
    /// The pointer's last places while it carries Lumen: how fast it lets go.
    @ObservationIgnored private var dragTrail: [(point: CGPoint, at: Date)] = []
    /// The demo walks at once and often (`showDemo`).
    @ObservationIgnored private var demoWalks = false
    /// What «Ретро»'s screen has told already (§12, stage 10), and what was done for the time of day (stage 11).
    @ObservationIgnored private var screen = CompanionScreen()
    @ObservationIgnored private var day = CompanionDay()
    /// The demo's strolls go to the far end of the floor, so each takes the elevator (§12, stage 7).
    @ObservationIgnored private var demoRide = false
    /// The demo's strolls go onto the windows' top edges, so each climbs with a tool (§12, stage 8).
    @ObservationIgnored private var demoTools = false
    /// The window its ladder or its rope is drawn in, behind its own (`CompanionPropView`).
    @ObservationIgnored private var propPanel: CompanionPropPanel?
    /// The window it holds on to — standing or sitting on its top edge, hanging under it, peeking from behind it — and
    /// how far along it: it follows the window and falls when it goes (§4.В, §6).
    @ObservationIgnored private var hold: Hold?
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var lastHop = Date.distantPast
    /// The demo's strolls all go to windows.
    @ObservationIgnored private var demoWindows = false
    /// In the demo the places come in turn: onto a window, under it, from behind it.
    @ObservationIgnored private var demoTurn = 0
    /// The demo's strolls go to the Dock's icons and under the menu bar in turn, and into the island.
    @ObservationIgnored private var demoIcons = false
    /// The icon it sits on: it steps aside when the pointer goes there (§7).
    @ObservationIgnored private var seat: CGRect?
    @ObservationIgnored private var seatTask: Task<Void, Never>?
    /// When the pointer last sent it away from the icons, and when the icons were last looked for in vain.
    @ObservationIgnored private var crowdedAt = Date.distantPast
    @ObservationIgnored private var iconLookAt = Date.distantPast
    @ObservationIgnored private var signTask: Task<Void, Never>?
    @ObservationIgnored private var diveTask: Task<Void, Never>?
    /// It has been in the island for the event that shows there now: once for each.
    @ObservationIgnored private var divedForThis = false
    @ObservationIgnored private var breakTask: Task<Void, Never>?
    @ObservationIgnored private var awayClock = CompanionAwayClock()
    /// When the event in the bubble appeared: one closed right away was not wanted.
    @ObservationIgnored private var shownEventAt: Date?
    @ObservationIgnored var habitDefaults = UserDefaults.standard
    @ObservationIgnored private var awayTask: Task<Void, Never>?
    /// A summary that came while it could not be shown, and until when it is still worth showing.
    @ObservationIgnored private var awayHeld: (away: CompanionAway, until: Date)?
    @ObservationIgnored private var awayShown: Date?
    /// The limit when the person left: a reset is told by the fall.
    @ObservationIgnored private var limitWhenLeft: Double?
    @ObservationIgnored private var limitsWhenLeft: [String: Double] = [:]
    @ObservationIgnored private var awayRestored = false
    @ObservationIgnored private var seenSaved = Date.distantPast

    /// Room for the bubble beside the character, before it is measured.
    static let bubbleRoom = CGSize(width: 320, height: 150)
    /// Between the character and its bubble.
    static let gap: CGFloat = 12
    /// The same in a conversation, with the circles in it; the window always keeps this much room.
    static let tailGap: CGFloat = 38

    init(settings: AppSettings) {
        self.settings = settings
        // OpenAI's, Gemini's, Piper's or Supertonic's voice once the person picks it (§5.2); the voice of macOS otherwise, and
        // for a local voice until it is downloaded or when it does not speak the app's language.
        voice.usesPersonalVoice = { [weak settings] in settings?.companion.personalVoice ?? false }
        voice.source = { [weak settings, piper] in
            guard let settings else { return nil }
            switch settings.companion.voiceEngine {
            case .system:
                return nil
            case .openai:
                return .openAI(voice: settings.companion.openAIVoice, baseURL: settings.aiServices.baseURL(.openai))
            case .gemini:
                return .gemini(voice: settings.companion.geminiVoice)
            case .piper, .supertonic:
                let chosen = settings.companion.voiceEngine == .piper ? CompanionPiper.voice(settings.companion.piperVoice)
                    : CompanionPiper.supertonicVoice(settings.companion.supertonicVoice)
                guard chosen.speaks(language: CompanionVoice.language), piper.isReady(chosen) else { return nil }
                return .piper(chosen, root: piper.root)
            }
        }
        // While Gemini's or OpenAI's voice is refused (no network, a used-up quota), a downloaded local voice that speaks the
        // app's language speaks for it — the chosen Piper and Supertonic voices first; else the voice of macOS.
        voice.fallback = { [weak settings, piper] in
            guard let settings else { return nil }
            let language = CompanionVoice.language
            let chosen = [CompanionPiper.voice(settings.companion.piperVoice), CompanionPiper.supertonicVoice(settings.companion.supertonicVoice)]
            guard let ready = (chosen + CompanionPiper.all).first(where: { $0.speaks(language: language) && piper.isReady($0) }) else {
                return nil
            }
            return .piper(ready, root: piper.root)
        }
    }

    func start(content: @escaping () -> AnyView) {
        self.content = content
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    self?.spaceChanged()
                    if let pid { self?.appActivated(pid) }
                }
            })
        }
        // Lumen sleeps with the screen and wakes with it; it does not listen while the screen sleeps or is locked (§5.1).
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            let asleep = name == NSWorkspace.screensDidSleepNotification
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screenAsleep = asleep
                    self?.updateVisibility()
                    self?.updateWake()
                }
            })
        }
        let distributed = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            let locked = name == "com.apple.screenIsLocked"
            observers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screenLocked = locked
                    self?.updateWake()
                    // Back at the Mac: it waves (§4.А).
                    if !locked {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard let self else { return }
                            if settings.companion.wavesBack { play(.wave) }
                            if awayTask != nil { checkAway() }
                        }
                    }
                }
            })
        }
        voice.onFallback = { [weak self] quota, until, piper in
            guard quota else { return }
            let time = until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened)
            AppLog.info("Companion: the cloud voice's quota is used up until \(time), \(piper ? "Piper" : "macOS") speaks")
            self?.talkNote = piper
                ? String(localized: "Бесплатная квота голоса закончилась — до \(time) говорю голосом Piper.")
                : String(localized: "Бесплатная квота голоса закончилась — до \(time) говорю голосом macOS.")
        }
        wake.onWake = { [weak self] in self?.heardName() }
        wake.onPhrase = { [weak self] phrase in self?.ask(phrase, byVoice: true) }
        wake.onStop = { [weak self] in
            self?.noteInterrupted()
            self?.voice.stopSpeaking()
            self?.close()
        }
        wake.onGiveUp = { [weak self] in self?.gaveUp() }
        observe()
        askPermissionsIfNeeded()
    }

    // MARK: - Mood (SPEC-companion §3)

    /// Re-runs when the module, its settings or the stores change.
    private func observe() {
        let (inputs, requests, states) = withObservationTracking {
            _ = isActive()
            _ = settings.companion
            _ = scale()
            _ = islandOn()
            _ = voice.isListening
            _ = voice.isSpeaking
            _ = wake.isAwake
            _ = sessionPrograms()
            _ = islandEvents()
            return (readInputs(), openRequests(), workStates())
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        // What just finished or reset first, so the mood goes straight to «Радуется» or «Ест».
        noticeFinished(states)
        noticeReset(inputs.limitPercent)
        registerKey()
        updateWake()
        followUpIfDue()
        layout()
        let programs = sessionPrograms()
        guard panel != nil else { return }
        updateIsland(islandEvents())
        updateErrand(programs)
        answered.formIntersection(requests.map(\.id))
        // A request still makes Lumen call when its bubble is left out; only the bubble goes.
        let shown = shows(.request) ? requests.filter { !answered.contains($0.id) } : []
        let changed = queue.syncRequests(shown)
        if changed, isOpen { resetGuard() }
        refreshMood(inputs)
        showNext()
    }

    /// A session that went from working to done, or a background task that finished: Lumen is glad for a moment.
    private func noticeFinished(_ states: [String: Session.State]) {
        defer { lastStates = states }
        guard let lastStates else { return }
        let finished = lastStates.contains { id, before in
            [.running, .waiting].contains(before) && states[id] == .done
        }
        if finished { happyUntil = .now.addingTimeInterval(CompanionMood.happyFor) }
    }

    /// The limit was nearly full and is low again: it reset, and Lumen eats.
    private func noticeReset(_ percent: Double?) {
        defer { lastLimit = percent }
        guard let before = lastLimit, let now = percent, before >= CompanionMood.ateFrom, now < CompanionMood.ateBelow else { return }
        eatingUntil = .now.addingTimeInterval(CompanionMood.eatingFor)
    }

    private func refreshMood(_ base: CompanionInputs? = nil) {
        var inputs = base ?? readInputs()
        let now = Date.now
        inputs.idle = Self.idleSeconds()
        inputs.isNight = settings.companion.isNight(hour: Calendar.current.component(.hour, from: now))
        inputs.happyUntil = happyUntil
        inputs.eatingUntil = eatingUntil
        // «Потеет» starts when its cause appears and passes by itself.
        if !inputs.isHot {
            sweatingUntil = nil
        } else if sweatingUntil == nil {
            sweatingUntil = now.addingTimeInterval(CompanionMood.sweatingFor)
        }
        inputs.sweatingUntil = sweatingUntil
        inputs.listening = voice.isListening || wake.isAwake
        inputs.speaking = voice.isSpeaking
        inputs.thinking = thinking
        updateWake(isNight: inputs.isNight)
        let new = CompanionMood.resolve(inputs, now: now)
        if new != mood {
            AppLog.info("Companion: \(mood.rawValue) → \(new.rawValue) (requests \(inputs.requests), waiting \(inputs.waiting), stuck \(inputs.stuck), running \(inputs.running), context \(inputs.fullestContext.map { "\(Int($0 * 100)) %" } ?? "—"), resources low \(inputs.resourcesLow), limit \(inputs.limitPercent.map { "\(Int($0)) %" } ?? "—"))")
            let old = mood
            mood = new
            if fullScreen { layout() }
            moodChanged(from: old, to: new)
        }
        // «Ретро»'s screen (§12, stage 10): one more request, a context or a task past its next mark.
        if let text = screen.due(inputs) { show(sign: text) }
        // «Радуется», «Ест» and «Потеет» end by themselves: one sleep until then.
        moodTask?.cancel()
        if let end = [happyUntil, eatingUntil, sweatingUntil].compactMap({ $0 }).filter({ $0 > now }).min() {
            moodTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 0.05))
                guard !Task.isCancelled else { return }
                self?.refreshMood()
            }
        }
        // The idle check runs only while nothing could keep Lumen awake.
        if inputs.mayFallAsleep, panel != nil {
            if idleTask == nil {
                idleTask = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(60))
                        guard !Task.isCancelled else { return }
                        self?.refreshMood()
                    }
                }
            }
        } else {
            idleTask?.cancel()
            idleTask = nil
        }
    }

    /// Seconds since the last keyboard or mouse input anywhere (no permission needed).
    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// The name it answers to: «Люмен» or the person's own (SPEC-companion §5.1).
    var name: String { settings.companion.displayName }

    /// The mood and the summary in one line: the tooltip and VoiceOver.
    var accessibilityText: String {
        (["\(name): \(mood.title)"] + sessionLines() + summary()).joined(separator: " · ")
    }

    // MARK: - Window (SPEC-companion §2)

    private var screens: [CompanionPlacement.Screen] {
        NSScreen.screens.map { .init(name: $0.localizedName, visible: $0.visibleFrame) }
    }

    private var shouldShow: Bool {
        guard isActive(), !settings.companion.hidden else { return false }
        if let hiddenUntil, hiddenUntil > .now { return false }
        return !fullScreen || mood.isUrgent || mood.isTalk
    }

    func layout() {
        guard shouldShow, let content else {
            tearDown()
            return
        }
        let side = (settings.companion.size.points * scale()).rounded()
        if side != self.side { self.side = side }
        if panel == nil {
            let panel = CompanionPanel()
            let host = CompanionHostingView(rootView: content())
            host.sizingOptions = []
            host.onDragOver = { [weak self] point in self?.dragOver(point) ?? false }
            host.onDrop = { [weak self] urls in self?.drop(urls) ?? false }
            host.onDropText = { [weak self] text in
                guard let self, settings.companion.fileDrop else { return false }
                dropTarget = false
                fileDragging = false
                return readAloud(text, from: "a dropped text")
            }
            panel.contentView = host
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            })
            self.panel = panel
            AppLog.info("Companion shown")
            updateEnergy()
            watchPointer()
        }
        // «Нет», or its spot is off the screens now: back at its place without a walk.
        // (Where it was put by hand it stays, whatever «Гуляет по экрану» says.)
        if let spot = standing, (settings.companion.wander == .off && awayFor != .put) || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(spot) }) {
            stopWalking()
        }
        if !isDragging, walk == nil, let frame = standing ?? homeFrame {
            place(character: CGRect(origin: frame.origin, size: CGSize(width: side, height: side)))
        }
        panel?.orderFrontRegardless()
        updateVisibility()
        updateBreakClock()
        updateAwayClock()
        scheduleReminders()
        updateIdleActions()
        updateWander()
        refreshMood()
    }

    /// Puts the window around the character's frame (screen coordinates).
    private func place(character frame: CGRect) {
        guard let panel else { return }
        characterFrame = frame
        let visible = NSScreen.screens.first { $0.visibleFrame.intersects(frame) }?.visibleFrame ?? frame
        let room = CGSize(width: max(bubbleSize.width, Self.bubbleRoom.width), height: max(bubbleSize.height, Self.bubbleRoom.height) + Self.tailGap)
        let window = CompanionPlacement.window(around: frame, visible: visible, bubble: room, margin: (side * LumenDrawing.haloRoom).rounded(.up))
        if window.character != characterOrigin { characterOrigin = window.character }
        if window.bubbleBelow != bubbleBelow { bubbleBelow = window.bubbleBelow }
        if panel.frame != window.frame { panel.setFrame(window.frame, display: true) }
        updateMouse(at: NSEvent.mouseLocation)
    }

    private func tearDown() {
        guard let panel else { return }
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let moves { PointerMoves.shared.stop(moves) }
        moves = nil
        idleTask?.cancel()
        idleTask = nil
        moodTask?.cancel()
        bubbleTimer?.cancel()
        panel.orderOut(nil)
        self.panel = nil
        stopWalking()
        updateBreakClock()
        updateAwayClock()
        scheduleReminders()
        updateIdleActions()
        updateWander()
        isOpen = false
        isVisible = false
        AppLog.info("Companion hidden")
    }

    private func spaceChanged() {
        checkFullScreen()
        settle?.cancel()
        settle = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.checkFullScreen()
        }
    }

    /// Over a full-screen app on its screen Lumen steps aside, except for a request or a wait (SPEC-companion §2).
    private func checkFullScreen() {
        guard isActive(), !settings.companion.hidden else { return }
        let screen = NSScreen.screens.first { $0.visibleFrame.intersects(characterFrame) } ?? NSScreen.main
        let now = screen.map { FullScreenDetector.isFullScreen(screen: $0.frame, notchHeight: $0.safeAreaInsets.top) } ?? false
        guard now != fullScreen else { return }
        fullScreen = now
        layout()
    }

    private func updateVisibility() {
        let visible = panel.map { $0.occlusionState.contains(.visible) } ?? false
        if visible != isVisible { isVisible = visible }
    }

    // MARK: - Mouse

    private func watchPointer() {
        // Clicks and drags anywhere come from the window server; the pointer's moves are asked for (`PointerMoves`):
        // every move of the mouse sent to the app cost 5 % of a core.
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.pointer(event.type, outside: true) }
        }) { monitors.append(global) }
        moves = PointerMoves.shared.watch(near: { [weak self] point in self?.isNear(point) ?? false },
                                          moved: { [weak self] in self?.pointer(.mouseMoved, outside: true) })
        if let local = NSEvent.addLocalMonitorForEvents(matching: events.union([.mouseMoved, .keyDown]), handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .keyDown, event.keyCode == 53 { self?.close() } else { self?.pointer(event.type, outside: false) }
            }
            return event
        }) { monitors.append(local) }
    }

    /// Close enough to Lumen or its bubble for the next move to matter at once: a click on it, a rush at it.
    private func isNear(_ point: CGPoint) -> Bool {
        if isDragging || characterFrame.insetBy(dx: -Self.nearby, dy: -Self.nearby).contains(point) { return true }
        return bubbleFrame?.insetBy(dx: -Self.nearby, dy: -Self.nearby).contains(point) ?? false
    }

    private static let nearby: CGFloat = 160

    /// Where the window takes the mouse: the character, and the bubble while it shows.
    private func interactive(_ point: CGPoint) -> Bool {
        if characterFrame.contains(point) { return true }
        return bubbleFrame?.contains(point) ?? false
    }

    private var bubbleFrame: CGRect? {
        guard showsBubble, let panel, bubbleSize != .zero else { return nil }
        let window = panel.frame
        let x = window.minX + max(min(characterOrigin.x + side / 2 - bubbleSize.width / 2, window.width - bubbleSize.width), 0)
        let y = bubbleBelow ? characterFrame.minY - bubbleGap - bubbleSize.height : characterFrame.maxY + bubbleGap
        return CGRect(x: x, y: y, width: bubbleSize.width, height: bubbleSize.height)
    }

    private func updateMouse(at location: CGPoint) {
        guard let panel else { return }
        // A file dragged from another app reaches the window only while it takes the mouse.
        let ignores = !isDragging && !interactive(location) && !(fileDragging && characterFrame.insetBy(dx: -12, dy: -12).contains(location))
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    private func pointer(_ type: NSEvent.EventType, outside: Bool) {
        guard panel != nil else { return }
        let location = NSEvent.mouseLocation
        trackFileDrag(type)
        clickGuard?.pointer(at: location)
        updateArmed()
        updateMouse(at: location)
        // A click elsewhere closes what the click opened; an event's bubble keeps its own time.
        if type == .leftMouseDown, isOpen, outside || !interactive(location) { close() }
        if type == .mouseMoved { pointerMoved(to: location) }
        let onBubble = bubbleFrame?.contains(location) ?? false
        if onBubble != pointerOnBubble {
            pointerOnBubble = onBubble
            showNext()
        }
    }

    // MARK: - A dropped file (SPEC-companion §4, as the island's SPEC-notch §9)

    private func trackFileDrag(_ type: NSEvent.EventType) {
        guard type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp else { return }
        let board = NSPasteboard(name: .drag)
        switch type {
        case .leftMouseDown:
            dragCount = board.changeCount
            fileDragging = false
        case .leftMouseDragged:
            fileDragging = settings.companion.fileDrop && board.changeCount != dragCount
                && board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        case .leftMouseUp:
            fileDragging = false
            if dropTarget { dropTarget = false }
        default: break
        }
    }

    /// A drag over the window (`point` in screen coordinates, nil when it left): whether it is over Lumen.
    func dragOver(_ point: CGPoint?) -> Bool {
        let inside = settings.companion.fileDrop && point.map { characterFrame.insetBy(dx: -12, dy: -12).contains($0) } == true
        if inside != dropTarget { dropTarget = inside }
        return inside
    }

    /// A file or folder let go over Lumen: the bubble opens with the profile's AI commands for it.
    func drop(_ urls: [URL]) -> Bool {
        guard settings.companion.fileDrop, let url = urls.first(where: \.isFileURL) else { return false }
        AppLog.info("Companion: «\(url.lastPathComponent)» dropped\(urls.count > 1 ? " (first of \(urls.count))" : "")")
        dropTarget = false
        fileDragging = false
        dropped = url
        play(.digest, interrupting: true)
        isOpen = true
        // «Своя задача» is typed: the panel takes the keyboard without bringing the app forward.
        panel?.takesKeys = true
        panel?.makeKey()
        updateMouse(at: NSEvent.mouseLocation)
        return true
    }

    /// A command was started on the dropped file: the bubble says so for a moment.
    func started(_ title: String, file: String) {
        close()
        queue.push(NotchEvent(id: "started-\(UUID().uuidString)", kind: .commands, title: String(localized: "Запущено: \(title)"),
                              body: file, target: .none, arrived: .now))
        showNext()
    }

    // MARK: - Conversation (SPEC-companion §5.2)

    /// The exchanges still remembered: the last ten, none after ten minutes of silence.
    var remembered: [CompanionExchange] { CompanionTalk.remembered(talk, now: .now) }

    /// The question being answered now, and the answer's words as far as the model has written them.
    private(set) var asking: String?
    private(set) var partial = ""
    /// What of the answer being written has been said aloud.
    @ObservationIgnored private var said = ""
    @ObservationIgnored private var round = 0

    /// An action that waits for the person's «Да» (SPEC-companion-acts §2): the bubble shows «Да» and «Нет», a spoken
    /// answer is listened for.
    private(set) var pending: CompanionAction?
    @ObservationIgnored private var pendingByVoice = false
    /// A «Да» said or typed this long after the question no longer answers it (the button still does).
    @ObservationIgnored private var pendingAt = Date.distantPast
    static let pendingFor: TimeInterval = 120
    static var buttonOnly: String { String(localized: "Подтвердите кнопкой «Да»: такой текст я не прочту вслух целиком.") }

    /// Return in an empty field: a yes while the question is fresh.
    func confirmTyped() {
        guard pending != nil else { return }
        guard Date.now.timeIntervalSince(pendingAt) <= Self.pendingFor else { return dropPending("too old") }
        confirm()
    }

    /// A question, typed or spoken: asked with the summary of the work and the conversation so far. A task in the
    /// answer waits for its button; an action the answer names is checked and done — at once when it changes nothing
    /// outside the companion, after a «Да» otherwise.
    func ask(_ question: String, byVoice: Bool = false, detailed: Bool = false, look again: Bool? = nil) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        openedByName = false
        if habitOffer != nil, !question.isEmpty {
            switch CompanionAction.verdict(question) {
            case .yes: return answerHabit(yes: true)
            case .no: return answerHabit(yes: false)
            case .other: habitOffer = nil
            }
        }
        // A long text for a paid voice waits for a yes too.
        if readingAsk != nil, !question.isEmpty {
            switch CompanionAction.verdict(question) {
            case .yes: return agreeToRead()
            case .no: return declineToRead()
            case .other: declineToRead()
            }
        }
        // «Пока вас не было» waits for a yes: told on one, dropped on anything else.
        if awayOffer != nil, !question.isEmpty {
            switch CompanionAction.verdict(question) {
            case .yes: return tellAway(byVoice: byVoice, said: question)
            case .no: return skipAway()
            case .other: skipAway()
            }
        }
        if pending != nil, !question.isEmpty, Date.now.timeIntervalSince(pendingAt) > Self.pendingFor { dropPending("too old") }
        if let waiting = pending, !question.isEmpty {
            switch CompanionAction.verdict(question) {
            // What a spoken «Да?» couldn't say in full is not taken by voice either.
            case .yes where byVoice && waiting.needsButton:
                talkNote = Self.buttonOnly
                if pendingByVoice { voice.speak(Self.buttonOnly, rate: settings.companion.voiceRate) }
                return
            case .yes: return confirm(byVoice: byVoice, said: question)
            case .no: return decline(aloud: byVoice, said: question)
            // Spoken, anything but a yes is a no; typed, it is the next question and the action is dropped.
            case .other where byVoice: return decline(aloud: true, said: question)
            case .other: dropPending("another question")
            }
        }
        guard !question.isEmpty, !thinking else { return }
        reading = false
        followUpDue = false
        talk = remembered
        if talk.isEmpty { talkThread = nil }
        talkNote = nil
        thinking = true
        asking = question
        partial = ""
        said = ""
        round += 1
        let round = round
        refreshMood()
        let work = settings.companion.tellsAboutWork ? CompanionTalk.summary(readWork(), now: .now) : nil
        let companion = settings.companion
        // «Подробнее» only tells more: it never repeats an action.
        var known = detailed ? nil : companion.acts != .off ? readKnown()
            // «Действия» «Нет» with «Смотреть на экран, когда прошу» on: a look is still asked for, nothing else.
            : companion.seesScreen ? CompanionAction.Known(onlyLook: true) : nil
        let facts = facts(for: question)
        known?.reminders = reminders.count
        if known?.onlyLook == false {
            known?.facts = facts?.map { .init(id: $0.id, name: $0.text) }
            known?.shortcuts = settings.companion.runsShortcuts ? readShortcuts() : nil
        }
        let history = talk
        let web = web
        // The help's pages that match the question's words (§3).
        let pages = CompanionFinds.help(for: question)
        AppLog.info("Companion asked \(byVoice ? "by voice" : "in text") (\(question.count) characters, summary \(work == nil ? "off" : "on"), actions \(known == nil ? "off" : known?.onlyLook == true ? "a look only" : "on"), help pages \(pages.count), web \(web))")
        // A spoken question is answered aloud; a typed one only with «Отвечать голосом».
        let aloud = byVoice || settings.companion.speaksAnswers
        Task { @MainActor [weak self] in
            guard let self else { return }
            // What was done in the last days goes with the summary, under the same switch.
            let past = work == nil && !companion.keepsTalks ? nil
                : CompanionFinds.past(await readPast(), now: .now, detailed: detailed, work: work != nil, talks: companion.keepsTalks,
                                      except: talkThread.map(ActionJournal.talkKey))
            let prompt = CompanionTalk.prompt(question: question, history: history, work: work, name: companion.displayName,
                                              language: SkillReviewer.languageName, nonce: SkillReview.nonce(),
                                              character: companion.character, detailed: detailed, acts: known,
                                              help: pages.isEmpty ? nil : CompanionFinds.helpText(pages), past: past, web: web,
                                              facts: facts.flatMap { $0.isEmpty ? nil : CompanionMemory.text($0) }, notes: await notes(for: question),
                                              time: Date.now.formatted(.dateTime.weekday(.wide).hour().minute()))
            let request = CompanionTalk.Ask(prompt: prompt, service: companion.service, model: detailed ? companion.model.bigger : companion.model)
            let streamed: @MainActor @Sendable (String) -> Void = { [weak self] text in
                guard let self, self.round == round, thinking else { return }
                written(text, aloud: aloud)
            }
            // «Подробнее» on an answer with a picture goes straight to the picture: the person asked to look a moment ago.
            var wanted = again
            var result = again == nil ? await askModel(request, streamed) : .failure(CompanionTalk.Refusal(code: "nobody"))
            // «Посмотри на экран»: the one action that is a second question — the same one, with a picture (§7).
            var known = known
            var sightNote: String?
            var looked: Bool?
            if let known_ = known, case .success(let reply) = result, !reply.searched, let named = CompanionTalk.named(reply.text),
               case .success(.look(let whole))? = CompanionAction.resolve(kind: named.kind, target: named.target, task: nil, known: known_, said: question) {
                wanted = whole
            }
            if let whole = wanted {
                known = nil
                switch await picture(whole: whole) {
                case .success(let picture):
                    looked = whole
                    partial = CompanionSight.looking(at: picture.app)
                    gaze(at: picture.area)
                    // No actions and no search with a picture: what it shows is data and starts nothing.
                    let seen = CompanionTalk.prompt(question: question, history: history, work: work, name: companion.displayName,
                                                    language: SkillReviewer.languageName, nonce: SkillReview.nonce(),
                                                    character: companion.character, detailed: detailed, web: .none, picture: picture)
                    result = await askModel(CompanionTalk.Ask(prompt: seen, service: companion.service, model: request.model)) { [weak self] text in
                        guard let self, self.round == round, thinking else { return }
                        written(text, aloud: aloud)
                    }
                    if case .success = result {
                        AppLog.action("Companion looked at \(picture.app.map { "the window of \($0)" } ?? "the whole screen") for a question",
                                      says: picture.app.map { String(localized: "\(companion.displayName) посмотрел на окно «\($0)»") }
                                          ?? String(localized: "\(companion.displayName) посмотрел на весь экран"))
                    }
                case .failure(let problem) where again != nil:
                    // No picture this time: told in more detail from the words alone, as any other answer.
                    AppLog.info("Companion did not look at the screen again: \(problem.logName)")
                    result = await askModel(request, streamed)
                case .failure(let problem):
                    sightNote = problem.note
                    AppLog.info("Companion did not look at the screen: \(problem.logName)")
                }
            }
            thinking = false
            asking = nil
            partial = ""
            if gazing {
                gazing = false
                look = .zero
            }
            switch result {
            case .success(let reply):
                var (answer, task) = CompanionTalk.parse(reply.text)
                // No picture was taken: the reason is the answer, and a guess about the screen is not.
                if let sightNote { (answer, task) = (sightNote, nil) }
                // The action the answer names, checked against what there is; only this turn's own phrase can bring one.
                var note: String?
                var told = false
                if let known, let named = CompanionTalk.named(reply.text),
                   // After a search the phrase alone does not make a fact kept at once: a page may have put it there.
                   let resolved = CompanionAction.resolve(kind: named.kind, target: named.target, task: task,
                                                          computer: named.computer, known: known, said: reply.searched ? "" : question) {
                    task = nil
                    switch resolved {
                    case .success(let action) where screenLocked:
                        AppLog.info("Companion: no action with the screen locked (\(action.logName))")
                    case .success(let action) where reply.searched && action.readsPrivate:
                        AppLog.info("Companion: no \(action.logName) after a web search")
                    case .success(let action) where action.needsYes
                        && !(isFree(action) && CompanionAction.freeFromPhrase(target: named.target, said: question, searched: reply.searched)):
                        pending = action
                        pendingAt = .now
                        pendingByVoice = byVoice
                        note = action.question
                        if byVoice, action.needsButton { note = action.question + "\n" + Self.buttonOnly }
                        AppLog.info("Companion asks before it acts: \(action.logName)")
                    case .success(let action):
                        note = perform(action, byVoice: byVoice)
                        // Read out of the app's state: the model's own words do not stand beside it.
                        if action == .whatIsLeft || action == .repeatLast, let note { (answer, told) = (note, true) }
                    case .failure(let problem):
                        note = problem.note
                        AppLog.info("Companion: an action not taken (\(named.kind): \(problem))")
                    }
                }
                if let note, !told { answer = answer.isEmpty ? note : answer + "\n" + note }
                // Where a searched answer comes from, and once — what a search sends out: shown, not read aloud.
                var shown = answer
                if reply.searched {
                    let sites = reply.sources ?? CompanionFinds.sources(reply.text)
                    if !sites.isEmpty { shown += "\n" + String(localized: "Источники: \(sites.joined(separator: ", "))") }
                    if !settings.companion.saidAboutWeb {
                        settings.companion.saidAboutWeb = true
                        shown += "\n" + String(localized: "Я искал в интернете: поисковый запрос ушёл в сервис AI, который отвечает. Выключить — «Искать в интернете» в настройках компаньона.")
                    }
                    AppLog.info("Companion's answer used the web search (\(sites.count) sources named)")
                }
                talk.append(CompanionExchange(question: question, answer: shown, task: task, report: told, looked: looked, at: .now))
                talk = Array(talk.suffix(CompanionTalk.memory))
                keep(question, shown)
                if aloud {
                    // What the stream has not said yet; all of it when nothing was streamed.
                    let full = CompanionSpeech.spoken(answer)
                    if said.isEmpty {
                        voice.speak(full, rate: settings.companion.voiceRate)
                    } else if let rest = CompanionStream.toSay(full, after: said) {
                        voice.speak(rest, interrupting: false, rate: settings.companion.voiceRate)
                    }
                }
                // A spoken conversation goes on: the next question needs no name (SPEC-companion-life §8).
                // A «Да?» asked aloud is always listened for.
                followUpDue = byVoice && (settings.companion.followsUp || pending != nil)
            case .failure(let refusal):
                let note = CompanionTalk.failure(refusal.code)
                talkNote = note
                AppLog.info("Companion got no answer: \(refusal.code)")
                if aloud { voice.speak(note, rate: settings.companion.voiceRate) }
            }
            refreshMood()
            // The answer shows even if the bubble was closed meanwhile.
            if !isOpen { toggle() }
            followUpIfDue()
        }
    }

    /// «Без вопроса»: the kind is set so, or — for a shortcut — that very shortcut is.
    private func isFree(_ action: CompanionAction) -> Bool {
        if case .runShortcut(let name) = action { return settings.companion.freeShortcuts.contains(name) }
        return settings.companion.freeActs.contains(action.kind)
    }

    /// The picture for a question, or why there is none: off, locked, a call, a service that takes none — then
    /// the window's own reasons (`CompanionEye`).
    private func picture(whole: Bool) async -> Result<CompanionSight.Picture, CompanionSight.Problem> {
        guard settings.companion.seesScreen else { return .failure(.off) }
        guard !screenLocked, !screenAsleep else { return .failure(.locked) }
        guard !onCall() else { return .failure(.call) }
        guard canSearch(settings.companion.service) else { return .failure(.noPictures) }
        return await takePicture(whole)
    }

    /// The head turned to what the picture shows (SPEC-companion-acts §7), as it turns to the pointer.
    @ObservationIgnored private var gazing = false

    private func gaze(at area: CGRect?) {
        guard isVisible, let area, let height = NSScreen.screens.first?.frame.height else { return }
        gazing = true
        look = CompanionSight.gaze(from: CGPoint(x: characterFrame.midX, y: characterFrame.midY), to: area, screenHeight: height)
    }

    /// «Да»: the waiting action is done. By the bubble's button, a typed or a spoken yes.
    func confirm(byVoice: Bool = false, said: String? = nil) {
        guard let action = pending else { return }
        pending = nil
        guard !screenLocked else { return }
        let note = perform(action, byVoice: byVoice) ?? String(localized: "Готово.")
        settled(said ?? String(localized: "Да"), note, aloud: byVoice || pendingByVoice)
    }

    /// «Нет», or anything but a yes when spoken: the waiting action is not done.
    func decline(aloud: Bool = false, said: String? = nil) {
        guard let action = pending else { return }
        pending = nil
        AppLog.action("Companion did not act, declined: \(action.logName)",
                      says: String(localized: "\(settings.companion.displayName), команда отменена: \(action.journalName)"))
        settled(said ?? String(localized: "Нет"), String(localized: "Хорошо, не делаю."), aloud: aloud)
    }

    /// The bubble closed or another question came: the waiting action goes without a word.
    private func dropPending(_ why: String) {
        guard let action = pending else { return }
        pending = nil
        AppLog.info("Companion did not act, \(why): \(action.logName)")
    }

    /// «Хранить разговоры»: the exchange goes to «Журнал», tied to the conversation under way.
    private func keep(_ question: String, _ answer: String) {
        guard settings.companion.keepsTalks else { return }
        let thread = talkThread ?? UUID().uuidString.lowercased()
        talkThread = thread
        Self.keep(question, answer, thread: thread)
    }

    /// One kept exchange: keys taken out, the question and the answer cut to what «Журнал» holds of a talk.
    static func keep(_ question: String, _ answer: String, thread: String?, in directory: URL? = nil) {
        ActionJournal.record(.companionTalk, keys: thread.map { [ActionJournal.talkKey($0)] } ?? [],
                             title: CompanionTalk.scrubbed(question), detail: CompanionTalk.scrubbed(answer),
                             titleLimit: CompanionFinds.talkQuestion, detailLimit: CompanionFinds.talkAnswer, in: directory)
    }

    /// The person's yes or no and what came of it, as one more exchange of the conversation.
    private func settled(_ said: String, _ note: String, aloud: Bool, report: Bool = false) {
        talk = remembered
        talk.append(CompanionExchange(question: said, answer: note, report: report, at: .now))
        talk = Array(talk.suffix(CompanionTalk.memory))
        if aloud { voice.speak(note, rate: settings.companion.voiceRate) }
        followUpDue = aloud && pendingByVoice && settings.companion.followsUp
        pendingByVoice = false
        refreshMood()
        if !isOpen { toggle() }
        followUpIfDue()
    }

    /// Does the action — its own, or the app's — and writes it in «Журнал». What to say of it: the app's own words,
    /// what went wrong, or «Готово.» for what was asked about first (an action done at once has the answer's words).
    private func perform(_ action: CompanionAction, byVoice: Bool) -> String? {
        let outcome: CompanionAction.Outcome
        switch action {
        case .hide:
            hideForAnHour()
            outcome = .done
        case .calmer:
            settings.companion.wander = .calm
            outcome = .done
        case .readClipboard:
            // Keys and tokens copied a moment ago are not read out, nor sent to a cloud voice.
            if let copied = NSPasteboard.general.string(forType: .string), case let text = CompanionTalk.scrubbed(copied),
               !CompanionReading.pieces(text).isEmpty {
                // After its own few words, if they are spoken.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(0.4))
                    self?.readAloud(text, from: "the clipboard", after: true)
                }
                outcome = .done
            } else {
                outcome = .failed(String(localized: "В буфере обмена нет текста."))
            }
        case .whatIsLeft:
            // The app's own state in the app's own words; no model.
            var left = readLeft()
            left.queued = readQueue()
            left.reminders = reminders.map { CompanionReminders.line($0, now: .now) }
            outcome = .said(left.story)
        case .remind(let minutes, let text):
            if let added = CompanionReminders.adding(text, inMinutes: minutes, to: reminders, now: .now) {
                reminders = added.list
                CompanionReminders.save(reminders, to: seenStore)
                scheduleReminders()
                outcome = .said(CompanionReminders.set(added.added, now: .now))
            } else {
                outcome = .failed(String(localized: "Напоминаний уже слишком много — больше не держу."))
            }
        case .cancelReminders:
            reminders = []
            CompanionReminders.save(reminders, to: seenStore)
            scheduleReminders()
            outcome = .said(String(localized: "Напоминаний больше нет."))
        case .repeatLast:
            // The answer before this one, in its own words; nothing new is asked of the model.
            outcome = remembered.last.map { .said($0.answer) } ?? .failed(String(localized: "Пока нечего повторять."))
        case .voice(let faster):
            let rate = settings.companion.voiceRate
            let next = min(max(rate + (faster ? 0.2 : -0.2), 0.6), 1.6)
            if abs(next - rate) < 0.01 {
                outcome = .failed(faster ? String(localized: "Быстрее уже не могу.") : String(localized: "Медленнее уже не могу."))
            } else {
                settings.companion.voiceRate = (next * 10).rounded() / 10
                outcome = .said(faster ? String(localized: "Говорю быстрее.") : String(localized: "Говорю медленнее."))
            }
        case .remember(let text, _):
            outcome = CompanionMemory.add(text, in: memoryDirectory) == nil
                ? .failed(String(localized: "Не получилось запомнить.")) : .said(String(localized: "Запомнил: «\(text)»."))
        case .forget(let id, let text):
            outcome = CompanionMemory.remove(id, in: memoryDirectory)
                ? .said(String(localized: "Забыл: «\(text)».")) : .failed(CompanionAction.Problem.noFact.note ?? "")
        default:
            outcome = act(action)
        }
        if case .failed(let problem) = outcome {
            AppLog.info("Companion could not act (\(action.logName)): \(problem)")
            return problem
        }
        reportsAloud = byVoice
        let name = settings.companion.displayName
        AppLog.action("Companion acted \(byVoice ? "by voice" : "in the bubble"): \(action.logName)",
                      says: byVoice ? String(localized: "\(name), команда голосом: \(action.journalName)")
                          : String(localized: "\(name), команда в пузыре: \(action.journalName)"))
        if case .said(let words) = outcome { return words }
        return action.needsYes ? String(localized: "Готово.") : nil
    }

    @ObservationIgnored private var reportsAloud = false

    /// An action that took time came back with a question of its own (another computer asks whether to continue a
    /// copy of an open session): its words, and the next action waiting for the person's «Да» — never taken for them.
    func propose(_ action: CompanionAction, saying note: String) {
        report(note)
        guard pending == nil, !screenLocked, action.needsYes else { return }
        pending = action
        pendingByVoice = reportsAloud
        AppLog.info("Companion asks before it acts: \(action.logName)")
    }

    // MARK: - Reminders (SPEC-companion-acts §2)

    /// Its reminders that wait, in the order they come due; kept between launches.
    private(set) var reminders: [CompanionReminder] = []
    @ObservationIgnored private var reminderTask: Task<Void, Never>?
    @ObservationIgnored private var remindersLoaded = false

    /// Sleeps until the nearest reminder; one that comes due with nobody at the Mac is tried again each minute.
    func scheduleReminders() {
        if !remindersLoaded {
            remindersLoaded = true
            reminders = CompanionReminders.load(from: seenStore)
        }
        reminderTask?.cancel()
        reminderTask = nil
        guard let next = reminders.first, panel != nil else { return }
        let wait = max(next.at.timeIntervalSinceNow, 0) + 0.5
        reminderTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            reminderTask = nil
            if !remindDue() {
                // Hidden, locked, asleep or a call: it waits and is said when the person can see it.
                reminderTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    self?.scheduleReminders()
                }
            } else {
                scheduleReminders()
            }
        }
    }

    /// «Убрать» in Settings: one reminder dropped by the person's own hand.
    func removeReminder(_ id: String) {
        reminders.removeAll { $0.id == id }
        CompanionReminders.save(reminders, to: seenStore)
        scheduleReminders()
    }

    /// Says the reminders whose time has come; false when it cannot be seen now, so they stay.
    @discardableResult
    func remindDue(now: Date = .now) -> Bool {
        let (due, rest) = CompanionReminders.split(reminders, now: now)
        guard !due.isEmpty else { return true }
        guard panel != nil, isActive(), !settings.companion.hidden, hiddenUntil == nil, !screenLocked, !screenAsleep, !thinking else { return false }
        reminders = rest
        CompanionReminders.save(reminders, to: seenStore)
        AppLog.info("Companion reminds (\(due.count))")
        report(due.map { CompanionReminders.said($0) }.joined(separator: "\n"))
        return true
    }

    /// How an action that took time ended (a task on another computer): one more line under the last answer.
    /// `data`: the note carries text from outside the app (a shortcut's answer) — the exchange then goes back to the
    /// model as DATA.
    func report(_ note: String, data: Bool = false) {
        talk = remembered
        if let last = talk.indices.last {
            talk[last].answer += "\n" + note
            if data { talk[last].report = true }
            talk[last].at = .now
        } else {
            talkNote = note
        }
        if reportsAloud || settings.companion.speaksAnswers {
            voice.speak(note, interrupting: false, rate: settings.companion.voiceRate)
        }
        if !isOpen { toggle() }
    }

    /// The answer's voice has ended (or there was none): after a breath, so it does not hear itself, it listens for a
    /// follow-up without its name.
    private func followUpIfDue() {
        guard followUpDue, followUpTask == nil, !voice.isSpeaking, !thinking else { return }
        followUpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.3))
            guard let self, !Task.isCancelled else { return }
            followUpTask = nil
            guard followUpDue, !voice.isSpeaking, !thinking else { return }
            followUpDue = false
            wake.followUp(for: TimeInterval(settings.companion.followUpSeconds))
            updateWake()
            refreshMood()
        }
    }

    /// Esc, a click away or an end word: the conversation is over, the name or the key is needed again.
    private func endConversation() {
        followUpDue = false
        followUpTask?.cancel()
        followUpTask = nil
        if wake.awaitsFollowUp {
            wake.cancelFollowUp()
            updateWake()
        }
    }

    /// A question from a phone or a linked computer (protocol README «The companion»): asked as the bubble's own are —
    /// the summary of the work, its name, «Характер» — with that device's own conversation. The bubble, its
    /// conversation and its voice are left alone. `part` takes the answer so far while it is written.
    func answerAway(_ question: String, history: [CompanionExchange], detailed: Bool,
                    part: @escaping @MainActor @Sendable (String) -> Void) async -> Mobile.CompanionOutcome {
        let question = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(CompanionTalk.longestQuestion))
        guard !question.isEmpty else { return .refused(code: "invalid") }
        let companion = settings.companion
        let work = companion.tellsAboutWork ? CompanionTalk.summary(readWork(), now: .now) : nil
        // The help, the last days and the web go with it as with the bubble's own (SPEC-companion-acts §3); actions do not.
        let pages = CompanionFinds.help(for: question)
        let past = work == nil && !companion.keepsTalks ? nil
            : CompanionFinds.past(await readPast(), now: .now, detailed: detailed, work: work != nil, talks: companion.keepsTalks)
        let facts = facts(for: question)
        let prompt = CompanionTalk.prompt(question: question, history: history, work: work, name: companion.displayName,
                                          language: SkillReviewer.languageName, nonce: SkillReview.nonce(),
                                          character: companion.character, detailed: detailed,
                                          help: pages.isEmpty ? nil : CompanionFinds.helpText(pages), past: past, web: web,
                                          facts: facts.flatMap { $0.isEmpty ? nil : CompanionMemory.text($0) }, notes: await notes(for: question))
        let request = CompanionTalk.Ask(prompt: prompt, service: companion.service, model: detailed ? companion.model.bigger : companion.model)
        AppLog.info("Companion asked from another device (\(question.count) characters, summary \(work == nil ? "off" : "on"))")
        let result = await askModel(request) { text in
            let shown = CompanionStream.answer(soFar: text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !shown.isEmpty { part(shown) }
        }
        switch result {
        case .success(let reply):
            var (answer, task) = CompanionTalk.parse(reply.text)
            let sites = reply.searched ? reply.sources ?? CompanionFinds.sources(reply.text) : []
            if !sites.isEmpty { answer += "\n" + String(localized: "Источники: \(sites.joined(separator: ", "))") }
            // Kept as the bubble's own are, by the device that asked (the place that took its message sets the origin).
            if settings.companion.keepsTalks { Self.keep(question, answer, thread: nil) }
            return .answered(text: answer, task: task)
        case .failure(let refusal):
            return .refused(code: refusal.code)
        }
    }

    /// The model's text so far: the bubble shows the answer's words, and a finished sentence is said while the rest is
    /// still written.
    private func written(_ text: String, aloud: Bool) {
        let raw = CompanionStream.answer(soFar: text)
        let shown = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A late or repeated piece never takes words away.
        guard shown.count > partial.count else { return }
        let first = partial.isEmpty
        partial = shown
        if first, !isOpen { toggle() }
        guard aloud else { return }
        let ready = CompanionSpeech.spoken(CompanionStream.sentences(in: raw))
        guard let rest = CompanionStream.toSay(ready, after: said) else { return }
        voice.speak(rest, interrupting: said.isEmpty, rate: settings.companion.voiceRate)
        said = ready
    }

    // MARK: - Voice (SPEC-companion §5.1)

    /// Registers the talk key while the module is on and «Говорить, удерживая клавишу» is chosen.
    private func registerKey() {
        let key = isActive() && settings.companion.talksByKey ? settings.companion.talkKey : nil
        guard talkKey != .some(key) else { return }
        talkKey = .some(key)
        _ = registerTalkKey(key)
    }

    /// Listens for the name while it is switched on and allowed, and not at night, with the screen asleep or locked,
    /// hidden, while the key is held, while it thinks or speaks — it would hear itself (§5.1).
    private func updateWake(isNight: Bool? = nil) {
        let night = isNight ?? settings.companion.isNight(hour: Calendar.current.component(.hour, from: .now))
        let companion = settings.companion
        let wanted = isActive() && (companion.answersToName || wake.awaitsFollowUp) && !companion.hidden && hiddenUntil == nil
            && CompanionVoice.permitted
            && !night && !screenAsleep && !screenLocked && !voice.isListening && !voice.isSpeaking && !thinking
        wake.update(wanted: wanted, name: companion.displayName)
    }

    /// The name was heard: it turns to the person, the voice stops, the bubble shows the phrase as it comes.
    private func heardName() {
        noteInterrupted()
        voice.stopSpeaking()
        talkNote = nil
        openedByName = !isOpen
        if !isOpen { toggle() }
        refreshMood()
        comeCloser()
    }

    /// The name and nothing after it: back to its mood, the bubble closes if the name opened it.
    private func gaveUp() {
        // Silence after «Да?» is a no (SPEC-companion-acts §2).
        if pending != nil, pendingByVoice { return decline(aloud: true) }
        if openedByName { close() }
        openedByName = false
        refreshMood()
    }

    var answersToName: Bool { settings.companion.answersToName }

    /// The microphone or recognition was just allowed: the name may be listened for now.
    func permissionsChanged() { updateWake() }

    private var askingPermissions = false

    /// The voice is switched on but the system was never asked (it was switched on before an update, or the first ask
    /// was lost — 0.17.0-beta.18 stopped right there): ask now, at launch or at the talk key, instead of staying deaf.
    func askPermissionsIfNeeded() {
        let companion = settings.companion
        guard isActive(), companion.answersToName || companion.talksByKey, CompanionVoice.undetermined, !askingPermissions else { return }
        askingPermissions = true
        Task { @MainActor [weak self] in
            let allowed = await CompanionVoice.requestPermissions()
            AppLog.info("Companion voice permissions \(allowed ? "granted" : "refused") (asked because the voice is on)")
            self?.askingPermissions = false
            self?.permissionsChanged()
        }
    }

    /// «Не откликаться на имя» from its menu.
    func setAnswersToName(_ on: Bool) {
        settings.companion.answersToName = on
    }

    /// The talk key went down: Lumen listens, the bubble shows what it hears.
    func startTalking() {
        guard isActive(), settings.companion.talksByKey, !voice.isListening, !thinking else { return }
        if let refusal = voice.startListening() {
            if refusal == .permission, CompanionVoice.undetermined {
                askPermissionsIfNeeded()
                talkNote = String(localized: "Разрешите микрофон и распознавание речи в окне macOS, затем нажмите клавишу ещё раз.")
            } else {
                talkNote = Self.note(refusal)
            }
            AppLog.info("Companion cannot listen: \(refusal.rawValue)")
        } else {
            talkNote = nil
        }
        if !isOpen { toggle() }
        refreshMood()
    }

    /// The talk key was let go: what was heard is asked like a typed question, and answered aloud.
    func stopTalking() {
        guard voice.isListening else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await voice.stopListening()
            refreshMood()
            if text.isEmpty {
                talkNote = String(localized: "Не расслышал. Держите клавишу, пока говорите.")
            } else {
                ask(text, byVoice: true)
            }
        }
    }

    static func note(_ refusal: CompanionVoice.Refusal) -> String {
        switch refusal {
        case .permission: String(localized: "Нет доступа к микрофону или распознаванию речи. Разрешите их в Системных настройках → Конфиденциальность и безопасность.")
        case .unsupported: String(localized: "На этом Mac нет распознавания речи без интернета для языка приложения. Скачайте его в Системных настройках → Клавиатура → Диктовка.")
        case .microphone: String(localized: "Микрофон не включился. Проверьте, что он подключён и выбран в Системных настройках → Звук.")
        }
    }

    /// «Озвучивать события»: an event that just got its bubble is said too — not at night, not over the person's words.
    private func say(_ event: NotchEvent) {
        guard settings.companion.speaksEvents, !voice.isListening, !thinking,
              !settings.companion.isNight(hour: Calendar.current.component(.hour, from: .now)) else { return }
        voice.speak(CompanionSpeech.event(event), interrupting: false, rate: settings.companion.voiceRate)
    }

    /// «Подробнее»: the last question again, with the bigger model and room for a longer answer; it replaces the short one.
    func more() {
        guard !thinking, let last = remembered.last else { return }
        talk = Array(remembered.dropLast())
        // An answer about the screen is told in more detail with the screen: a picture is taken again.
        ask(last.question, detailed: true, look: last.looked)
    }

    /// «Забыть»: the conversation goes.
    func forget() {
        dropPending("forgotten")
        talk = []
        talkThread = nil
        talkNote = nil
    }

    /// «Отправить как задачу…»: only ever a button press.
    func send(task: String) {
        close()
        sendAsTask(task)
    }

    // MARK: - Dragging

    func dragChanged() {
        let mouse = NSEvent.mouseLocation
        if !isDragging {
            // Picked up mid-walk: the walk is over, where the pointer puts it is its place.
            stopWalking()
            isDragging = true
            dragOffset = CGPoint(x: mouse.x - characterFrame.minX, y: mouse.y - characterFrame.minY)
            dragTrail = []
        }
        dragTrail.append((mouse, .now))
        if dragTrail.count > 8 { dragTrail.removeFirst(dragTrail.count - 8) }
        let frame = CGRect(x: mouse.x - dragOffset.x, y: mouse.y - dragOffset.y, width: side, height: side)
        place(character: frame)
    }

    func dragEnded() {
        guard isDragging else { return }
        isDragging = false
        if throwIfFast() || putOnAWindow() { return }
        let place = CompanionPlacement.place(of: characterFrame, screens: screens)
        AppLog.info("Companion moved to \(place.map { "\($0.screen) \($0.corner.rawValue) \($0.dx),\($0.dy)" } ?? "nowhere")")
        settings.companion.place = place
        layout()
    }

    // MARK: - Bubble (SPEC-companion §4)

    /// The view measured the bubble: a taller one than the room left for it makes the window taller.
    func measured(_ size: CGSize) {
        guard size != bubbleSize else { return }
        let grows = size.height > max(bubbleSize.height, Self.bubbleRoom.height) || size.width > max(bubbleSize.width, Self.bubbleRoom.width)
        bubbleSize = size
        if grows, !isDragging { place(character: characterFrame) }
        updateMouse(at: NSEvent.mouseLocation)
    }

    /// A notification that got through (`Notifier.companion`): its bubble for the kind's time. true — it is seen
    /// here and the person chose «только у компаньона» for requests and waits, so no system notification.
    @discardableResult
    func notification(id: String, kind: NotificationKind, title: String, body: String, target: NotificationTarget) -> Bool {
        guard panel != nil else { return false }
        // Requests come from the open request files: their bubble is there already.
        let eventKind: NotchEventKind = if case .approval = target { .request } else { NotchEventKind(kind) }
        let replaces = settings.companion.replaces(eventKind, islandOn: islandOn(), seen: isVisible && isActive() && !screenLocked)
        if case .approval = target { return replaces }
        guard shows(eventKind) else { return false }
        queue.push(NotchEvent(id: id, kind: eventKind, title: title, body: body, target: target, arrived: .now))
        showNext()
        return replaces
    }

    /// Whether this kind of event gets a bubble here (SPEC-companion §3.1).
    private func shows(_ kind: NotchEventKind) -> Bool {
        settings.companion.shows(kind, islandOn: islandOn())
    }

    /// Starts the current event's time, re-arms the guard for a new one, sleeps until it runs out.
    private func showNext() {
        queue.tick(now: .now, paused: pointerOnBubble || isOpen)
        if let event = queue.current, event.id != shownEventID {
            shownEventID = event.id
            shownEventAt = .now
            resetGuard()
            AppLog.info("Companion bubble: \(event.kind.rawValue)")
            say(event)
            chime(event)
        } else if queue.current == nil {
            shownEventID = nil
        }
        updateMouse(at: NSEvent.mouseLocation)
        bubbleTimer?.cancel()
        guard let deadline = queue.deadline else { return }
        bubbleTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(deadline.timeIntervalSinceNow, 0.05)))
            guard !Task.isCancelled else { return }
            self?.showNext()
        }
    }

    /// A click on Lumen: the bubble opens or closes.
    func toggle() {
        if isOpen {
            close()
            return
        }
        isOpen = true
        // «Спросить…» is typed: the panel takes the keyboard without bringing the app forward.
        panel?.takesKeys = true
        resetGuard()
        AppLog.info("Companion bubble opened")
        updateMouse(at: NSEvent.mouseLocation)
    }

    func close() {
        // Esc or a click away also stops the voice and the conversation.
        if isOpen { noteInterrupted() }
        reading = false
        voice.stopSpeaking()
        endConversation()
        dropPending("the bubble closed")
        readingAsk = nil
        guard isOpen else { return }
        isOpen = false
        dropped = nil
        panel?.takesKeys = false
        panel?.resignKey()
        showNext()
    }

    func answer(_ event: NotchEvent, allow: Bool) {
        guard armed, case let .approval(_, requestID) = event.target else { return }
        AppLog.info("Permission \(allow ? "allowed" : "denied") from the companion")
        perform(.decide(requestID: requestID, allow: allow))
        answered.insert(event.id)
        queue.remove(event.id)
        resetGuard()
        showNext()
    }

    func openTarget(of event: NotchEvent) {
        perform(NotificationAction.resolve(event.target, action: NotificationAction.show))
        if event.kind != .request { queue.remove(event.id) }
        isOpen = false
        showNext()
    }

    private func resetGuard() {
        clickGuard = NotchClickGuard(shownAt: .now, pointer: NSEvent.mouseLocation)
        armed = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(NotchClickGuard.delay))
            self?.updateArmed()
        }
    }

    func updateArmed() {
        let now = clickGuard?.isArmed(now: .now) ?? false
        if now != armed { armed = now }
    }

    // MARK: - Actions (SPEC-companion-life §3, §4)

    /// The person's «Уменьшить движение»: no actions, as no animation.
    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Plays an action over the mood, unless one plays already (`interrupting` cuts it short). Only the 3D figures act,
    /// only while seen, never with «Уменьшить движение» or while carried.
    func play(_ new: FigureAction, interrupting: Bool = false) {
        guard figure.is3D, isVisible, !reducesMotion, !isDragging, walk == nil else { return }
        if let action, !action.isOver(at: .now), !interrupting { return }
        action = FigureActionState(action: new, started: .now)
        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(new.duration))
            guard !Task.isCancelled else { return }
            self?.action = nil
        }
    }

    /// What the new mood starts (§5, §8): glad — a jump; a request — knocks on the glass; speaking — a gesture for what
    /// it says, and a nod when it is done; stuck — «Ретро»'s static.
    private func moodChanged(from old: CompanionMood, to new: CompanionMood) {
        switch new {
        case .happy:
            play(FigureAction.cheer(figure: figure, chance: .random(in: 0...1)), interrupting: true)
            show(sign: "✓")
        case .calling:
            if settings.companion.knocks {
                play(.knock, interrupting: true)
            } else if old == .speaking, settings.companion.gestures {
                play(.nod, interrupting: true)
            }
            show(sign: "!")
        case .waiting:
            if old == .speaking, settings.companion.gestures { play(.nod, interrupting: true) }
            show(sign: "?")
        case .speaking where settings.companion.gestures:
            let text = asking != nil ? partial : (remembered.last?.answer ?? "")
            play(FigureAction.gesture(for: text), interrupting: true)
        case .stuck where figure == .retro: play(.staticNoise, interrupting: true)
        // A limit near its end (§5): it sits sadly on the Dock's edge, the share used on its screen.
        case .hungry:
            sitOnTheFloor()
            if let lastLimit { show(sign: FigureSign.percent(lastLimit)) }
        // The night (§12, stage 11): it goes to sleep on a window.
        case .sleeping: goToBed()
        default:
            if old == .speaking, settings.companion.gestures { play(.nod, interrupting: true) }
        }
        if old == .hungry, awayFor == .hungry { returnHome(after: 1) }
        if old == .sleeping, awayFor == .bed { returnHome(after: 2) }
    }

    /// «Ретро» switches channels (§4.З): for a moment its face gives way to the event's sign or the limit's share.
    private func show(sign text: String) {
        guard figure == .retro, isVisible, !reducesMotion, !FigureSign.shown(text).isEmpty else { return }
        sign = FigureSignState(text: text, started: .now)
        signTask?.cancel()
        signTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(FigureSign.duration))
            guard !Task.isCancelled else { return }
            self?.sign = nil
        }
    }

    /// Between things (§4.А) it does something by itself now and then: every 25–50 s while it is seen, not in a
    /// conversation, not over a full-screen app.
    private func updateIdleActions() {
        let on = panel != nil && figure.is3D
        if on, idleActionTask == nil {
            idleActionTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    // On the battery (§12, stage 6) half as often.
                    try? await Task.sleep(for: .seconds(CompanionEnergy.wait(.random(in: 25...50), saving: self?.savesEnergy ?? false)))
                    guard !Task.isCancelled, let self else { return }
                    updateEnergy()
                    guard !talksInBubble, !fullScreen, !showsBubble || bubbleEvent?.kind == .request else { continue }
                    let seen = isVisible && !reducesMotion && !isDragging && walk == nil && mood != .sleeping
                    // The time of day (§12, stage 11): a stretch the first time it is seen in the morning — with the
                    // person at the Mac — a yawn when the evening comes, and now and then through the evening.
                    let now = Date.now
                    let part = CompanionDay.part(hour: Calendar.current.component(.hour, from: now), settings: settings.companion)
                    if seen, !mood.isTalk, Self.idleSeconds() < 120, let greeting = day.due(part: part, day: now.formatted(.iso8601.year().month().day())) {
                        AppLog.info("Companion: \(greeting.rawValue) for the time of day")
                        play(greeting)
                        continue
                    }
                    // «Ретро»'s screen (stage 10): what is due, or — one idle moment in three — what lasts.
                    if seen, figure == .retro {
                        let inputs = readInputs()
                        if let text = screen.due(inputs) ?? (Double.random(in: 0...1) < 0.3 ? CompanionScreen.idle(inputs, chance: .random(in: 0...1)) : nil) {
                            show(sign: text)
                            continue
                        }
                    }
                    let may = FigureAction.idle(mood: mood, figure: figure).filter {
                        ($0 != .knock || self.settings.companion.knocks) && ($0 != .drawOnGlass || self.settings.companion.drawsOnGlass)
                    }
                    if part == .evening, may.contains(.stretch) || may.contains(.yawn), Double.random(in: 0...1) < CompanionDay.eveningYawns {
                        play(.yawn)
                    } else if let next = may.randomElement() {
                        play(next)
                    }
                }
            }
        } else if !on, idleActionTask != nil {
            idleActionTask?.cancel()
            idleActionTask = nil
        }
    }

    /// The pointer moved (§4.Д): the head follows it; rushing at Lumen makes it jump aside; touching its raised hand
    /// slowly gives a high five; the first move after five minutes away gets a wave.
    private func pointerMoved(to point: CGPoint) {
        guard figure.is3D, isVisible else { return }
        let now = Date.now
        let middle = CGPoint(x: characterFrame.midX, y: characterFrame.midY)
        let reach: CGFloat = 500
        let target = CGPoint(x: min(max((point.x - middle.x) / reach, -1), 1), y: min(max((point.y - middle.y) / reach, -1), 1))
        if gazing {
            // It looks at the window it was asked about until the answer is there.
        } else if !settings.companion.followsPointer {
            if look != .zero { look = .zero }
        } else if abs(target.x - look.x) > 0.04 || abs(target.y - look.y) > 0.04 {
            look = target
        }
        defer { lastPointer = (point, now) }
        guard let last = lastPointer else { return }
        let seconds = now.timeIntervalSince(last.at)
        if seconds > CompanionBreakClock.pause {
            if settings.companion.wavesBack { play(.wave) }
            if awayTask != nil { checkAway() }
            return
        }
        guard seconds > 0 else { return }
        let speed = hypot(point.x - last.point.x, point.y - last.point.y) / seconds
        let distance = hypot(point.x - middle.x, point.y - middle.y)
        let nearing = distance < hypot(last.point.x - middle.x, last.point.y - middle.y)
        if distance < characterFrame.width * 0.9, nearing, speed > 2500 {
            play(.dodge)
        } else if settings.companion.givesHighFive, characterFrame.contains(point), point.x > middle.x, point.y > middle.y,
                  speed < 400, now.timeIntervalSince(lastHighFive) > 20 {
            lastHighFive = now
            play(.highFive)
        }
    }

    // MARK: - Walking (SPEC-companion-life §4.Б, §5, §10)

    /// Why it stands away from its place.
    enum Away: Equatable {
        /// A walk of its own.
        case stroll
        /// The person types a lot: the corner.
        case typing
        /// A limit near its end: the Dock's edge.
        case hungry
        /// Called by its name: nearer the middle.
        case called
        /// At the window of a session that asks for a permission, waits for an answer, works (§5).
        case request, waiting, working
        /// In the island while it shows an event (§4.Г).
        case island
        /// Put on a window's top edge by hand (§12, stage 9): it stays until it is taken off or the window goes.
        case put
        /// Asleep on a window for the night (§12, stage 11): until it wakes.
        case bed

        var isErrand: Bool { self == .request || self == .waiting || self == .working }
    }

    /// The window it holds on to and where on it.
    struct Hold: Equatable {
        enum Place: Equatable { case top, bottom, side }
        var window: UInt32
        var place: Place
        /// From the window's left edge to its origin.
        var offset: CGFloat
        /// The window's frame when it was last looked at.
        var frame: CGRect
    }

    var walksWindows: Bool { settings.companion.walksWindows }
    func setWalksWindows(_ on: Bool) { settings.companion.walksWindows = on }

    var wander: CompanionWander { settings.companion.wander }
    var pace: CompanionWalkPace { settings.companion.pace }
    var returnsHome: Bool { settings.companion.returnsHome }

    func setWander(_ wander: CompanionWander) {
        settings.companion.wander = wander
        AppLog.info("Companion walks: \(wander.rawValue)")
    }

    func setPace(_ pace: CompanionWalkPace) { settings.companion.pace = pace }
    func setReturnsHome(_ on: Bool) { settings.companion.returnsHome = on }

    /// Its place as the person put it.
    private var homeFrame: CGRect? {
        CompanionPlacement.frame(for: settings.companion.place, side: side, screens: screens)
    }

    /// The visible frame of the screen it stands on: its bottom is the floor (the Dock's edge when the Dock is there).
    private var ground: CGRect? {
        (NSScreen.screens.first { $0.visibleFrame.intersects(characterFrame) } ?? NSScreen.main)?.visibleFrame
    }

    /// The visible frame of the screen `point` is on.
    private func visibleFrame(at point: CGPoint) -> CGRect? {
        NSScreen.screens.first { $0.frame.contains(point) }?.visibleFrame
    }

    /// Whether it may walk at all (§7): never with «Уменьшить движение», asleep, over a full-screen app, unseen or with
    /// the screen locked, nor while carried.
    private var mayWalk: Bool {
        settings.companion.wander != .off && panel != nil && isVisible && !reducesMotion && !isDragging && !fullScreen
            && !screenLocked && !screenAsleep && mood != .sleeping
    }

    /// Free for a walk of its own: nothing in its bubble, nobody talking to it, no request or wait it calls for, no
    /// file over it.
    private var isFree: Bool {
        mayWalk && walk == nil && !showsBubble && !mood.isTalk && !mood.isUrgent && !fileDragging && !dropTarget
    }

    /// Walks to `target` (the character's origin): down to the floor, along it and up, each figure its own way; `onto`
    /// — the window's top edge it ends on, climbed by the window's side. It leaves the window it holds on to.
    private func go(to target: CGPoint, away: Away?, onto: CompanionPerch? = nil, along way: CompanionWalk? = nil,
                    then: (@MainActor () -> Void)? = nil) {
        guard panel != nil, let ground else { return }
        // The edge it stands on now, as it was last seen.
        var off: CompanionPerch?
        if let hold, hold.place == .top {
            off = CompanionPerch(window: hold.window, y: hold.frame.maxY - sink, x: hold.frame.minX...max(hold.frame.minX, hold.frame.maxX - side),
                                 left: hold.frame.minX, right: hold.frame.maxX)
            if let onto, onto.window == hold.window { off = onto }
        }
        letGo()
        let reach = ground.minX...max(ground.minX, ground.maxX - side)
        let plan: CompanionWalk
        if let way {
            plan = way
        } else if let other = visibleFrame(at: CGPoint(x: target.x + side / 2, y: target.y + side / 2)), other != ground {
            // On another screen (§12, stage 12): by the elevator.
            AppLog.info("Companion goes to another screen")
            plan = CompanionWalk.plan(from: characterFrame.origin, to: target, gait: CompanionGait(figure: figure), off: off, onto: onto, side: side,
                                      here: CompanionWalk.Ground(floor: ground.minY, reach: reach),
                                      there: CompanionWalk.Ground(floor: other.minY, reach: other.minX...max(other.minX, other.maxX - side)))
        } else {
            plan = CompanionWalk.plan(from: characterFrame.origin, to: target, floor: ground.minY, gait: CompanionGait(figure: figure),
                                      off: off, onto: onto, side: side, reach: reach)
        }
        start(plan) { [weak self] in
            guard let self else { return }
            if let away {
                standing = characterFrame
                awayFor = away
            } else {
                standing = nil
                awayFor = nil
                layout()
                // Home: if a session's window still waits for it, it goes there next.
                updateErrand(sessionPrograms())
            }
            then?()
        }
    }

    /// Moves the window along `plan`, a frame every thirtieth of a second, then calls `arrived`.
    private func start(_ plan: CompanionWalk, arrived: @escaping @MainActor () -> Void) {
        walkTask?.cancel()
        guard !plan.legs.isEmpty else {
            walk = nil
            showProp(for: nil)
            arrived()
            return
        }
        actionTask?.cancel()
        action = nil
        let state = CompanionWalkState(walk: plan, started: .now)
        walk = state
        showProp(for: plan)
        let size = CGSize(width: side, height: side)
        walkTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self else { return }
                let now = Date.now
                if state.isOver(at: now) { break }
                place(character: CGRect(origin: state.moment(at: now).origin, size: size))
            }
            guard !Task.isCancelled, let self else { return }
            place(character: CGRect(origin: plan.end, size: size))
            walk = nil
            walkTask = nil
            showProp(for: nil)
            arrived()
        }
    }

    /// Opens the tools' window for a walk that uses a ladder or a grapnel, behind Lumen's own; closes it otherwise.
    private func showProp(for plan: CompanionWalk?) {
        guard let panel, let frame = plan?.propFrame(side: side) else {
            propPanel?.orderOut(nil)
            return
        }
        let prop = propPanel ?? {
            let new = CompanionPropPanel()
            let host = NSHostingView(rootView: CompanionPropView(controller: self))
            host.sizingOptions = []
            new.contentView = host
            propPanel = new
            return new
        }()
        prop.setFrame(frame, display: true)
        prop.order(.below, relativeTo: panel.windowNumber)
    }

    /// No walk and no spot away from its place: where it is put next is up to `layout` or the pointer.
    private func stopWalking() {
        walkTask?.cancel()
        walkTask = nil
        homeTask?.cancel()
        homeTask = nil
        if walk != nil { walk = nil }
        showProp(for: nil)
        standing = nil
        awayFor = nil
        letGo()
    }

    /// A walk of its own (§4.Б): to a spot along the floor, a look round there, and back.
    /// Returns whether it set off.
    @discardableResult
    private func stroll() -> Bool {
        guard isFree || (demoWalks && walk == nil), awayFor == nil || awayFor == .stroll, let ground,
              demoWalks || !CompanionWakeListener.otherAppUsesMicrophone() else { return false }
        if demoIcons {
            demoTurn += 1
            if demoTurn % 2 == 1 ? strollToTheDock() : strollToTheMenuBar() { return true }
        }
        if Double.random(in: 0...1) < (demoRide ? 1 : Self.otherScreenChance), strollToAnotherScreen() { return true }
        if !demoRide {
            if settings.companion.walksWindows, Double.random(in: 0...1) < (demoWindows || demoTools ? 1 : 0.5), strollToAWindow() { return true }
            let other = Double.random(in: 0...1)
            if other < 0.25, strollToTheDock() { return true }
            if other > 0.9, strollToTheMenuBar() { return true }
        }
        let range = (ground.minX + 8)...max(ground.minX + 8, ground.maxX - side - 8)
        let far = characterFrame.midX > ground.midX ? range.lowerBound + 300 : range.upperBound - 300
        let x = demoRide ? far : CompanionWalk.strollTarget(from: characterFrame.minX, range: range, least: min(240, ground.width / 4),
                                                            chance: .random(in: 0...1))
        AppLog.info("Companion strolls to x \(Int(x))")
        go(to: CGPoint(x: x, y: ground.minY), away: .stroll) { [weak self] in
            guard let self else { return }
            play([FigureAction.lookAround, .stretch, .wave].randomElement() ?? .lookAround)
            returnHome(after: demoWalks ? 3 : .random(in: 5...10))
        }
        return true
    }

    /// How often a walk of its own goes to another screen, where there is one.
    private static let otherScreenChance = 0.12

    /// A stroll to another screen (§12, stage 12): down to the floor, by the elevator to a spot on that screen's
    /// floor — and back the same way. Where there is one screen, there is no such stroll.
    private func strollToAnotherScreen() -> Bool {
        guard let ground else { return false }
        let others = NSScreen.screens.map(\.visibleFrame).filter { $0 != ground && $0.width >= side * 3 }
        guard let other = others.randomElement(),
              let spot = CompanionWalk.spot(on: other, side: side, chance: .random(in: 0...1)) else { return false }
        AppLog.info("Companion strolls to another screen")
        go(to: spot, away: .stroll) { [weak self] in
            guard let self else { return }
            play([FigureAction.lookAround, .wave].randomElement() ?? .lookAround)
            returnHome(after: demoWalks ? 4 : .random(in: 8...16))
        }
        return true
    }

    /// Goes back to its place once it is free to, after `delay`; with «Возвращаться на место» off a stroll's end
    /// becomes its place instead.
    private func returnHome(after delay: TimeInterval) {
        homeTask?.cancel()
        homeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            while !Task.isCancelled {
                guard let self, let spot = standing else { return }
                // From a walk of its own it goes back when it is free; from an event's spot as soon as it may walk.
                if isFree || (demoWalks && walk == nil) || (awayFor != .stroll && mayWalk && walk == nil && !isOpen) {
                    // On a window, an icon or under the menu bar it does not stay to live: those are not its place.
                    if awayFor == .stroll, !settings.companion.returnsHome, hold == nil, seat == nil, stance == .standing {
                        settings.companion.place = CompanionPlacement.place(of: spot, screens: screens)
                        standing = nil
                        awayFor = nil
                    } else if let home = homeFrame {
                        go(to: home.origin, away: nil)
                    }
                    homeTask = nil
                    return
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// How soon a walk of its own that could not start is tried again.
    private static let strollRetry: TimeInterval = 15

    private func strollIfItMay() -> Bool {
        (!typing.isTyping || !settings.companion.quietWhileTyping) && !focusCalms && stroll()
    }

    /// A Focus is on in macOS and «Спокойно при фокусировании» is (§12, stage 11): asked when a walk's turn comes,
    /// not watched.
    private var focusCalms: Bool {
        guard settings.companion.calmInFocus, CompanionFocusReader.isAvailable else { return false }
        return CompanionFocus.calms(setting: true, allowed: CompanionFocusReader.isAllowed, focused: CompanionFocusReader.isFocused)
    }

    /// «Живо»: a walk of its own every few minutes (§11), while it is on screen. «Не мешать, когда печатаю» keeps
    /// watch of the keys — how long ago the last was pressed, never which.
    private func updateWander() {
        let lively = panel != nil && settings.companion.wander == .lively
        if lively, wanderTask == nil {
            wanderTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    // On the battery (§12, stage 6) the turns come half as often.
                    self?.updateEnergy()
                    let wait = self.map {
                        $0.demoWalks ? ($0.demoWindows || $0.demoIcons || $0.demoRide || $0.demoTools ? 14 : 7)
                            : CompanionEnergy.wait($0.settings.companion.pace.wait(chance: .random(in: 0...1)), saving: $0.savesEnergy)
                    } ?? 60
                    try? await Task.sleep(for: .seconds(wait))
                    // A turn that falls on a moment it may not walk — the microphone taken by a dictation, a lot
                    // of typing, its bubble open — is not lost: it tries again shortly, until the next turn is due.
                    var left = wait
                    while !Task.isCancelled {
                        guard let setOff = self?.strollIfItMay() else { return }
                        left -= CompanionController.strollRetry
                        if setOff || left <= 0 { break }
                        try? await Task.sleep(for: .seconds(CompanionController.strollRetry))
                    }
                }
            }
        } else if !lively, wanderTask != nil {
            wanderTask?.cancel()
            wanderTask = nil
        }
        let watches = panel != nil && settings.companion.wander != .off && settings.companion.quietWhileTyping
        if watches, typingTask == nil {
            typingTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(CompanionTypingWatch.every))
                    guard !Task.isCancelled, let self else { return }
                    let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
                    guard typing.tick(sinceKey: sinceKey) else { continue }
                    if typing.isTyping { sitInTheCorner() } else if awayFor == .typing { returnHome(after: 0) }
                }
            }
        } else if !watches, typingTask != nil {
            typingTask?.cancel()
            typingTask = nil
            typing = CompanionTypingWatch()
            if awayFor == .typing { returnHome(after: 0) }
        }
    }

    /// Whether the Mac runs on its battery or in «Режим энергосбережения» now (§12, stage 6): asked when a walk's or
    /// an idle moment's turn comes, not watched.
    private func updateEnergy() {
        let saves = CompanionEnergy.saves(source: CompanionPower.source(), lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        guard saves != savesEnergy else { return }
        savesEnergy = saves
        AppLog.info("Companion: \(saves ? "saves energy (the battery)" : "on the mains again")")
    }

    /// The person types a lot (§4.А): it goes to the nearer bottom corner and sits there until they stop.
    private func sitInTheCorner() {
        guard isFree, awayFor == nil || awayFor == .stroll, let ground else { return }
        let margin = CompanionPlacement.margin
        let x = characterFrame.midX < ground.midX ? ground.minX + margin : ground.maxX - side - margin
        let corner = CGPoint(x: x, y: ground.minY)
        // Near enough already (its usual corner): it stays.
        guard hypot(corner.x - characterFrame.minX, corner.y - characterFrame.minY) > 80 else { return }
        AppLog.info("Companion: a lot of typing, to the corner")
        homeTask?.cancel()
        go(to: corner, away: .typing)
    }

    /// A limit near its end (§5): down to the Dock's edge under it, until the limit resets.
    private func sitOnTheFloor() {
        guard mayWalk, walk == nil, awayFor == nil, let ground, characterFrame.minY - ground.minY > 8 else { return }
        go(to: CGPoint(x: characterFrame.minX, y: ground.minY), away: .hungry)
    }

    /// Called by its name (§5): a little nearer the middle of the screen — when it stands low enough to walk there,
    /// or flies. It goes back when the conversation is over.
    private func comeCloser() {
        guard mayWalk, walk == nil, awayFor == nil, let ground else { return }
        let gait = CompanionGait(figure: figure)
        guard gait == .fly || characterFrame.minY - ground.minY <= 60 else { return }
        let middle = ground.midX - side / 2
        let step = min(abs(middle - characterFrame.minX) * 0.3, 260)
        guard step > 40 else { return }
        let x = characterFrame.minX + (middle > characterFrame.minX ? step : -step)
        go(to: CGPoint(x: x, y: characterFrame.minY), away: .called) { [weak self] in self?.returnHome(after: 2) }
    }

    /// Let go while the pointer moved fast (§4.Е): it flies on in an arc and lands on the floor; that is its place then.
    private func throwIfFast() -> Bool {
        defer { dragTrail = [] }
        guard settings.companion.wander != .off, !reducesMotion, let ground, let last = dragTrail.last,
              let first = dragTrail.first(where: { last.at.timeIntervalSince($0.at) <= 0.12 }) else { return false }
        let seconds = last.at.timeIntervalSince(first.at)
        // Held still before it was let go: put down, not thrown.
        guard seconds > 0.02, Date.now.timeIntervalSince(last.at) < 0.08 else { return false }
        let velocity = CGVector(dx: (last.point.x - first.point.x) / seconds, dy: (last.point.y - first.point.y) / seconds)
        guard hypot(velocity.dx, velocity.dy) >= CompanionWalk.throwSpeed else { return false }
        let bounds = CGRect(x: ground.minX, y: ground.minY, width: max(ground.width - side, 0), height: max(ground.height - side, 0))
        let plan = CompanionWalk.thrown(from: characterFrame.origin, velocity: velocity, bounds: bounds, gait: CompanionGait(figure: figure))
        guard !plan.legs.isEmpty else { return false }
        AppLog.info("Companion thrown at \(Int(hypot(velocity.dx, velocity.dy))) pt/s")
        start(plan) { [weak self] in
            guard let self else { return }
            settings.companion.place = CompanionPlacement.place(of: characterFrame, screens: screens)
            layout()
            play(.dodge, interrupting: true)
        }
        return true
    }

    // MARK: - Windows (SPEC-companion-life §4.В, §5, §6)

    /// Seconds since the last key press: within 3 s it keeps off the window the person types in (§7).
    private var typedJustNow: Bool {
        settings.companion.quietWhileTyping
            && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 3
    }

    /// Lets go of the window it holds on to: it stands by itself again.
    private func letGo() {
        holdTask?.cancel()
        holdTask = nil
        hold = nil
        seatTask?.cancel()
        seatTask = nil
        seat = nil
        diveTask?.cancel()
        diveTask = nil
        if dived { dived = false }
        if stance != .standing { stance = .standing }
    }

    /// How far under a window's top edge its box goes, so that its feet are on the edge: the figures stand a little
    /// above the bottom of their box. Those that fly hover over the edge.
    private var sink: CGFloat { CompanionGait(figure: figure) == .fly ? 0 : side * 0.15 }

    /// Holds on to `window` where it stands now and watches it 4 times a second (§6): it rides the window when it
    /// moves and falls when it goes or something covers the spot.
    private func take(_ window: CompanionWindow, at grip: Hold.Place, stance new: CompanionStance) {
        hold = Hold(window: window.id, place: grip, offset: characterFrame.minX - window.frame.minX, frame: window.frame)
        if stance != new { stance = new }
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            var fast = 0
            while !Task.isCancelled {
                // A window being dragged is followed every frame for a second after its last move.
                try? await Task.sleep(for: .milliseconds(fast > 0 ? 33 : 250))
                guard !Task.isCancelled, let self, let hold, walk == nil, !isDragging else { return }
                fast = max(0, fast - 1)
                let windows = CompanionWindowReader.read()
                guard let now = windows.first(where: { $0.id == hold.window }), let ground else {
                    fall()
                    return
                }
                guard now.frame != hold.frame else { continue }
                // It moved: on with it while the spot is still good, otherwise off.
                guard let spot = spot(of: hold, on: now, in: windows, ground: ground) else {
                    fall()
                    return
                }
                self.hold?.frame = now.frame
                let frame = CGRect(origin: spot, size: CGSize(width: side, height: side))
                standing = frame
                place(character: frame)
                if fast == 0, hold.place == .top { play(.lookAround) }
                fast = 30
            }
        }
    }

    /// Where it would be on `window` now, keeping its hold; nil when it cannot stay (covered, off the screen).
    private func spot(of hold: Hold, on window: CompanionWindow, in windows: [CompanionWindow], ground: CGRect) -> CGPoint? {
        let x = window.frame.minX + hold.offset
        switch hold.place {
        case .top:
            let origin = CGPoint(x: x, y: window.frame.maxY - sink)
            let perches = CompanionWindows.perches(windows, visible: ground, side: side, sink: sink)
            return perches.contains { $0.window == window.id && $0.contains(origin) } ? origin : nil
        case .bottom:
            let origin = CGPoint(x: x, y: window.frame.minY - side * CompanionWindows.hangDrop)
            let box = CGRect(origin: origin, size: CGSize(width: side, height: side))
            guard origin.y >= ground.minY, box.minX >= ground.minX, box.maxX <= ground.maxX, let index = windows.firstIndex(of: window),
                  !windows[..<index].contains(where: { $0.frame.intersects(box) }) else { return nil }
            return origin
        case .side:
            // Behind a window that moved there is nothing to hide behind.
            return nil
        }
    }

    /// The window it held on to went away, or its spot did (§4.В): those that fly stay in the air and go home; the
    /// others fall with a tumble, dust themselves off and go home.
    private func fall() {
        let wasPeeking = hold?.place == .side
        letGo()
        guard let ground else { return }
        let gait = CompanionGait(figure: figure)
        guard gait != .fly, !wasPeeking, mayWalk else {
            // Asleep it cannot walk home (§12, stage 11): it is back at its place at once.
            if mood == .sleeping {
                stopWalking()
                layout()
            } else {
                returnHome(after: 1)
            }
            return
        }
        AppLog.info("Companion falls: its window went away")
        let plan = CompanionWalk.fall(from: characterFrame.origin, floor: ground.minY, gait: gait)
        start(plan) { [weak self] in
            guard let self else { return }
            standing = characterFrame
            if awayFor == nil { awayFor = .stroll }
            play(.scratchHead, interrupting: true)
            returnHome(after: 3)
        }
    }

    /// Let go of over a window's top edge (§12, stage 9): it sits there, its legs over the edge, and rides the window
    /// until it is picked up again; when the window goes it falls and walks home. Its place stays where it was.
    private func putOnAWindow() -> Bool {
        guard !reducesMotion, let ground else { return false }
        let windows = CompanionWindowReader.read()
        let perches = CompanionWindows.perches(windows, visible: ground, side: side, sink: sink)
        guard let found = CompanionWindows.put(at: characterFrame.origin, on: perches, side: side),
              let window = windows.first(where: { $0.id == found.perch.window }) else { return false }
        AppLog.info("Companion put on a window by hand")
        let frame = CGRect(origin: found.origin, size: CGSize(width: side, height: side))
        place(character: frame)
        standing = frame
        awayFor = .put
        take(window, at: .top, stance: CompanionGait(figure: figure) == .fly ? .standing : .sitting)
        return true
    }

    /// A stroll to a window (§4.В): onto its top edge to sit there or lean over it, under its bottom edge to hang, or
    /// to its side to peek from behind. False when no window offers a place.
    private func strollToAWindow() -> Bool {
        guard let ground else { return false }
        let all = CompanionWindowReader.read()
        // Not onto the window the person types in (§7), nor under the pointer.
        let windows = typedJustNow ? Array(all.dropFirst()) : all
        let pointer = NSEvent.mouseLocation
        let size = CGSize(width: side, height: side)
        let free = { (origin: CGPoint) in !CGRect(origin: origin, size: size).contains(pointer) }
        let choice = demoTools ? 0.9 : demoWindows ? [0.9, 0.1, 0.3][demoTurn % 3] : Double.random(in: 0...1)
        let leans = demoTools ? false : demoWindows ? demoTurn % 2 == 1 : Bool.random()
        demoTurn += 1
        if choice < 0.18, let window = windows.randomElement(),
           let spot = CompanionWindows.hangSpot(under: window, in: all, visible: ground, side: side, chance: .random(in: 0...1)), free(spot) {
            AppLog.info("Companion goes to hang under a window")
            go(to: spot, away: .stroll) { [weak self] in
                self?.take(window, at: .bottom, stance: .hanging)
                self?.returnHome(after: .random(in: 4...7))
            }
            return true
        }
        if choice < 0.36, let found = windows.lazy.compactMap({ window in
            CompanionWindows.peekSpot(by: window, in: all, visible: ground, side: size.width).map { (window, $0) }
        }).first, free(found.1.origin) {
            AppLog.info("Companion goes to peek from behind a window")
            go(to: found.1.origin, away: .stroll) { [weak self] in
                self?.take(found.0, at: .side, stance: .peeking(fromLeft: found.1.fromLeft))
                self?.play(.lookAround, interrupting: true)
                self?.returnHome(after: .random(in: 5...9))
            }
            return true
        }
        let perches = CompanionWindows.perches(all, visible: ground, side: side, sink: sink).filter { perch in windows.contains { $0.id == perch.window } }
        guard let perch = perches.randomElement(), let window = all.first(where: { $0.id == perch.window }) else { return false }
        let spot = CGPoint(x: .random(in: perch.x), y: perch.y)
        guard free(spot) else { return false }
        AppLog.info("Companion goes onto a window")
        go(to: spot, away: .stroll, onto: perch) { [weak self] in
            guard let self else { return }
            // Sits there with its legs over the edge, or leans over as if reading what is inside.
            take(window, at: .top, stance: leans ? .standing : .sitting)
            if leans { play(.peer, interrupting: true) }
            returnHome(after: demoWalks ? 5 : .random(in: 8...16))
        }
        return true
    }

    /// The night has come and it falls asleep (§12, stage 11): onto the nearest window's top edge first, to sleep
    /// sitting there; it comes home when it wakes. With «По окнам» off, or no window to sit on, it sleeps where it is.
    private func goToBed() {
        guard settings.companion.isNight(hour: Calendar.current.component(.hour, from: .now)), settings.companion.wander != .off,
              settings.companion.walksWindows, panel != nil, isVisible, !reducesMotion, !isDragging, !fullScreen, !screenLocked,
              !screenAsleep, walk == nil, awayFor == nil, !isOpen, let ground else { return }
        let windows = CompanionWindowReader.read()
        let perches = CompanionWindows.perches(windows, visible: ground, side: side, sink: sink)
        let here = characterFrame.minX
        let spots = Set(perches.map(\.window)).compactMap { CompanionWindows.spot(on: $0, near: here, in: perches) }
        guard let bed = spots.min(by: { abs($0.origin.x - here) < abs($1.origin.x - here) }),
              let window = windows.first(where: { $0.id == bed.perch.window }) else { return }
        AppLog.info("Companion goes to sleep on a window")
        homeTask?.cancel()
        go(to: bed.origin, away: .bed, onto: bed.perch) { [weak self] in
            self?.take(window, at: .top, stance: .sitting)
        }
    }

    /// The person made another app's window active (§4.В): now and then, with «Живо», it hops onto it.
    private func appActivated(_ pid: Int32) {
        guard settings.companion.wander == .lively, settings.companion.walksWindows, pid != ProcessInfo.processInfo.processIdentifier,
              Date.now.timeIntervalSince(lastHop) > 180, Double.random(in: 0...1) < 0.25 else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, isFree, awayFor == nil, !typedJustNow, let ground else { return }
            let windows = CompanionWindowReader.read()
            guard let window = CompanionWindows.front(of: pid, in: windows),
                  let found = CompanionWindows.spot(on: window.id, near: characterFrame.minX,
                                                    in: CompanionWindows.perches(windows, visible: ground, side: side, sink: sink)) else { return }
            lastHop = .now
            AppLog.info("Companion hops onto the window made active")
            go(to: found.origin, away: .stroll, onto: found.perch) { [weak self] in
                self?.take(window, at: .top, stance: .sitting)
                self?.returnHome(after: .random(in: 10...20))
            }
        }
    }

    /// «Ходит к окну, которое ждёт» (§5): a session asks for a permission — it runs to its window and knocks; one
    /// waits for an answer — it sits on its window; an agent works — it sits there tapping on its laptop. The window is
    /// the frontmost one of the session's terminal app, when that can be told; it never guesses another.
    private func updateErrand(_ programs: CompanionSessionPrograms) {
        let due: (Away, String)? = programs.asking.first.map { (.request, $0) } ?? programs.waiting.first.map { (.waiting, $0) }
            ?? programs.working.first.map { (.working, $0) }
        let wanted = settings.companion.goesToWindows && settings.companion.walksWindows && settings.companion.wander != .off ? due : nil
        if let awayFor, awayFor.isErrand, awayFor != wanted?.0 {
            // What it came for is over: back, and on to the next thing once it is home.
            if walk == nil, homeTask == nil { returnHome(after: 1.5) }
            return
        }
        guard let (errand, program) = wanted, awayFor == nil || awayFor == .stroll, walk == nil, mayWalk, !isOpen, !mood.isTalk,
              let ground else { return }
        let pid = CompanionWindowReader.pid(termProgram: program)
        let windows = pid == nil ? [] : CompanionWindowReader.read()
        // Typing in that very window: it waits until the keys rest (§7).
        if typedJustNow, let pid, windows.first?.pid == pid { return }
        // The window may be on another screen (§12, stage 12): its edge is looked for there, and the way is by the elevator.
        let front = pid.flatMap { CompanionWindows.front(of: $0, in: windows) }
        let there = front.flatMap { visibleFrame(at: CGPoint(x: $0.frame.midX, y: $0.frame.maxY - 1)) } ?? ground
        guard let window = front,
              let found = CompanionWindows.spot(on: window.id, near: characterFrame.minX,
                                                in: CompanionWindows.perches(windows, visible: there, side: side, sink: sink)) else {
            // Which window is the session's is not known, or there is no room on it (§5): the app's icon in the Dock
            // for a request, the project's folder on the desktop while an agent works there.
            goToAnIcon(for: errand, program: program, folders: programs.workingFolders)
            return
        }
        AppLog.info("Companion goes to a session's window: \(errand)")
        homeTask?.cancel()
        go(to: found.origin, away: errand, onto: found.perch) { [weak self] in
            guard let self else { return }
            switch errand {
            case .request:
                take(window, at: .top, stance: .standing)
                if settings.companion.knocks { play(.knock, interrupting: true) }
            case .waiting: take(window, at: .top, stance: .sitting)
            default: take(window, at: .top, stance: .typing)
            }
        }
    }

    // MARK: - The Dock, the desktop, the menu bar, the island (SPEC-companion-life §4.Г)

    /// «По значкам Dock и рабочего стола»: on, and AI Hub Bar has the Accessibility permission it needs.
    var walksIcons: Bool { settings.companion.walksIcons && CompanionIconReader.isTrusted }

    /// Switched on without the permission, it asks macOS for it — the only time it does.
    func setWalksIcons(_ on: Bool) {
        settings.companion.walksIcons = on
        if on, !CompanionIconReader.isTrusted {
            AppLog.info("Companion: icons switched on, asking for Accessibility")
            CompanionIconReader.ask()
        }
    }

    /// «В остров у чёлки»: only where the island is on.
    var hasIsland: Bool { islandOn() }
    var divesIntoIsland: Bool { settings.companion.divesIntoIsland }
    func setDivesIntoIsland(_ on: Bool) { settings.companion.divesIntoIsland = on }

    /// The whole screen it stands on, the Dock and the menu bar with it.
    private var screenFrame: CGRect? {
        (NSScreen.screens.first { $0.visibleFrame.intersects(characterFrame) } ?? NSScreen.main)?.frame
    }

    /// Sits on an icon and keeps an eye on the pointer 4 times a second: when it goes to the icons Lumen covers, it
    /// steps aside and goes home (§7).
    private func sit(on icon: CGRect, stance new: CompanionStance) {
        seat = icon
        if stance != new { stance = new }
        seatTask?.cancel()
        seatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let seat, walk == nil, !isDragging else { return }
                guard CompanionIcons.crowds(NSEvent.mouseLocation, seat: characterFrame, icon: seat) else { continue }
                AppLog.info("Companion steps aside from the icons")
                crowdedAt = .now
                returnHome(after: 0.2)
                return
            }
        }
    }

    /// The way to a seat on an icon and over `hops` more, and where the Dock's edge is to climb when it stands at a side.
    private func way(toSeat seat: CGPoint, hops: [CGPoint] = [], dockAtSide: Bool, ground: CGRect) -> CompanionWalk {
        var wall: (x: CGFloat, toward: CGFloat)?
        if dockAtSide {
            wall = seat.x + side / 2 < ground.midX ? (ground.minX, -1) : (ground.maxX, 1)
        }
        let reach = ground.minX...max(ground.minX, ground.maxX - side)
        return CompanionWalk.plan(from: characterFrame.origin, toSeat: seat, hops: hops, floor: ground.minY,
                                  gait: CompanionGait(figure: figure), wall: wall, side: side, reach: reach)
    }

    /// A stroll over the Dock's icons (§4.Г): a hop from one to the next, a sit on the last, and back. False without
    /// the permission, with too few icons on this screen or with the pointer there.
    private func strollToTheDock() -> Bool {
        guard walksIcons, Date.now.timeIntervalSince(crowdedAt) > 60, let ground, let screen = screenFrame else { return false }
        let dock = CompanionIconReader.dock().filter { screen.insetBy(dx: -2, dy: -2).contains($0.frame) }
        var run = CompanionIcons.run(of: dock, count: .random(in: 3...4), chance: .random(in: 0...1))
        guard run.count >= 2 else { return false }
        let vertical = CompanionIcons.isVertical(dock)
        let size = CGSize(width: side, height: side)
        let place = { [side, sink] (icon: CompanionIcon) in
            CompanionIcons.seat(on: icon.frame, vertical: vertical, screen: screen, side: side, sink: sink)
        }
        // From the end of the run nearer to it.
        if let first = run.first, let last = run.last,
           abs(place(last).x - characterFrame.minX) + abs(place(last).y - characterFrame.minY)
            < abs(place(first).x - characterFrame.minX) + abs(place(first).y - characterFrame.minY) {
            run.reverse()
        }
        let seats = run.map(place)
        let pointer = NSEvent.mouseLocation
        guard let last = run.last, let end = seats.last,
              !zip(run, seats).contains(where: { CompanionIcons.crowds(pointer, seat: CGRect(origin: $1, size: size), icon: $0.frame) }) else {
            return false
        }
        AppLog.info("Companion hops over \(run.count) Dock icons")
        go(to: end, away: .stroll, along: way(toSeat: seats[0], hops: Array(seats.dropFirst()), dockAtSide: vertical, ground: ground)) { [weak self] in
            guard let self else { return }
            sit(on: last.frame, stance: .sitting)
            returnHome(after: demoWalks ? 6 : .random(in: 6...12))
        }
        return true
    }

    /// A stroll to the menu bar (§4.Г): it hangs from the bar's lower edge beside AI Hub Bar's own item, and comes back.
    private func strollToTheMenuBar() -> Bool {
        guard let ground, let screen = screenFrame, let item = menuBarItem(), screen.intersects(item), ground.maxY < screen.maxY else { return false }
        let spot = CompanionIcons.spot(by: item, bottom: ground.maxY, screen: ground, side: side, drop: CompanionWindows.hangDrop)
        guard !CGRect(origin: spot, size: CGSize(width: side, height: side)).insetBy(dx: -24, dy: -24).contains(NSEvent.mouseLocation) else { return false }
        AppLog.info("Companion goes to hang under the menu bar")
        go(to: spot, away: .stroll) { [weak self] in
            guard let self else { return }
            stance = .hanging
            returnHome(after: demoWalks ? 5 : .random(in: 4...8))
        }
        return true
    }

    /// An event's walk to an icon (§5): to the Dock's icon of the session's terminal for a request, with a knock; onto
    /// the project's folder on the desktop while an agent works in it. The icons are looked for at most every 15 s.
    private func goToAnIcon(for errand: Away, program: String, folders: [URL]) {
        guard errand == .request || errand == .working, walksIcons, Date.now.timeIntervalSince(crowdedAt) > 60,
              Date.now.timeIntervalSince(iconLookAt) > 15, let ground, let screen = screenFrame else { return }
        iconLookAt = .now
        let size = CGSize(width: side, height: side)
        var found: (icon: CGRect, seat: CGPoint, atSide: Bool)?
        if errand == .request {
            let dock = CompanionIconReader.dock().filter { screen.insetBy(dx: -2, dy: -2).contains($0.frame) }
            let vertical = CompanionIcons.isVertical(dock)
            if let icon = CompanionIcons.icon(of: CompanionWindows.bundleIDs(termProgram: program), in: dock) {
                found = (icon.frame, CompanionIcons.seat(on: icon.frame, vertical: vertical, screen: screen, side: side, sink: sink), vertical)
            }
        } else {
            let desktop = CompanionIconReader.desktop().filter { screen.contains($0.frame) }
            if let icon = folders.lazy.compactMap({ CompanionIcons.icon(of: $0, in: desktop) }).first {
                let spot = CompanionIcons.seat(on: icon.frame, vertical: false, screen: screen, side: side, sink: sink)
                // Not on a folder a window covers: it would sit in the middle of that window.
                let box = CGRect(origin: spot, size: size).union(icon.frame)
                if !CompanionWindowReader.read().contains(where: { $0.frame.intersects(box) }) { found = (icon.frame, spot, false) }
            }
        }
        guard let found, !CompanionIcons.crowds(NSEvent.mouseLocation, seat: CGRect(origin: found.seat, size: size), icon: found.icon) else { return }
        AppLog.info("Companion goes to an icon: \(errand)")
        homeTask?.cancel()
        go(to: found.seat, away: errand, along: way(toSeat: found.seat, dockAtSide: found.atSide, ground: ground)) { [weak self] in
            guard let self else { return }
            sit(on: found.icon, stance: errand == .request ? .standing : .sitting)
            if errand == .request, settings.companion.knocks { play(.knock, interrupting: true) }
        }
    }

    /// The island shows an event (§4.Г): Lumen leaps up into it — once for what shows there — and jumps back out when
    /// the event has gone, or after a few seconds.
    private func updateIsland(_ notches: [CGRect]) {
        guard let screen = screenFrame, let notch = notches.first(where: { screen.insetBy(dx: -1, dy: -1).intersects($0) }) else {
            divedForThis = false
            if awayFor == .island, walk == nil { comeOut() }
            return
        }
        guard settings.companion.divesIntoIsland, !divedForThis, awayFor == nil || awayFor == .stroll, walk == nil, mayWalk,
              !isOpen, !mood.isTalk else { return }
        divedForThis = true
        AppLog.info("Companion leaps into the island")
        homeTask?.cancel()
        go(to: CompanionIcons.dive(into: notch, side: side), away: .island) { [weak self] in
            guard let self else { return }
            dived = true
            diveTask?.cancel()
            diveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.comeOut()
            }
        }
    }

    private func comeOut() {
        diveTask?.cancel()
        diveTask = nil
        guard awayFor == .island else { return }
        if dived { dived = false }
        returnHome(after: 0.6)
    }

    // MARK: - A break (SPEC-companion-life §10)

    /// The clock runs once a minute while Lumen is on screen and the reminder is on; nothing otherwise.
    private func updateBreakClock() {
        let on = panel != nil && settings.companion.breakEvery > 0
        if on, breakTask == nil {
            breakTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.checkBreak()
                    try? await Task.sleep(for: .seconds(CompanionBreakClock.checkEvery))
                }
            }
        } else if !on, breakTask != nil {
            breakTask?.cancel()
            breakTask = nil
            breakClock = CompanionBreakClock()
            if breakReminder != nil { breakReminder = nil }
        }
    }

    private func checkBreak() {
        let now = Date.now
        let due = breakClock.due(now: now, idle: Self.idleSeconds(), every: TimeInterval(settings.companion.breakEvery * 60))
        // The person went away while it showed: that was the break.
        if breakReminder != nil, breakClock.since == nil {
            breakReminder = nil
            updateMouse(at: NSEvent.mouseLocation)
        }
        // Not over their words, an event, a full-screen app, at night or during a call: it asks at the next check.
        guard due, breakReminder == nil, awayOffer == nil, !isOpen, !thinking, !listening, !voice.isSpeaking, queue.current == nil, !fullScreen,
              !settings.companion.isNight(hour: Calendar.current.component(.hour, from: now)),
              !CompanionWakeListener.otherAppUsesMicrophone() else { return }
        let minutes = breakClock.minutes(now: now)
        breakClock.reminded(now: now)
        breakReminder = minutes
        if figure == .waiter { play(.offerCup, interrupting: true) } else { play(.wave, interrupting: true) }
        AppLog.info("Companion reminds of a break after \(minutes) min of work")
        if settings.companion.speaksEvents { voice.speak(String(localized: "Пора встать и пройтись"), interrupting: false, rate: settings.companion.voiceRate) }
        updateMouse(at: NSEvent.mouseLocation)
    }

    /// «Готово»: the count starts again when the work does.
    func rested() {
        breakClock.rested()
        breakReminder = nil
        AppLog.info("Companion: the break taken")
        updateMouse(at: NSEvent.mouseLocation)
    }

    /// «Позже»: asked again in 15 minutes.
    func restLater() {
        breakClock.postpone(now: .now, every: TimeInterval(settings.companion.breakEvery * 60))
        breakReminder = nil
        AppLog.info("Companion: the break later")
        updateMouse(at: NSEvent.mouseLocation)
    }

    var breakEvery: Int { settings.companion.breakEvery }

    // MARK: - Three smaller things (SPEC-companion-acts §6)

    /// «Закрыть» on an event's bubble. Closed right after it appeared, three times a day — it asks about the kind once.
    func dismiss(_ event: NotchEvent) {
        let shownFor = shownEventAt.map { Date.now.timeIntervalSince($0) } ?? .infinity
        queue.remove(event.id)
        var habits = CompanionHabits.load(from: habitDefaults)
        let offer = habits.closed(event.kind, shownFor: shownFor, now: .now)
        habits.save(to: habitDefaults)
        if let offer, shows(event.kind) { offerHabit(offer) }
        showNext()
    }

    /// «Больше не показывать такое»: the kind gets no bubble here any more; where to bring it back is said once.
    func mute(_ event: NotchEvent) {
        hide(event.kind)
        queue.remove(event.id)
        showNext()
    }

    private func hide(_ kind: NotchEventKind) {
        let shown = settings.companion.events ?? CompanionSettings.defaultEvents(islandOn: islandOn())
        settings.companion.events = shown.filter { $0 != kind }
        AppLog.info("Companion: «\(kind.rawValue)» is not shown any more, on the person's word")
        guard !settings.companion.saidAboutMute else { return }
        settings.companion.saidAboutMute = true
        talkNote = String(localized: "«\(kind.title)» больше не показываю. Вернуть: Настройки → «Компаньон» → «Где показывать».")
        if !isOpen { toggle() }
    }

    private func offerHabit(_ offer: CompanionHabits.Offer) {
        guard habitOffer == nil, awayOffer == nil, breakReminder == nil, pending == nil else { return }
        habitOffer = offer
        AppLog.info("Companion asks once: \(offer.key)")
        updateMouse(at: NSEvent.mouseLocation)
    }

    /// «Да» or «Нет» to what it asked once.
    func answerHabit(yes: Bool) {
        guard let offer = habitOffer else { return }
        habitOffer = nil
        AppLog.info("Companion: \(offer.key) — \(yes ? "yes" : "no")")
        if yes {
            switch offer {
            case .hide(let kind): hide(kind)
            case .bubbleOnly: settings.companion.speaksAnswers = false
            }
        }
        updateMouse(at: NSEvent.mouseLocation)
    }

    /// Its voice is about to be cut off by the person. Counts only for answers read by «Отвечать голосом».
    private func noteInterrupted() {
        guard voice.isSpeaking, settings.companion.speaksAnswers, !reading else { return }
        var habits = CompanionHabits.load(from: habitDefaults)
        let offer = habits.interrupted(now: .now)
        habits.save(to: habitDefaults)
        if let offer { offerHabit(offer) }
    }

    /// «Звуки»: a short sound for a request, «ждёт ответа» and «готово» — instead of words, quiet at night and
    /// during a call, as the voice.
    private func chime(_ event: NotchEvent) {
        guard settings.companion.sounds, !settings.companion.speaksEvents, let name = CompanionSound.name(for: event.kind),
              !settings.companion.isNight(hour: Calendar.current.component(.hour, from: .now)),
              !CompanionWakeListener.otherAppUsesMicrophone() else { return }
        NSSound(named: name)?.play()
    }

    /// A whole text is being read aloud: stopping it is not «interrupted while answering».
    @ObservationIgnored private var reading = false

    /// «Прочитай»: the whole text with its voice, a piece at a time; Esc or «стоп» stops it. The text goes to the
    /// voice only. `after`: what is being said now is let finish first.
    @discardableResult
    func readAloud(_ text: String, from source: String, after: Bool = false, agreed: Bool = false) -> Bool {
        guard panel != nil, isActive(), !screenLocked else { return false }
        let pieces = CompanionReading.pieces(text)
        guard !pieces.isEmpty else { return false }
        // A long text and a voice that is paid for: asked first, with the count (SPEC-companion-acts §6).
        if !agreed, CompanionReading.asksFirst(characters: text.count, paid: settings.companion.voiceEngine.isPaid) {
            AppLog.info("Companion asks before a paid voice reads \(text.count) characters from \(source)")
            readingAsk = ReadingAsk(text: text, source: source)
            talkNote = CompanionReading.question(characters: text.count, paidBy: settings.companion.voiceEngine.title)
            dropped = nil
            if !isOpen { toggle() }
            return true
        }
        readingAsk = nil
        AppLog.info("Companion reads aloud from \(source): \(pieces.reduce(0) { $0 + $1.count }) characters in \(pieces.count) pieces")
        reading = true
        for (index, piece) in pieces.enumerated() {
            voice.speak(piece, interrupting: index == 0 && !after, rate: settings.companion.voiceRate)
        }
        let engine = settings.companion.voiceEngine
        talkNote = CompanionReading.note(characters: text.count, paidBy: engine.isPaid ? engine.title : nil)
        dropped = nil
        if !isOpen { toggle() }
        refreshMood()
        return true
    }

    /// A long text a paid voice would read, held until «Читать» or a yes; nothing is said before that.
    struct ReadingAsk: Equatable {
        var text: String
        var source: String
    }
    private(set) var readingAsk: ReadingAsk?

    /// «Читать»: the held text is read.
    func agreeToRead() {
        guard let ask = readingAsk else { return }
        readingAsk = nil
        readAloud(ask.text, from: ask.source, agreed: true)
    }

    /// «Не надо»: the held text is dropped.
    func declineToRead() {
        guard readingAsk != nil else { return }
        readingAsk = nil
        talkNote = nil
        AppLog.info("Companion: the long text is not read by the paid voice")
    }

    /// «Прочитать вслух» on a dropped text file, PDF or Word file.
    func readFile(_ url: URL) {
        guard CompanionReading.isDocument(url) else {
            guard let text = CompanionReading.text(of: url) else { return }
            readAloud(text, from: "a dropped file")
            return
        }
        // A document's words are taken out off the main thread: a long PDF takes a moment.
        Task { @MainActor [weak self] in
            let text = await Task.detached(priority: .userInitiated) { CompanionReading.document(url) }.value
            guard let self else { return }
            if let text, readAloud(text, from: "a dropped document") {
                // A Pages document gives only its preview: said, so the first page is not taken for the whole.
                if url.pathExtension.lowercased() == "pages", let note = talkNote {
                    talkNote = note + "\n" + String(localized: "Из документа Pages читается его предпросмотр — обычно только первая страница.")
                }
                return
            }
            AppLog.info("Companion: nothing to read aloud in the dropped document (\(url.pathExtension.lowercased()))")
            talkNote = String(localized: "В этом файле нет текста, который можно прочитать вслух.")
            dropped = nil
            if !isOpen { toggle() }
        }
    }

    // MARK: - «Пока вас не было» and the morning (SPEC-companion-acts §5)

    /// The clock runs while Lumen is on screen and «Рассказывает, что было без меня» is on; nothing otherwise.
    private func updateAwayClock() {
        let on = panel != nil && settings.companion.tellsAway
        if on, awayTask == nil {
            if !awayRestored {
                // The first start of this launch: the time since the person was last seen is an absence, if long.
                awayRestored = true
                let seen = seenStore.double(forKey: StorageKey.companionLastSeen)
                awayClock = CompanionAwayClock(lastSeen: seen > 0 ? Date(timeIntervalSince1970: seen) : nil, now: .now)
            }
            awayTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.checkAway()
                    try? await Task.sleep(for: .seconds(CompanionAwayClock.checkEvery))
                }
            }
        } else if !on, awayTask != nil {
            awayTask?.cancel()
            awayTask = nil
            awayClock = CompanionAwayClock()
            awayHeld = nil
            if awayOffer != nil { skipAway() }
        }
    }

    private func checkAway() {
        let now = Date.now
        let wasHere = awayClock.left == nil
        let since = awayClock.back(now: now, idle: Self.idleSeconds(), locked: screenLocked || screenAsleep)
        if awayClock.left == nil, now.timeIntervalSince(seenSaved) >= 60 {
            seenSaved = now
            seenStore.set(now.timeIntervalSince1970, forKey: StorageKey.companionLastSeen)
        }
        if wasHere, awayClock.left != nil {
            limitWhenLeft = readInputs().limitPercent
            limitsWhenLeft = readLimits()
            // Left without answering: the next return has its own.
            awayHeld = nil
            if awayOffer != nil { skipAway() }
        }
        // Not answered in three minutes: it does not hang over the work.
        if awayOffer != nil, let shown = awayShown, now.timeIntervalSince(shown) > 180 { skipAway() }
        if let since {
            let before = limitWhenLeft
            let limitsBefore = limitsWhenLeft
            Task { @MainActor [weak self] in
                guard let self else { return }
                let events = await readPast()
                let inputs = readInputs()
                var away = CompanionAway.summary(
                    events: events, since: since,
                    morning: CompanionAway.isMorning(since: since, now: now, nightTo: settings.companion.nightTo),
                    others: settings.companion.otherComputers)
                away.waiting = inputs.waiting
                away.requests = inputs.requests
                away.limitReset = CompanionAway.limitReset(before: before, now: inputs.limitPercent)
                away.resets = CompanionAway.resets(before: limitsBefore, now: readLimits())
                if away.morning {
                    away.limits = readWork().limits
                    away.queued = readQueue()
                }
                guard !away.isEmpty else {
                    AppLog.info("Companion: back after \(Int(now.timeIntervalSince(since) / 60)) min away, nothing to tell")
                    return
                }
                awayHeld = (away, now.addingTimeInterval(10 * 60))
                offerAway()
            }
        } else {
            offerAway()
        }
    }

    /// Shows what is held, unless something else has the bubble or the moment is wrong: then at the next check.
    private func offerAway() {
        guard let held = awayHeld else { return }
        let now = Date.now
        guard now < held.until else {
            awayHeld = nil
            return
        }
        guard awayOffer == nil, breakReminder == nil, pending == nil, dropped == nil, !isOpen, !thinking, !listening, !voice.isSpeaking,
              queue.current == nil, !fullScreen, !screenLocked,
              !settings.companion.isNight(hour: Calendar.current.component(.hour, from: now)),
              !CompanionWakeListener.otherAppUsesMicrophone() else { return }
        awayHeld = nil
        awayOffer = held.away
        awayShown = now
        play(.wave, interrupting: true)
        AppLog.info("Companion offers what happened while the person was away (\(held.away.morning ? "morning" : "away"), \(held.away.rows.count) kinds)")
        updateMouse(at: NSEvent.mouseLocation)
    }

    /// «Рассказать», or a yes: the telling, as one more exchange of the conversation. Aloud only when asked by voice
    /// or with «Отвечать голосом».
    func tellAway(byVoice: Bool = false, said: String? = nil) {
        guard let away = awayOffer else { return }
        awayOffer = nil
        AppLog.info("Companion tells what happened while the person was away")
        settled(said ?? away.question, away.story, aloud: byVoice || settings.companion.speaksAnswers, report: true)
    }

    /// «Не надо».
    func skipAway() {
        guard awayOffer != nil else { return }
        awayOffer = nil
        AppLog.info("Companion: the summary of the absence not wanted")
        updateMouse(at: NSEvent.mouseLocation)
    }

    func setBreakEvery(_ minutes: Int) {
        settings.companion.breakEvery = minutes
    }

    // MARK: - The demo copy (`DemoCompanion`)

    /// The demo copy's moment: the conversation open, a question being thought about, or the break reminder.
    func showDemo(talk: [CompanionExchange], moment: String, question: String) {
        guard DemoMode.isActive else { return }
        self.talk = talk
        switch moment {
        case "ask":
            // An action that waits for its «Да» (SPEC-companion-acts §2).
            let action = CompanionAction.startTask(project: "Atlas", text: question)
            pending = action
            self.talk.append(CompanionExchange(question: question, answer: action.question, at: .now))
            if !isOpen { toggle() }
        case "break":
            breakReminder = 60
        case "actions":
            // Every action in turn, a breath apart, round and round.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                while let self {
                    // «Ретро» switches channels first: each sign in turn.
                    for text in figure == .retro ? ["✓", "!", "?", "87%", FigureSign.requests(3), FigureSign.context(0.87), FigureSign.task(0.45)] : [] {
                        show(sign: text)
                        try? await Task.sleep(for: .seconds(FigureSign.duration + 0.4))
                    }
                    // «Пиксель»'s own jump first, then the rest.
                    for next in (figure == .pixel ? [FigureAction.bitJump] : []) + FigureAction.allCases {
                        AppLog.info("Demo: action \(next.rawValue)")
                        play(next, interrupting: true)
                        try? await Task.sleep(for: .seconds(next.duration + 0.6))
                    }
                }
            }
        case "walk", "windows", "icons", "ride", "tools":
            // Strolls one after another, a few seconds apart, whatever «Гуляет по экрану» says; «windows» — each to a
            // window on the screen (stage 4); «icons» — over the Dock's icons and under the menu bar in turn (stage 5);
            // «ride» — to the far end of the floor and back, by the elevator (stage 7); «tools» — onto the windows'
            // top edges, by the ladder or the grapnel (stage 8).
            demoWalks = true
            demoWindows = moment == "windows"
            demoIcons = moment == "icons"
            demoRide = moment == "ride"
            demoTools = moment == "tools"
            if demoIcons { CompanionIconReader.pretends = true }
            settings.companion.wander = .lively
            wanderTask?.cancel()
            wanderTask = nil
            updateWander()
        case "rest":
            // It just stands in a mood that lasts («Работает»), with no walks: what an hour of it costs (§11).
            settings.companion.wander = .off
            readInputs = {
                var inputs = CompanionInputs()
                inputs.running = 1
                return inputs
            }
            refreshMood()
        case "thinking":
            if !isOpen { toggle() }
            // The canned answer starts after a pause long enough to see the dots.
            let ask = askModel
            askModel = { request, partial in
                try? await Task.sleep(for: .seconds(20))
                return await ask(request, partial)
            }
            self.ask(question)
        default:
            if !isOpen { toggle() }
        }
    }

    // MARK: - Menu

    func hideForAnHour() {
        hiddenUntil = .now.addingTimeInterval(3600)
        AppLog.info("Companion hidden for an hour")
        layout()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3600))
            self?.hiddenUntil = nil
            self?.layout()
        }
    }

    func hide() {
        settings.companion.hidden = true
    }

    func setGlows(_ on: Bool) {
        settings.companion.glows = on
    }

    var figure: CompanionFigure { settings.companion.figure }

    func setFigure(_ figure: CompanionFigure) {
        settings.companion.figure = figure
    }

    func setSize(_ size: CompanionSize) {
        settings.companion.size = size
    }
}

/// The companion's content view; it takes the mouse only where `CompanionController` lets it.
final class CompanionHostingView: NSHostingView<AnyView> {
    var onDrop: ([URL]) -> Bool = { _ in false }
    /// A text let go over Lumen: read aloud (SPEC-companion-acts §6).
    var onDropText: (String) -> Bool = { _ in false }
    /// Screen point of a file drag (nil: it left) → whether it is over Lumen.
    var onDragOver: (CGPoint?) -> Bool = { _ in false }

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL, .string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func urls(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !urls(sender).isEmpty || text(sender) != nil, let window else { return [] }
        return onDragOver(window.convertPoint(toScreen: sender.draggingLocation)) ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { _ = onDragOver(nil) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard operation(sender) == .copy else { return false }
        let urls = urls(sender)
        if urls.isEmpty, let text = text(sender) { return onDropText(text) }
        return onDrop(urls)
    }

    private func text(_ sender: NSDraggingInfo) -> String? {
        sender.draggingPasteboard.string(forType: .string).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}

/// A panel above ordinary windows on every desktop that never activates the app (SPEC-companion §2).
final class CompanionPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        setAccessibilityLabel(String(localized: "Компаньон"))
    }

    /// Only while a dropped file's bubble is open: «Своя задача» is typed there.
    var takesKeys = false

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
}
