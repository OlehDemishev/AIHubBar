import AVFoundation
import CoreAudio
import Observation
import Speech

/// «Откликаться на имя» (SPEC-companion §5.1): while it is wanted, the microphone stays open and speech is recognized on
/// the device only — by `SpeechAnalyzer` with `DictationTranscriber` on macOS 26 and later (its model downloaded by the
/// system once if missing), else by `SFSpeechRecognizer` — restarted every `CompanionWake.restartEvery` so nothing heard
/// piles up. When the name is heard, the phrase after it is taken until a pause and handed on; nothing heard before the
/// name leaves this class. It steps aside while another app uses the microphone (a call). After an answer it may take
/// one phrase without the name (`followUp(for:)`, SPEC-companion-life §8).
@MainActor
@Observable
final class CompanionWakeListener {
    /// The microphone is open, waiting for the name.
    private(set) var isOn = false
    /// The name was heard: the phrase after it is being taken.
    private(set) var isAwake = false
    /// The phrase after the name so far.
    private(set) var phrase = ""
    /// A follow-up is asked for or being waited for: the phrase needs no name.
    private(set) var awaitsFollowUp = false

    /// The name was heard.
    @ObservationIgnored var onWake: () -> Void = {}
    /// The phrase after the name, at the pause.
    @ObservationIgnored var onPhrase: (String) -> Void = { _ in }
    /// «<name>, стоп».
    @ObservationIgnored var onStop: () -> Void = {}
    /// The name and then nothing: back to its mood.
    @ObservationIgnored var onGiveUp: () -> Void = {}

    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var name = ""
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let box = RoundBox()
    @ObservationIgnored private var recognizer: Recognizer?
    /// The recognizer is being chosen (an async step, a model maybe downloaded): `start` waits for it.
    @ObservationIgnored private var choosing = false
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var roundStarted = Date.distantPast
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored private var callTask: Task<Void, Never>?
    /// The name and nothing after it, or a follow-up and nothing at all, gives up at this time.
    @ObservationIgnored private var giveUpAt: Date?
    /// How long a follow-up asked for before the microphone opened waits once it is open.
    @ObservationIgnored private var followFor: TimeInterval?
    /// The current wake was a follow-up: any phrase counts.
    @ObservationIgnored private var following = false
    /// Another app has the microphone: listening waits.
    @ObservationIgnored private var busy = false

    /// Starts or stops listening; the name is what it waits for.
    func update(wanted: Bool, name: String) {
        self.name = name
        guard wanted != self.wanted else { return }
        self.wanted = wanted
        if wanted {
            watchCalls()
            start()
        } else {
            callTask?.cancel()
            callTask = nil
            stop()
            // The older recognizer is chosen again next time: `SpeechAnalyzer`'s model may have been downloaded meanwhile.
            // The analyzer is kept, so listening again after its own voice starts at once.
            if case .recognizer = recognizer { recognizer = nil }
        }
    }

    /// After an answer: the next phrase is taken without the name, for `seconds` from when the microphone is open; nothing
    /// said by then — `onGiveUp`. The caller keeps listening wanted while `awaitsFollowUp`.
    func followUp(for seconds: TimeInterval) {
        followFor = seconds
        awaitsFollowUp = true
        if engine != nil { beginFollowUp() }
    }

    /// Esc, a click away: the follow-up is not waited for any more.
    func cancelFollowUp() {
        followFor = nil
        guard awaitsFollowUp else { return }
        awaitsFollowUp = false
        guard following else { return }
        pauseTask?.cancel()
        pauseTask = nil
        following = false
        isAwake = false
        phrase = ""
        listen()
    }

    private func beginFollowUp() {
        guard let seconds = followFor else { return }
        followFor = nil
        pauseTask?.cancel()
        listen()
        following = true
        isAwake = true
        phrase = ""
        giveUpAt = .now.addingTimeInterval(seconds)
        AppLog.info("Companion waits \(Int(seconds)) s for a follow-up")
        waitForPause()
    }

    private func start() {
        guard wanted, !busy, engine == nil, !choosing else { return }
        if let recognizer {
            open(recognizer)
            return
        }
        choosing = true
        Task { @MainActor [weak self] in
            let chosen = await Self.recognizer(for: Locale(identifier: CompanionVoice.language))
            guard let self else { return }
            choosing = false
            guard let chosen else {
                AppLog.info("Companion: no on-device recognition for \(CompanionVoice.language), not listening for the name")
                return
            }
            recognizer = chosen
            open(chosen)
        }
    }

    /// The microphone open and the first round started.
    private func open(_ recognizer: Recognizer) {
        guard wanted, !busy, engine == nil else { return }
        let engine = AVAudioEngine()
        guard WakeAudio.hasInput(engine) else {
            AppLog.info("Companion: no sound from the microphone, not listening for the name")
            return
        }
        Self.tap(engine, into: box)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            AppLog.error("Companion: the microphone did not start for the name: \(error.localizedDescription)")
            return
        }
        self.engine = engine
        isOn = true
        AppLog.info("Companion listening\(followFor == nil ? " for its name" : "") (\(recognizer.title))")
        listen()
        if followFor != nil { beginFollowUp() }
        restartTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CompanionWake.restartEvery))
                guard !Task.isCancelled, let self else { return }
                // Not in the middle of a phrase.
                if !isAwake { listen() }
            }
        }
    }

    private func stop() {
        restartTask?.cancel()
        restartTask = nil
        pauseTask?.cancel()
        pauseTask = nil
        endTask()
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        if isAwake { isAwake = false }
        phrase = ""
        following = false
        followFor = nil
        if awaitsFollowUp { awaitsFollowUp = false }
        if isOn {
            isOn = false
            AppLog.info("Companion stopped listening for its name")
        }
    }

    /// A fresh recognition: what the previous one heard is dropped.
    private func listen() {
        endTask()
        guard let recognizer, engine != nil else { return }
        round += 1
        roundStarted = .now
        let round = round
        let handler: @Sendable (String?, Bool) -> Void = { [weak self] text, done in
            Task { @MainActor in self?.heard(text, done: done, round: round) }
        }
        box.set(recognizer.round(name: name, handler))
    }

    private func endTask() {
        box.set(nil)?.end()
    }

    private func heard(_ text: String?, done: Bool, round: Int) {
        guard round == self.round, isOn else { return }
        // A follow-up needs no name; said with it, what comes after the name.
        let after = text.flatMap { CompanionWake.phrase(after: name, in: $0) ?? (following ? CompanionWake.trimmed($0) : nil) }
        if let after {
            if !isAwake {
                isAwake = true
                giveUpAt = .now.addingTimeInterval(CompanionWake.giveUpAfter)
                AppLog.info("Companion heard its name")
                onWake()
            }
            if after != phrase { phrase = after }
            // «Стоп», «спасибо»… are read at the pause, not as soon as heard: «всё понятно, а…» goes on.
            waitForPause()
        }
        // The recognizer ended by itself (an error or its own limit): start again — after a breath when it failed at once,
        // so a recognizer that can't start doesn't spin.
        if done, !isAwake {
            if Date.now.timeIntervalSince(roundStarted) >= CompanionWake.quickFailure {
                listen()
            } else {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(CompanionWake.quickFailure))
                    guard let self, self.round == round, !isAwake else { return }
                    listen()
                }
            }
        }
    }

    /// The phrase ends when nothing new is heard for `CompanionWake.pause`; the name with nothing after it gives up after
    /// `CompanionWake.giveUpAfter`.
    private func waitForPause() {
        pauseTask?.cancel()
        let waited = phrase.isEmpty ? max((giveUpAt ?? .now).timeIntervalSinceNow, CompanionWake.pause) : CompanionWake.pause
        pauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(waited))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            finish(stop: CompanionWake.isStop(phrase))
        }
    }

    private func finish(stop: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        let said = phrase
        let followed = following
        isAwake = false
        phrase = ""
        following = false
        awaitsFollowUp = false
        listen()
        if stop {
            AppLog.info("Companion told to stop")
            onStop()
        } else if said.isEmpty {
            AppLog.info(followed ? "Companion: no follow-up" : "Companion: the name and nothing after it")
            onGiveUp()
        } else {
            onPhrase(said)
        }
    }

    // MARK: - Calls (§5.1: not listening while another app uses the microphone)

    private func watchCalls() {
        callTask?.cancel()
        callTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = Self.otherAppUsesMicrophone()
                if now != busy {
                    busy = now
                    AppLog.info(now ? "Companion: another app uses the microphone, not listening" : "Companion: the microphone is free again")
                    if now { stop() } else { start() }
                }
                try? await Task.sleep(for: .seconds(CompanionWake.callCheckEvery))
            }
        }
    }

    /// Whether a process other than this app records from an input device (macOS 14.2 and later; false before).
    static func otherAppUsesMicrophone() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes) == noErr else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return processes.contains { process in
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var input = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &input, 0, nil, &runningSize, &running) == noErr, running != 0 else { return false }
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr else { return false }
            return pid != own
        }
    }

    // MARK: - The recognizer (§5.1: `SpeechAnalyzer` on macOS 26 and later)

    /// What recognizes speech here: chosen once per listening, then a fresh round each `listen()`.
    private enum Recognizer {
        case recognizer(SFSpeechRecognizer)
        /// `SpeechAnalyzer` with `DictationTranscriber` (`SpeechTranscriber` has no Russian, Ukrainian or Polish).
        case analyzer(locale: Locale, format: AVAudioFormat)

        var title: String {
            switch self {
            case .recognizer: "SFSpeechRecognizer"
            case .analyzer(let locale, _): "SpeechAnalyzer, \(locale.identifier)"
            }
        }

        func round(name: String, _ handler: @escaping @Sendable (String?, Bool) -> Void) -> any WakeRound {
            switch self {
            case .recognizer(let recognizer):
                return RecognizerRound(recognizer, name: name, handler)
            case let .analyzer(locale, format):
                guard #available(macOS 26, *) else { fatalError("SpeechAnalyzer chosen before macOS 26") }
                return AnalyzerRound(locale: locale, format: format, name: name, handler)
            }
        }
    }

    /// `SpeechAnalyzer` when this Mac has it for the language (its model asked for once), else `SFSpeechRecognizer` on the
    /// device; nil — no recognition without the internet for this language.
    private static func recognizer(for language: Locale) async -> Recognizer? {
        if #available(macOS 26, *), let analyzer = await analyzer(for: language) { return analyzer }
        guard let recognizer = SFSpeechRecognizer(locale: language), recognizer.supportsOnDeviceRecognition else { return nil }
        return .recognizer(recognizer)
    }

    @available(macOS 26, *)
    private static func analyzer(for language: Locale) async -> Recognizer? {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: language) else { return nil }
        let transcriber = AnalyzerRound.transcriber(locale)
        if !(await DictationTranscriber.installedLocales).contains(where: { $0.identifier == locale.identifier }) {
            do {
                AppLog.info("Companion: asking the system for the speech model of \(locale.identifier)")
                try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
            } catch {
                AppLog.info("Companion: no speech model for \(locale.identifier) (\(error.localizedDescription)), the older recognizer listens")
                return nil
            }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        return .analyzer(locale: locale, format: format)
    }

    // MARK: - Off the main actor

    /// The tap runs on the audio thread and feeds whichever round is current.
    private nonisolated static func tap(_ engine: AVAudioEngine, into box: RoundBox) {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            box.append(buffer)
        }
    }
}

/// One round of listening, fed with the microphone's buffers on the audio thread; `end` drops what it heard.
private protocol WakeRound: AnyObject, Sendable {
    func append(_ buffer: AVAudioPCMBuffer)
    func end()
}

/// The current round, swapped on the main actor and fed on the audio thread.
private final class RoundBox: @unchecked Sendable {
    private let lock = NSLock()
    private var round: (any WakeRound)?

    /// Puts a new round in; returns the one it replaced.
    @discardableResult
    func set(_ new: (any WakeRound)?) -> (any WakeRound)? {
        lock.withLock {
            let old = round
            round = new
            return old
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { round }?.append(buffer)
    }
}

/// A round of `SFSpeechRecognizer` (macOS 14–15, or a language `SpeechAnalyzer` has no model for).
private final class RecognizerRound: WakeRound, @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?

    init(_ recognizer: SFSpeechRecognizer, name: String, _ handler: @escaping @Sendable (String?, Bool) -> Void) {
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = [name]
        request.taskHint = .search
        task = recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }

    func end() {
        task?.cancel()
        request.endAudio()
    }
}

/// A round of `SpeechAnalyzer`: the microphone's buffers converted to the transcriber's format, the name given as a
/// contextual string, the text so far (finalized and still guessed) handed on as it grows.
@available(macOS 26, *)
private final class AnalyzerRound: WakeRound, @unchecked Sendable {
    private let lock = NSLock()
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var task: Task<Void, Never>?

    static func transcriber(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [],
                             reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
    }

    init(locale: Locale, format: AVAudioFormat, name: String, _ handler: @escaping @Sendable (String?, Bool) -> Void) {
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.input = input
        self.format = format
        let transcriber = Self.transcriber(locale)
        task = Task.detached(priority: .userInitiated) {
            // Kept loaded between rounds: a round starts every `CompanionWake.restartEvery`.
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
            do {
                let context = AnalysisContext()
                context.contextualStrings = [.general: [name]]
                try await analyzer.setContext(context)
                try await analyzer.start(inputSequence: stream)
                var transcript = CompanionWake.Transcript()
                for try await result in transcriber.results {
                    handler(transcript.take(String(result.text.characters), final: result.isFinal), false)
                }
                handler(nil, true)
            } catch {
                // Ended by `end()`, or the analyzer stopped by itself: the listener starts a new round if it was not asked to.
                handler(nil, true)
            }
            await analyzer.cancelAndFinishNow()
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let converted: AVAudioPCMBuffer? = lock.withLock {
            if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
            return converter.flatMap { WakeAudio.convert(buffer, with: $0) }
        }
        if let converted { input.yield(AnalyzerInput(buffer: converted)) }
    }

    func end() {
        input.finish()
        task?.cancel()
    }
}

/// The microphone's buffers in the format a recognizer wants.
nonisolated enum WakeAudio {
    /// Whether the microphone gives sound a tap can take. With no input device, or one that came loose, its format is
    /// 0 Hz or no channels, and `installTap` raises an Objective-C exception Swift can't catch: on 2026-12-09 AppKit
    /// swallowed it inside a main-actor task, the main actor's bookkeeping was left pointing at a dead frame, and the app
    /// crashed at the next isolation check, some seconds after Lumen was shown on a Mac mini without a microphone.
    static func hasInput(_ engine: AVAudioEngine) -> Bool {
        let input = engine.inputNode
        return usable(input.inputFormat(forBus: 0)) && usable(input.outputFormat(forBus: 0))
    }

    static func usable(_ format: AVAudioFormat) -> Bool {
        usable(sampleRate: format.sampleRate, channels: format.channelCount)
    }

    static func usable(sampleRate: Double, channels: AVAudioChannelCount) -> Bool {
        sampleRate.isFinite && sampleRate > 0 && channels > 0
    }

    /// `buffer` converted by `converter` (made from its format to the wanted one); nil when nothing came out.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let format = converter.outputFormat
        if buffer.format == format { return buffer }
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let given = Given()
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if given.done {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given.done = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    /// Whether the one input buffer was handed to the converter.
    private final class Given {
        var done = false
    }
}
