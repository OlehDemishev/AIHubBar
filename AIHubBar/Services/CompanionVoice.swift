import AVFoundation
import Observation
import Speech

/// Lumen's voice and ears (SPEC-companion §5): `AVSpeechSynthesizer` with the best voice installed for the app's
/// language or, once the person picks it, OpenAI's or Gemini's speech model with their own key (the spoken text goes to
/// OpenAI or Google) or Piper on this Mac, and `SFSpeechRecognizer` on the device while the talk key is held. Nothing listens before the person
/// switches it on and the system grants the microphone and speech recognition; the sound never leaves the Mac — only the
/// text of the question goes on, as a typed one.
@MainActor
@Observable
final class CompanionVoice {
    /// Something is being read aloud.
    private(set) var isSpeaking = false
    /// The microphone is open.
    private(set) var isListening = false
    /// What was heard so far while the key is held.
    private(set) var heard = ""
    /// How loud the microphone hears right now, 0…1; nil while it is not listening.
    private(set) var level: Double?
    /// «Говорить моим голосом»: asked before each choice of a voice.
    @ObservationIgnored var usesPersonalVoice: @MainActor () -> Bool = { false }
    @ObservationIgnored private var voiceIsPersonal = false

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = SpeechDelegate()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    /// Counts the times the key was held: a late timer of an earlier one finishes nothing.
    @ObservationIgnored private var round = 0
    /// The recognizer is done (an error or its final result) before the key was let go.
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var final: CheckedContinuation<String, Never>?
    @ObservationIgnored private var voiceID: String?

    /// The voice the person picked other than macOS's (§5.2): OpenAI's, Gemini's, or Piper's on this Mac.
    enum Source: Equatable, Sendable {
        case openAI(voice: String, baseURL: String)
        case gemini(voice: String)
        case piper(CompanionPiper.Voice, root: URL)

        var isPiper: Bool { if case .piper = self { true } else { false } }
    }

    /// Asked before each piece of speech: the settings can change between two answers. Nil — the voice of macOS.
    @ObservationIgnored var source: @MainActor () -> Source? = { nil }
    /// Who speaks while the chosen cloud voice is refused: Piper's, when a voice is downloaded; nil — the voice of macOS.
    @ObservationIgnored var fallback: @MainActor () -> Source? = { nil }
    /// The cloud voice was refused and is paused until `until`; `quota` — the service said the quota is used up.
    @ObservationIgnored var onFallback: @MainActor (_ quota: Bool, _ until: Date, _ piper: Bool) -> Void = { _, _, _ in }
    /// Why the last cloud piece was refused: its status and the wait the service asked for.
    @ObservationIgnored private var refusal: (status: Int, retryAt: Date?)?
    /// Piper's last piece: the next one waits for it, so one copy of the model runs at a time.
    @ObservationIgnored private var lastPiper: Task<Data?, Never>?
    /// Pieces for a cloud voice or Piper's in order; each one's audio is made as soon as it is queued.
    @ObservationIgnored private var lines: [Line] = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let playerDelegate = PlayerDelegate()
    /// A piece of a cloud voice or Piper's is being made or played.
    @ObservationIgnored private var playing = false
    /// Bumped by every stop: a late fetch of a stopped piece plays nothing.
    @ObservationIgnored private var generation = 0
    /// Each service's key read once from the Keychain; dropped when the service refuses it.
    @ObservationIgnored private var keys: [APIProvider: String] = [:]
    /// After a failure Piper's voice (or macOS's) speaks for a minute before the other voice is tried again; after a
    /// used-up quota, until the time the service named, an hour when it named none.
    @ObservationIgnored private var cloudPausedUntil: Date?

    private struct Line {
        let text: String
        let rate: Double
        let audio: Task<Data?, Never>
        /// Made by OpenAI or Gemini: a refusal hands it to the fallback.
        let cloud: Bool
    }

    enum Refusal: String, Error {
        /// The microphone or speech recognition is not allowed.
        case permission
        /// No on-device recognition for the app's language on this Mac.
        case unsupported
        /// The microphone would not start.
        case microphone
    }

    init() {
        delegate.changed = { [weak self] speaking in
            Task { @MainActor in
                guard let self else { return }
                self.isSpeaking = speaking || self.synthesizer.isSpeaking || self.playing
            }
        }
        synthesizer.delegate = delegate
        playerDelegate.finished = { [weak self] in
            Task { @MainActor in self?.playNext() }
        }
    }

    // MARK: - Speaking (§5.2)

    /// Reads the text aloud: an answer cuts off whatever was being said, an event waits its turn.
    func speak(_ text: String, interrupting: Bool = true, rate: Double = 1) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if interrupting {
            stopCloud()
            if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        }
        let chosen = source()
        let paused = cloudPausedUntil.map { $0 > .now } ?? false
        if !paused { cloudPausedUntil = nil }
        // While the chosen voice is paused, Piper's speaks for it — unless Piper's is the one that failed.
        if let speaker = paused ? (chosen?.isPiper == false ? fallback() : nil) : chosen {
            lines.append(Line(text: text, rate: rate, audio: audio(for: speaker, text: text), cloud: !speaker.isPiper))
            isSpeaking = true
            if !playing { playNext() }
            return
        }
        speakHere(text, rate: rate)
    }

    /// Starts making one piece's audio: fetched from OpenAI or Gemini, or made by Piper after its previous piece.
    private func audio(for source: Source, text: String) -> Task<Data?, Never> {
        switch source {
        case let .openAI(voice, baseURL):
            return Task { [weak self] in
                await self?.fetch(.openai) { CompanionCloudSpeech.request(text: text, voice: voice, baseURL: baseURL, key: $0) }
            }
        case let .gemini(voice):
            return Task { [weak self] in
                await self?.fetch(.google, audio: CompanionGeminiSpeech.audio(from:)) {
                    CompanionGeminiSpeech.request(text: text, voice: voice, key: $0)
                }
            }
        case let .piper(voice, root):
            let previous = lastPiper
            let language = Self.language
            let audio = Task {
                _ = await previous?.value
                guard !Task.isCancelled else { return nil as Data? }
                return await Self.piper(text, voice: voice, root: root, language: language)
            }
            lastPiper = audio
            return audio
        }
    }

    /// The voice of macOS; it queues after whatever it is already saying.
    private func speakHere(_ text: String, rate: Double) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice()
        // The person's speed around the system's usual one.
        utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(rate), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        stopCloud()
        guard synthesizer.isSpeaking else { return }
        synthesizer.stopSpeaking(at: .word)
    }

    // MARK: - OpenAI's, Gemini's and Piper's voices (§5.2)

    /// Plays the next queued piece once its audio is here; a piece that did not come is said by macOS with the rest.
    private func playNext() {
        guard !lines.isEmpty else {
            playing = false
            player = nil
            isSpeaking = synthesizer.isSpeaking
            return
        }
        playing = true
        let line = lines.removeFirst()
        let generation = generation
        Task { [weak self] in
            let data = await line.audio.value
            guard let self, generation == self.generation else { return }
            if let data, let player = try? AVAudioPlayer(data: data) {
                player.enableRate = true
                player.rate = Float(min(max(line.rate, 0.5), 2))
                player.delegate = self.playerDelegate
                self.player = player
                if player.play() { return }
                AppLog.error("Companion: the voice's audio would not play")
            }
            // Piper's voice (or macOS's) says this piece and everything queued after it, so the order holds.
            let rest = [line] + self.lines
            self.lines.forEach { $0.audio.cancel() }
            self.lines = []
            self.player = nil
            let refusal = self.refusal
            self.refusal = nil
            let quota = refusal?.status == 429
            let until = quota ? refusal?.retryAt ?? .now + 3600 : .now + 60
            self.cloudPausedUntil = until
            if line.cloud {
                let backup = self.fallback()
                self.onFallback(quota, until, backup != nil)
                if let backup {
                    self.lines = rest.map { Line(text: $0.text, rate: $0.rate, audio: self.audio(for: backup, text: $0.text), cloud: false) }
                    self.playNext()
                    return
                }
            }
            self.playing = false
            for piece in rest { self.speakHere(piece.text, rate: piece.rate) }
        }
    }

    private func stopCloud() {
        generation += 1
        lastPiper = nil
        lines.forEach { $0.audio.cancel() }
        lines = []
        player?.stop()
        player = nil
        playing = false
        isSpeaking = synthesizer.isSpeaking
    }

    /// The audio for one piece from OpenAI or Gemini; nil when there is no key, no network or the service refuses (the
    /// reason goes to the log, never the key).
    private func fetch(_ provider: APIProvider, audio: @escaping @Sendable (Data) -> Data? = { $0 },
                       request: (String) -> URLRequest?) async -> Data? {
        let name = provider == .google ? "Gemini" : provider.title
        if keys[provider] == nil { keys[provider] = await APIKeyStore.read(provider) }
        guard let key = keys[provider], !key.isEmpty else {
            AppLog.info("Companion: no \(name) key, macOS speaks")
            return nil
        }
        guard let request = request(key) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                // A refused key is read again next time: the person may have replaced it.
                if [400, 401, 403].contains(status) { keys[provider] = nil }
                refusal = (status, provider == .google ? CompanionGeminiSpeech.retryAt(body: data) : nil)
                AppLog.error("Companion: \(name)'s voice failed: \(CompanionCloudSpeech.failure(status: status, body: data))")
                return nil
            }
            guard let sound = audio(data) else {
                AppLog.error("Companion: \(name)'s voice sent no audio")
                return nil
            }
            return sound
        } catch {
            if !Task.isCancelled { AppLog.error("Companion: \(name)'s voice failed: \(error.localizedDescription)") }
            return nil
        }
    }

    /// Piper's audio for one piece, made on this Mac by sherpa-onnx's tool; nil when it fails (the reason goes to the log).
    private nonisolated static func piper(_ text: String, voice: CompanionPiper.Voice, root: URL, language: String) async -> Data? {
        let output = FileManager.default.temporaryDirectory.appending(path: "aihubbar-piper-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: output) }
        do {
            let result = try await ProcessRunner.run(CompanionPiper.tool(in: root).path,
                                                     CompanionPiper.arguments(text: text, voice: voice, root: root, output: output, language: language),
                                                     timeout: .seconds(30))
            guard result.exitCode == 0, let data = try? Data(contentsOf: output), !data.isEmpty else {
                AppLog.error("Companion: Piper failed (exit \(result.exitCode)): \(result.stderrText.suffix(200))")
                return nil
            }
            return data
        } catch {
            AppLog.error("Companion: Piper did not start: \(error.localizedDescription)")
            return nil
        }
    }

    /// The best voice installed for the app's language; chosen once.
    private func voice() -> AVSpeechSynthesisVoice? {
        let personal = usesPersonalVoice() && Self.personalVoiceAllowed
        if personal == voiceIsPersonal, let voiceID, let voice = AVSpeechSynthesisVoice(identifier: voiceID) { return voice }
        let installed = AVSpeechSynthesisVoice.speechVoices().map {
            CompanionSpeech.Voice(id: $0.identifier, language: $0.language, quality: $0.quality.rawValue,
                                  isNovelty: $0.voiceTraits.contains(.isNoveltyVoice),
                                  isPersonal: $0.voiceTraits.contains(.isPersonalVoice))
        }
        let language = Self.language
        voiceIsPersonal = personal
        guard let best = CompanionSpeech.bestVoice(installed, language: language, region: Locale.current.region?.identifier,
                                                   personal: personal) else {
            voiceID = nil
            return AVSpeechSynthesisVoice(language: language)
        }
        voiceID = best.id
        AppLog.info("Companion voice: \(best.id) (quality \(best.quality))")
        return AVSpeechSynthesisVoice(identifier: best.id)
    }

    /// The person allowed apps their Personal Voice (System Settings → Accessibility → Personal Voice).
    static var personalVoiceAllowed: Bool { AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized }

    /// Asks macOS once for the person's own voice; true when it is allowed. `nonisolated` for the same reason as
    /// `requestPermissions`.
    nonisolated static func requestPersonalVoice() async -> Bool {
        await withCheckedContinuation { continuation in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    /// A Personal Voice for the app's language is there to speak with.
    static var hasPersonalVoice: Bool {
        let base = language.split(separator: "-").first.map { $0.lowercased() } ?? language
        return AVSpeechSynthesisVoice.speechVoices().contains {
            $0.voiceTraits.contains(.isPersonalVoice) && $0.language.lowercased().hasPrefix(base)
        }
    }

    /// The interface language: Lumen speaks and listens in it.
    static var language: String { SkillReviewer.languageCode }

    // MARK: - Listening (§5.1)

    /// Asks for the microphone and speech recognition (the first switch-on); true when both are allowed.
    /// `nonisolated`: the system answers on its own queue, and a callback made here would otherwise be the main
    /// actor's — Swift stops the app when it runs elsewhere (0.17.0-beta.18, a copy asking for the first time).
    nonisolated static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    static var permitted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Whether the system has not been asked yet for one of the two: then it has to be asked, not pointed to.
    static var undetermined: Bool {
        SFSpeechRecognizer.authorizationStatus() == .notDetermined || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    /// Whether the system was asked and said no: the settings then point to «Конфиденциальность».
    static var refused: Bool {
        [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus())
            || [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    /// Opens the microphone and starts recognising on the device.
    func startListening() -> Refusal? {
        guard !isListening else { return nil }
        guard Self.permitted else { return .permission }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Self.language)), recognizer.supportsOnDeviceRecognition else {
            return .unsupported
        }
        stopSpeaking()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .search
        let engine = AVAudioEngine()
        let tapped = Self.tap(engine, into: request) { [weak self] level in
            Task { @MainActor in if self?.isListening == true { self?.level = level } }
        }
        guard tapped else {
            AppLog.error("Companion: no microphone to listen with")
            return .microphone
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            AppLog.error("Companion: the microphone did not start: \(error.localizedDescription)")
            return .microphone
        }
        heard = ""
        ended = false
        round += 1
        let round = round
        self.engine = engine
        self.request = request
        self.recognizer = recognizer
        task = Self.recognize(recognizer, request) { [weak self] text, done in
            Task { @MainActor in self?.recognized(text, done: done, round: round) }
        }
        isListening = true
        AppLog.info("Companion listening")
        return nil
    }

    /// The key was let go: the microphone closes and the last words are waited for (up to 2 s).
    func stopListening() async -> String {
        guard isListening else { return heard }
        isListening = false
        level = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        request?.endAudio()
        let round = round
        let text = await withCheckedContinuation { continuation in
            final = continuation
            if ended {
                finish(round: round)
                return
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.finish(round: round)
            }
        }
        AppLog.info("Companion heard \(text.count) characters")
        return text
    }

    private func recognized(_ text: String?, done: Bool, round: Int) {
        guard round == self.round else { return }
        if let text { heard = text }
        guard done else { return }
        ended = true
        if !isListening { finish(round: round) }
    }

    private func finish(round: Int) {
        guard round == self.round else { return }
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        final?.resume(returning: heard.trimmingCharacters(in: .whitespacesAndNewlines))
        final = nil
    }

    /// Off the main actor: the tap's block runs on the audio thread.
    /// `heard` gets how loud it is about ten times a second (every fourth buffer), for the meter by Lumen's side.
    /// False with no microphone: nothing is tapped.
    private nonisolated static func tap(_ engine: AVAudioEngine, into request: SFSpeechAudioBufferRecognitionRequest,
                                        heard: @escaping @Sendable (Double) -> Void) -> Bool {
        guard let format = MicrophoneInput.format(of: engine) else { return false }
        let count = BufferCount()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard count.next() % 4 == 0, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
            heard(CompanionSpeech.level(rms: (sum / Float(buffer.frameLength)).squareRoot()))
        }
        return true
    }

    /// Off the main actor: results come on the recognizer's queue; only the text and whether it is final go on.
    private nonisolated static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ handler: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}

/// Counts the tap's buffers; touched on the audio thread only.
private final class BufferCount: @unchecked Sendable {
    private var value = 0
    func next() -> Int { value += 1; return value }
}

/// The player's delegate: says when a piece of a cloud voice or Piper's is over.
private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    var finished: @Sendable () -> Void = {}

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { finished() }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { finished() }
}

/// The synthesizer's delegate: says when speaking starts and ends.
private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var changed: @Sendable (Bool) -> Void = { _ in }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) { changed(true) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { changed(false) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { changed(false) }
}

/// The microphone's format, or nil when there is none. With no input device (a Mac mini with nothing plugged in) the
/// input node reports 0 channels at 0 Hz, and `installTap` with that format raises an Objective-C exception Swift can't
/// catch: AppKit swallows it inside a main-actor task, and the next main-actor check crashes the app (#1141, #1142).
enum MicrophoneInput {
    nonisolated static func format(of engine: AVAudioEngine) -> AVAudioFormat? {
        let format = engine.inputNode.outputFormat(forBus: 0)
        return usable(channels: format.channelCount, sampleRate: format.sampleRate) ? format : nil
    }

    nonisolated static func usable(channels: AVAudioChannelCount, sampleRate: Double) -> Bool {
        channels > 0 && sampleRate > 0
    }
}
