import CoreGraphics
import Foundation

// «Компаньон» (docs/specs/SPEC-companion.md): Lumen's mood, what it is made of, and where it stands on the screen.

/// One mood at a time; the most important first (SPEC-companion §3): the voice's three while the person talks to it.
enum CompanionMood: String, CaseIterable, Sendable {
    case listening, speaking, thinking, calling, waiting, stuck, sweating, hungry, eating, working, happy, bored, sleeping

    var title: String {
        switch self {
        case .listening: String(localized: "Слушает")
        case .speaking: String(localized: "Говорит")
        case .thinking: String(localized: "Думает")
        case .calling: String(localized: "Зовёт")
        case .waiting: String(localized: "Ждёт")
        case .stuck: String(localized: "Застрял?")
        case .sweating: String(localized: "Потеет")
        case .hungry: String(localized: "Голодный")
        case .eating: String(localized: "Ест")
        case .working: String(localized: "За работой")
        case .happy: String(localized: "Радуется")
        case .bored: String(localized: "Скучает")
        case .sleeping: String(localized: "Спит")
        }
    }

    /// The state colour of design D it glows with.
    var state: Design.State {
        switch self {
        case .calling, .waiting: .waiting
        case .stuck, .sweating: .stuck
        case .hungry: .error
        case .eating, .happy: .done
        case .working, .listening, .speaking, .thinking: .running
        case .bored, .sleeping: .ended
        }
    }

    /// A request or a wait: shown over a full-screen app too (SPEC-companion §2).
    var isUrgent: Bool { self == .calling || self == .waiting }

    /// The person is talking to it: it shows over a full-screen app too (§2, «called by name, it appears there too»).
    var isTalk: Bool { self == .listening || self == .speaking || self == .thinking }

    /// A mood that can last for hours: a 3D figure is drawn in short stretches with still ones between
    /// (`FigureRhythm`, SPEC-companion-life §11). The others are short or ask for the person.
    var rests: Bool {
        switch self {
        case .sleeping, .bored, .hungry, .working, .waiting, .stuck, .sweating: true
        case .listening, .speaking, .thinking, .calling, .eating, .happy: false
        }
    }

    /// How often its animation is drawn: the lasting moods slowly (SPEC-companion §7).
    var frameInterval: TimeInterval { rests ? 1.0 / 12 : 1.0 / 30 }

    static let contextFull = 0.85
    static let hungryAt = 90.0
    static let sleepAfter: TimeInterval = 10 * 60
    /// How long «Радуется» and «Ест» last.
    static let happyFor: TimeInterval = 3
    static let eatingFor: TimeInterval = 3.5
    /// How long «Потеет» lasts after its cause appeared: a full context or a full disk may stay for hours, and a mood
    /// that never ends says nothing (Oleh, 2026-12-06: «он просто стоит, дрожит»). The cause stays in the bubble.
    static let sweatingFor: TimeInterval = 2 * 60
    /// A limit that was at least this full and is now under `ateBelow` has reset: Lumen eats.
    static let ateFrom = 70.0
    static let ateBelow = 30.0

    static func resolve(_ inputs: CompanionInputs, now: Date) -> CompanionMood {
        if inputs.listening { return .listening }
        if inputs.speaking { return .speaking }
        if inputs.thinking { return .thinking }
        if inputs.requests > 0 { return .calling }
        if inputs.waiting > 0 { return .waiting }
        if inputs.stuck > 0 { return .stuck }
        if inputs.isHot, let until = inputs.sweatingUntil, until > now { return .sweating }
        if let limit = inputs.limitPercent, limit >= hungryAt { return .hungry }
        if let until = inputs.eatingUntil, until > now { return .eating }
        if inputs.running > 0 { return .working }
        if let until = inputs.happyUntil, until > now { return .happy }
        if inputs.isNight || inputs.idle >= sleepAfter { return .sleeping }
        return .bored
    }
}

/// What the mood is made of, read from the app's stores (SPEC-companion §3).
struct CompanionInputs: Equatable, Sendable {
    var requests = 0
    var waiting = 0
    var stuck = 0
    /// Sessions working plus background runs.
    var running = 0
    /// How full the fullest working session's context is, 0…1.
    var fullestContext: Double?
    /// The Mac is short of memory or disk.
    var resourcesLow = false
    /// The limit the menu bar shows, 0…100.
    var limitPercent: Double?
    /// How far through its time limit the background task furthest on is, 0…1; nil with none running.
    var taskWay: Double?
    /// Seconds since the last keyboard or mouse input.
    var idle: TimeInterval = 0
    var isNight = false
    var happyUntil: Date?
    var eatingUntil: Date?
    /// Until when «Потеет» lasts: `sweatingFor` from the moment its cause appeared.
    var sweatingUntil: Date?
    /// The voice (§5): its key is held; an answer is on its way; it is being read aloud.
    var listening = false
    var thinking = false
    var speaking = false

    /// What makes it sweat: a working session's context nearly full, or the Mac short of memory or disk.
    var isHot: Bool { (fullestContext ?? 0) >= CompanionMood.contextFull || resourcesLow }

    /// Nothing is going on that could keep Lumen awake: the idle check is worth running.
    var mayFallAsleep: Bool { requests == 0 && waiting == 0 && stuck == 0 && running == 0 && !listening && !thinking && !speaking }
}

/// Lumen's size on screen (SPEC-companion §2), before «Масштаб интерфейса».
enum CompanionSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large

    var points: CGFloat {
        switch self {
        case .small: 78
        case .medium: 100
        case .large: 134
        }
    }

    var title: String {
        switch self {
        case .small: String(localized: "Маленький")
        case .medium: String(localized: "Средний")
        case .large: String(localized: "Большой")
        }
    }
}

/// Who stands on the desktop (SPEC-companion §6): the three directions of the mock-up. Its name, voice and moods are
/// the same whichever it is.
/// Who reads Lumen's words aloud (SPEC-companion §5.2).
enum CompanionVoiceEngine: String, Codable, CaseIterable, Sendable {
    /// The best voice of macOS installed for the app's language; nothing leaves the Mac.
    case system
    /// Piper's Russian voices on this Mac, free and offline once downloaded.
    case piper
    /// Supertonic 3's voices on this Mac, in every language of the app; free and offline once downloaded.
    case supertonic
    /// Gemini's speech model with the person's Gemini key; macOS speaks when it cannot.
    case gemini
    /// OpenAI's speech model with the person's OpenAI key; macOS speaks when it cannot.
    case openai

    /// The service bills each spoken text to the person's own key.
    var isPaid: Bool { self == .gemini || self == .openai }

    var title: String {
        switch self {
        case .system: String(localized: "macOS")
        case .gemini: String(localized: "Gemini")
        case .openai: String(localized: "OpenAI")
        case .piper: String(localized: "Piper")
        case .supertonic: String(localized: "Supertonic")
        }
    }
}

enum CompanionFigure: String, Codable, CaseIterable, Sendable {
    /// The ✦ of the menu bar grown into a glass star with eyes.
    case glyph
    /// A small graphite robot whose face is a screen.
    case robot
    /// A soft glass drop that stretches and squashes.
    case drop
    /// «Искра»: a graphite capsule in 3D hovering over a light, a visor with two eyes, hands beside it.
    case spark
    /// «Бит»: a white robot in 3D with a big round head, a black visor with ring eyes, headphones and a blue tie.
    case bit
    /// «Скаут»: a white robot in 3D with a tablet in its hand, glowing discs for eyes, a light in each ear and sneakers.
    case scout
    /// «Чип»: a cheerful white-and-cyan robot in 3D with big round eyes, a smile, headphones and its hands up.
    case chip
    /// «Ретро» (SPEC-companion-life §2): from cubes — an old TV for a head with two antennas, a cream body, a backpack.
    case retro
    /// «Официант»: from cubes — floats, a wide head with a black visor, a tray with a cup, a red towel over the arm.
    case waiter
    /// «Пиксель»: from cubes — a white helmet with a dark face and two tall eyes, headphones, a dark suit.
    case pixel

    var title: String {
        switch self {
        case .glyph: String(localized: "Глиф")
        case .robot: String(localized: "Робот")
        case .drop: String(localized: "Капля")
        case .spark: String(localized: "Искра")
        case .bit: String(localized: "Бит")
        case .scout: String(localized: "Скаут")
        case .chip: String(localized: "Чип")
        case .retro: String(localized: "Ретро")
        case .waiter: String(localized: "Официант")
        case .pixel: String(localized: "Пиксель")
        }
    }

    /// Offered in «Персонаж». «Бит», «Скаут» and «Чип» are kept for later but not offered (SPEC-companion-life §13.1).
    var isOffered: Bool {
        switch self {
        case .glyph, .robot, .drop, .spark, .retro, .waiter, .pixel: true
        case .bit, .scout, .chip: false
        }
    }

    /// The figures «Персонаж» lists: the offered ones, and the chosen one if it is no longer offered, so it still shows
    /// as chosen until another is picked.
    static func choices(current: CompanionFigure) -> [CompanionFigure] {
        allCases.filter { $0.isOffered || $0 == current }
    }

    /// Built from cubes (`VoxelFigure`): drawn small and scaled up without smoothing, so the cubes stay sharp.
    /// It sits down with its laptop while an agent works: the 3D figures that stand on legs.
    var sitsToWork: Bool {
        switch self {
        case .retro, .pixel, .bit, .scout, .chip: true
        case .glyph, .robot, .drop, .spark, .waiter: false
        }
    }

    var isVoxel: Bool { self == .retro || self == .waiter || self == .pixel }

    /// Drawn in 3D by SceneKit (`Figure3D`); the others are drawn in the `Canvas`.
    var is3D: Bool {
        switch self {
        case .glyph, .robot, .drop: false
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: true
        }
    }
}

/// Where Lumen stands: the screen, the corner of its visible frame it is nearest to, and how far in from that corner.
/// Kept by corner so a screen that changes size keeps it in the same corner (SPEC-companion §2).
struct CompanionPlace: Codable, Equatable, Sendable {
    enum Corner: String, Codable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    var screen: String
    var corner: Corner
    /// From the corner inwards, in points.
    var dx: Double
    var dy: Double
}

/// The person's settings for the companion (SPEC-companion §8).
struct CompanionSettings: Codable, Equatable, Sendable {
    /// «Спрятать»: nothing on screen.
    var hidden = false
    var size: CompanionSize = .medium
    /// «Персонаж»: who stands there.
    var figure: CompanionFigure = .glyph
    /// «Свечение»: the halo in its mood's colour around it; off — only the star on the desktop.
    var glows = true
    /// Where it was put; nil — the default corner.
    var place: CompanionPlace?
    /// «Спит ночью» between these hours.
    var sleepsAtNight = true
    var nightFrom = 23
    var nightTo = 8
    /// «Учитывать другие компьютеры» (SPEC-companion §3): linked computers' sessions, requests and tasks count too.
    var otherComputers = true
    /// A file or folder dropped on Lumen opens the profile's AI commands for it (SPEC-companion §4).
    var fileDrop = true
    /// «Рассказывать AI о сессиях» (SPEC-companion §5.2): the summary of the work goes with a question.
    var tellsAboutWork = true
    /// The island's events that get a bubble here (SPEC-companion §3.1); nil — the default, which depends on whether
    /// the island is on (`defaultEvents`). An event left out still changes the mood.
    var events: [NotchEventKind]?
    /// «Отвечать голосом» (§5.2): answers are read aloud, the first sentences. Off until switched on.
    var speaksAnswers = false
    /// «Озвучивать события» (§5.2): the events that get a bubble here are said too — a request by its tool's name.
    var speaksEvents = false
    /// «Говорить, удерживая клавишу» (§5.1): the microphone and on-device recognition while the key is held.
    var talksByKey = false
    var talkKey: CompanionTalkKey = .controlOptionSpace
    /// Who answers (§5.2): «Автоматически» — Claude Code, else the Anthropic key.
    var service: CompanionTalk.Service = .auto
    /// Claude's model for Claude Code and the Anthropic API.
    var model: CompanionTalk.Model = .quick
    /// «Характер» (§5.2): the person's words about its manner, added to its instructions.
    var character = ""
    /// The voice's speed: 1 — the system's usual.
    var voiceRate = 1.0
    /// «Говорить моим голосом» (§5.2): the person's Personal Voice of macOS, when they made one and allowed it.
    var personalVoice = false
    /// Who speaks: the voice of macOS until the person picks another.
    var voiceEngine: CompanionVoiceEngine = .system
    /// OpenAI's voice when that is the one speaking.
    var openAIVoice = CompanionCloudSpeech.defaultVoice
    /// Gemini's voice when that is the one speaking.
    var geminiVoice = CompanionGeminiSpeech.defaultVoice
    /// Piper's voice when that is the one speaking.
    var piperVoice = CompanionPiper.defaultVoice
    /// Supertonic's voice when that is the one speaking.
    var supertonicVoice = CompanionPiper.defaultSupertonicVoice
    /// Its name (§5.1); nil — «Люмен» in the app's language.
    var name: String?
    /// «Откликаться на имя» (§5.1): the microphone listens for the name on the device. Off until switched on.
    var answersToName = false
    /// «Продолжать разговор без имени» (SPEC-companion-life §8): after answering a spoken question it listens for the
    /// next one without its name for `followUpSeconds`.
    var followsUp = true
    var followUpSeconds = 8
    /// «Выполнять команды» (SPEC-companion-acts §2): the app's own actions from the person's phrase, what changes
    /// something only after a «Да».
    var acts: CompanionActs = .confirm
    /// «Без вопроса»: the kinds of action (`CompanionAction.askable`) done without the «Да».
    var freeActs: Set<String> = []
    /// «Помнить» (SPEC-companion-acts §4): the facts it was asked to keep go with a question, and it may keep new ones.
    var remembers = true
    /// «Знать то, что помнит Claude Code» (§4, §9.4): on from the start. Read on this Mac, sent only to Claude.
    var knowsClaudeNotes = true
    /// «Давать заметки Claude Code и другим сервисам» (§4): off — the notes go only to Claude Code or the Anthropic
    /// API, where they already are. On is the person's own yes for whichever service answers.
    var notesToOthers = false
    /// «Хранить разговоры» (SPEC-companion §5.2, Oleh 2026-12-07: «В «Журнал», как в спеке»): each question and answer
    /// goes to «Журнал», which the phone and Telegram `/journal` read; earlier talks then go with a question. Off.
    var keepsTalks = false
    /// «Искать в интернете» (SPEC-companion-acts §3, §9.2): on from the start. The service that answers searches.
    var searchesWeb = true
    /// «Смотреть на экран, когда прошу» (SPEC-companion-acts §7): one picture for one question, never by itself.
    var seesScreen = true
    /// «Запросы и ожидание — только у компаньона» (SPEC-companion §3.1, SPEC-notch §4): while it is seen and shows
    /// the kind, the system notification of a request or a wait does not come.
    var replacesNotifications = false
    /// «Запускать быстрые команды» (SPEC-companion-acts §7): a shortcut by its name, after a «Да».
    var runsShortcuts = true
    /// The shortcuts run without the «Да», by name.
    var freeShortcuts: Set<String> = []
    /// The first answer that searched has said what goes out.
    var saidAboutWeb = false
    /// «Больше не показывать такое» was pressed once: where to bring a kind back has been said.
    var saidAboutMute = false
    /// «Звуки» (SPEC-companion-acts §6): a short sound for a request, «ждёт ответа» and «готово».
    var sounds = false
    /// «Напоминать о перерыве» (SPEC-companion-life §10): every this many minutes of work; 0 — off.
    var breakEvery = 60
    /// «Гуляет по экрану» (SPEC-companion-life §10, §13.2): by default by itself too, now and then.
    var wander: CompanionWander = .lively
    var pace: CompanionWalkPace = .sometimes
    /// «Возвращаться на место»: after a walk it goes back to where the person put it; off — it stays where it ended.
    var returnsHome = true
    /// «Не мешать, когда печатаю»: while the person types a lot it sits in the corner and starts no walk.
    var quietWhileTyping = true
    /// «Спокойно при фокусировании» (§12, stage 11): no walk of its own while a Focus is on in macOS. Off until the
    /// person switches it on — macOS asks its permission then (`CompanionFocusReader`).
    var calmInFocus = false
    /// «По окнам» (§4.В): it climbs other apps' windows, sits on their top edges, hangs under them, peeks from behind.
    var walksWindows = true
    /// «Ходит к окну, которое ждёт» (§5): to the window of the session that asks, waits or works.
    var goesToWindows = true
    /// «По значкам Dock и рабочего стола» (§4.Г): it hops over the Dock's icons and sits on them, on a project's folder
    /// on the desktop — only while AI Hub Bar has the Accessibility permission.
    var walksIcons = true
    /// «В остров у чёлки» (§4.Г): it leaps into the island when an event shows there and jumps back out.
    var divesIntoIsland = true
    /// The little things, each on by default.
    var knocks = true
    var drawsOnGlass = true
    var followsPointer = true
    var givesHighFive = true
    var wavesBack = true
    /// «Рассказывает, что было без меня» (SPEC-companion-acts §5): offers a summary after a long absence and in the morning.
    var tellsAway = true
    /// «Жесты при разговоре» (§8).
    var gestures = true

    /// How long it may wait for a follow-up, and how often it may remind of a break.
    static let followUpChoices = [5, 8, 15]
    static let breakChoices = [0, 60, 90, 120]

    init() {}

    /// The name it answers to and calls itself.
    var displayName: String { CompanionWake.name(name) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CompanionSettings()
        hidden = (try? c.decodeIfPresent(Bool.self, forKey: .hidden)) ?? defaults.hidden
        size = (try? c.decodeIfPresent(CompanionSize.self, forKey: .size)) ?? defaults.size
        figure = (try? c.decodeIfPresent(CompanionFigure.self, forKey: .figure)) ?? defaults.figure
        glows = (try? c.decodeIfPresent(Bool.self, forKey: .glows)) ?? defaults.glows
        place = (try? c.decodeIfPresent(CompanionPlace.self, forKey: .place)) ?? nil
        sleepsAtNight = (try? c.decodeIfPresent(Bool.self, forKey: .sleepsAtNight)) ?? defaults.sleepsAtNight
        nightFrom = (try? c.decodeIfPresent(Int.self, forKey: .nightFrom)) ?? defaults.nightFrom
        nightTo = (try? c.decodeIfPresent(Int.self, forKey: .nightTo)) ?? defaults.nightTo
        otherComputers = (try? c.decodeIfPresent(Bool.self, forKey: .otherComputers)) ?? defaults.otherComputers
        fileDrop = (try? c.decodeIfPresent(Bool.self, forKey: .fileDrop)) ?? defaults.fileDrop
        tellsAboutWork = (try? c.decodeIfPresent(Bool.self, forKey: .tellsAboutWork)) ?? defaults.tellsAboutWork
        speaksAnswers = (try? c.decodeIfPresent(Bool.self, forKey: .speaksAnswers)) ?? defaults.speaksAnswers
        speaksEvents = (try? c.decodeIfPresent(Bool.self, forKey: .speaksEvents)) ?? defaults.speaksEvents
        talksByKey = (try? c.decodeIfPresent(Bool.self, forKey: .talksByKey)) ?? defaults.talksByKey
        personalVoice = (try? c.decodeIfPresent(Bool.self, forKey: .personalVoice)) ?? defaults.personalVoice
        talkKey = (try? c.decodeIfPresent(CompanionTalkKey.self, forKey: .talkKey)) ?? defaults.talkKey
        service = (try? c.decodeIfPresent(CompanionTalk.Service.self, forKey: .service)) ?? defaults.service
        model = (try? c.decodeIfPresent(CompanionTalk.Model.self, forKey: .model)) ?? defaults.model
        character = (try? c.decodeIfPresent(String.self, forKey: .character)) ?? defaults.character
        voiceRate = min(max((try? c.decodeIfPresent(Double.self, forKey: .voiceRate)) ?? defaults.voiceRate, 0.6), 1.6)
        voiceEngine = (try? c.decodeIfPresent(CompanionVoiceEngine.self, forKey: .voiceEngine)) ?? defaults.voiceEngine
        openAIVoice = CompanionCloudSpeech.voice((try? c.decodeIfPresent(String.self, forKey: .openAIVoice)) ?? defaults.openAIVoice)
        geminiVoice = CompanionGeminiSpeech.voice((try? c.decodeIfPresent(String.self, forKey: .geminiVoice)) ?? defaults.geminiVoice)
        piperVoice = CompanionPiper.voice((try? c.decodeIfPresent(String.self, forKey: .piperVoice)) ?? defaults.piperVoice).id
        supertonicVoice = CompanionPiper.supertonicVoice((try? c.decodeIfPresent(String.self, forKey: .supertonicVoice)) ?? defaults.supertonicVoice).id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        answersToName = (try? c.decodeIfPresent(Bool.self, forKey: .answersToName)) ?? defaults.answersToName
        followsUp = (try? c.decodeIfPresent(Bool.self, forKey: .followsUp)) ?? defaults.followsUp
        acts = (try? c.decodeIfPresent(CompanionActs.self, forKey: .acts)) ?? defaults.acts
        searchesWeb = (try? c.decodeIfPresent(Bool.self, forKey: .searchesWeb)) ?? defaults.searchesWeb
        seesScreen = (try? c.decodeIfPresent(Bool.self, forKey: .seesScreen)) ?? defaults.seesScreen
        replacesNotifications = (try? c.decodeIfPresent(Bool.self, forKey: .replacesNotifications)) ?? defaults.replacesNotifications
        runsShortcuts = (try? c.decodeIfPresent(Bool.self, forKey: .runsShortcuts)) ?? defaults.runsShortcuts
        freeShortcuts = (try? c.decodeIfPresent(Set<String>.self, forKey: .freeShortcuts)) ?? []
        remembers = (try? c.decodeIfPresent(Bool.self, forKey: .remembers)) ?? defaults.remembers
        knowsClaudeNotes = (try? c.decodeIfPresent(Bool.self, forKey: .knowsClaudeNotes)) ?? defaults.knowsClaudeNotes
        notesToOthers = (try? c.decodeIfPresent(Bool.self, forKey: .notesToOthers)) ?? defaults.notesToOthers
        keepsTalks = (try? c.decodeIfPresent(Bool.self, forKey: .keepsTalks)) ?? defaults.keepsTalks
        saidAboutWeb = (try? c.decodeIfPresent(Bool.self, forKey: .saidAboutWeb)) ?? defaults.saidAboutWeb
        saidAboutMute = (try? c.decodeIfPresent(Bool.self, forKey: .saidAboutMute)) ?? defaults.saidAboutMute
        sounds = (try? c.decodeIfPresent(Bool.self, forKey: .sounds)) ?? defaults.sounds
        freeActs = ((try? c.decodeIfPresent(Set<String>.self, forKey: .freeActs)) ?? []).intersection(CompanionAction.askable)
        let seconds = (try? c.decodeIfPresent(Int.self, forKey: .followUpSeconds)) ?? defaults.followUpSeconds
        followUpSeconds = Self.followUpChoices.contains(seconds) ? seconds : defaults.followUpSeconds
        let every = (try? c.decodeIfPresent(Int.self, forKey: .breakEvery)) ?? defaults.breakEvery
        breakEvery = Self.breakChoices.contains(every) ? every : defaults.breakEvery
        wander = (try? c.decodeIfPresent(CompanionWander.self, forKey: .wander)) ?? defaults.wander
        pace = (try? c.decodeIfPresent(CompanionWalkPace.self, forKey: .pace)) ?? defaults.pace
        returnsHome = (try? c.decodeIfPresent(Bool.self, forKey: .returnsHome)) ?? defaults.returnsHome
        quietWhileTyping = (try? c.decodeIfPresent(Bool.self, forKey: .quietWhileTyping)) ?? defaults.quietWhileTyping
        calmInFocus = (try? c.decodeIfPresent(Bool.self, forKey: .calmInFocus)) ?? defaults.calmInFocus
        walksWindows = (try? c.decodeIfPresent(Bool.self, forKey: .walksWindows)) ?? defaults.walksWindows
        goesToWindows = (try? c.decodeIfPresent(Bool.self, forKey: .goesToWindows)) ?? defaults.goesToWindows
        walksIcons = (try? c.decodeIfPresent(Bool.self, forKey: .walksIcons)) ?? defaults.walksIcons
        divesIntoIsland = (try? c.decodeIfPresent(Bool.self, forKey: .divesIntoIsland)) ?? defaults.divesIntoIsland
        knocks = (try? c.decodeIfPresent(Bool.self, forKey: .knocks)) ?? defaults.knocks
        drawsOnGlass = (try? c.decodeIfPresent(Bool.self, forKey: .drawsOnGlass)) ?? defaults.drawsOnGlass
        followsPointer = (try? c.decodeIfPresent(Bool.self, forKey: .followsPointer)) ?? defaults.followsPointer
        givesHighFive = (try? c.decodeIfPresent(Bool.self, forKey: .givesHighFive)) ?? defaults.givesHighFive
        wavesBack = (try? c.decodeIfPresent(Bool.self, forKey: .wavesBack)) ?? defaults.wavesBack
        tellsAway = (try? c.decodeIfPresent(Bool.self, forKey: .tellsAway)) ?? defaults.tellsAway
        gestures = (try? c.decodeIfPresent(Bool.self, forKey: .gestures)) ?? defaults.gestures
        // Kinds from a newer version are skipped rather than dropping the whole list.
        events = (try? c.decodeIfPresent([String].self, forKey: .events))?.compactMap(NotchEventKind.init(rawValue:))
    }

    /// With the island on, requests and waits show in both and the rest only in the island; without it, everything the
    /// island would show by default shows here (SPEC-companion §3.1).
    static func defaultEvents(islandOn: Bool) -> [NotchEventKind] {
        islandOn ? [.request, .waiting] : NotchEventKind.defaultOn
    }

    func shows(_ kind: NotchEventKind, islandOn: Bool) -> Bool {
        (events ?? Self.defaultEvents(islandOn: islandOn)).contains(kind)
    }

    /// Whether the system notification of this kind is left out: the switch is on, it is a request or a wait, the
    /// companion shows that kind and is seen on screen now.
    func replaces(_ kind: NotchEventKind, islandOn: Bool, seen: Bool) -> Bool {
        replacesNotifications && seen && [.request, .waiting].contains(kind) && shows(kind, islandOn: islandOn)
    }

    /// The night hours, across midnight too (23 → 8).
    func isNight(hour: Int) -> Bool {
        guard sleepsAtNight, nightFrom != nightTo else { return false }
        return nightFrom < nightTo ? (nightFrom..<nightTo).contains(hour) : hour >= nightFrom || hour < nightTo
    }
}

/// «Где показывать» one kind of event (SPEC-companion §3.1): one choice over two settings, the island's
/// `NotchSettings.events` and the companion's `CompanionSettings.events`, so it reads the same from either module.
enum CompanionEventPlace: String, CaseIterable, Sendable {
    case island, companion, both, nowhere

    init(island: Bool, companion: Bool) {
        self = switch (island, companion) {
        case (true, true): .both
        case (true, false): .island
        case (false, true): .companion
        case (false, false): .nowhere
        }
    }

    var inIsland: Bool { self == .island || self == .both }
    var atCompanion: Bool { self == .companion || self == .both }

    var title: String {
        switch self {
        case .island: String(localized: "В острове")
        case .companion: String(localized: "У компаньона")
        case .both: String(localized: "И там и там")
        case .nowhere: String(localized: "Нигде")
        }
    }

    /// The place of `kind` now.
    static func of(_ kind: NotchEventKind, notch: NotchSettings, companion: CompanionSettings, islandOn: Bool) -> Self {
        Self(island: notch.events.contains(kind), companion: companion.shows(kind, islandOn: islandOn))
    }

    /// Puts `kind` here: both lists change, the companion's taken from its default first, each kept in the kinds' order.
    func apply(to kind: NotchEventKind, notch: inout NotchSettings, companion: inout CompanionSettings, islandOn: Bool) {
        let shown = companion.events ?? CompanionSettings.defaultEvents(islandOn: islandOn)
        notch.events = NotchEventKind.allCases.filter { $0 == kind ? inIsland : notch.events.contains($0) }
        companion.events = NotchEventKind.allCases.filter { $0 == kind ? atCompanion : shown.contains($0) }
    }
}

/// Lumen's frame on the screens, from a place and back (SPEC-companion §2). Pure, for the tests.
enum CompanionPlacement {
    struct Screen: Equatable, Sendable {
        var name: String
        /// The visible frame: without the menu bar and the Dock.
        var visible: CGRect
    }

    /// How far from the corner it stands by default: the bottom right of the main screen, above the Dock.
    static let margin: CGFloat = 24

    /// The character's frame. Its screen gone — the same corner of the main (first) screen; always kept inside.
    static func frame(for place: CompanionPlace?, side: CGFloat, screens: [Screen]) -> CGRect? {
        guard let main = screens.first else { return nil }
        let place = place ?? CompanionPlace(screen: main.name, corner: .bottomRight, dx: margin, dy: margin)
        let visible = (screens.first { $0.name == place.screen } ?? main).visible
        let x = switch place.corner {
        case .topLeft, .bottomLeft: visible.minX + place.dx
        case .topRight, .bottomRight: visible.maxX - place.dx - side
        }
        let y = switch place.corner {
        case .bottomLeft, .bottomRight: visible.minY + place.dy
        case .topLeft, .topRight: visible.maxY - place.dy - side
        }
        return clamp(CGRect(x: x, y: y, width: side, height: side), to: visible)
    }

    /// The place of a frame where it was dropped: the screen under its middle (else the nearest), its nearest corner.
    static func place(of frame: CGRect, screens: [Screen]) -> CompanionPlace? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = screens.first(where: { $0.visible.contains(center) })
            ?? screens.min(by: { distance(center, $0.visible) < distance(center, $1.visible) }) else { return nil }
        let frame = clamp(frame, to: screen.visible)
        let visible = screen.visible
        let left = frame.midX < visible.midX, bottom = frame.midY < visible.midY
        let corner: CompanionPlace.Corner = switch (left, bottom) {
        case (true, true): .bottomLeft
        case (false, true): .bottomRight
        case (true, false): .topLeft
        case (false, false): .topRight
        }
        let dx = left ? frame.minX - visible.minX : visible.maxX - frame.maxX
        let dy = bottom ? frame.minY - visible.minY : visible.maxY - frame.maxY
        return CompanionPlace(screen: screen.name, corner: corner, dx: Double(dx.rounded()), dy: Double(dy.rounded()))
    }

    static func clamp(_ frame: CGRect, to visible: CGRect) -> CGRect {
        var frame = frame
        frame.origin.x = min(max(frame.minX, visible.minX), max(visible.maxX - frame.width, visible.minX))
        frame.origin.y = min(max(frame.minY, visible.minY), max(visible.maxY - frame.height, visible.minY))
        return frame
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// The window around the character: `margin` on every side for its halo, room for the bubble above it (below it
    /// near the top of the screen), as wide as the bubble and kept on the screen. Returns the window's frame and the
    /// character's origin inside it.
    static func window(around character: CGRect, visible: CGRect, bubble: CGSize, margin: CGFloat = 0)
        -> (frame: CGRect, character: CGPoint, bubbleBelow: Bool) {
        let width = max(bubble.width, character.width + 2 * margin)
        let height = character.height + 2 * margin + bubble.height
        let below = character.maxY + bubble.height > visible.maxY
        var x = character.midX - width / 2
        x = min(max(x, visible.minX), max(visible.maxX - width, visible.minX))
        // The character itself may stand past the visible frame — on a Dock icon at the screen's side: the window
        // goes there with it.
        if character.minX < visible.minX { x = min(x, character.minX - margin) }
        if character.maxX > visible.maxX { x = max(x, character.maxX + margin - width) }
        let y = below ? character.minY - margin - bubble.height : character.minY - margin
        let frame = CGRect(x: x, y: y, width: width, height: height)
        // Inside the window, y from the top (SwiftUI's way).
        let inside = CGPoint(x: character.minX - x, y: below ? margin : bubble.height + margin)
        return (frame, inside, below)
    }
}
