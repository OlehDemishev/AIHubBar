import AVFoundation
import Observation
import Speech

/// Lumen's voice and ears (SPEC-companion §5): `AVSpeechSynthesizer` with the best voice installed for the app's
/// language, and `SFSpeechRecognizer` on the device while the talk key is held. Nothing listens before the person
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
                self.isSpeaking = speaking || self.synthesizer.isSpeaking
            }
        }
        synthesizer.delegate = delegate
    }

    // MARK: - Speaking (§5.2)

    /// Reads the text aloud: an answer cuts off whatever was being said, an event waits its turn.
    func speak(_ text: String, interrupting: Bool = true, rate: Double = 1) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if interrupting, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice()
        // The person's speed around the system's usual one.
        utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(rate), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        guard synthesizer.isSpeaking else { return }
        synthesizer.stopSpeaking(at: .word)
    }

    /// The best voice installed for the app's language; chosen once.
    private func voice() -> AVSpeechSynthesisVoice? {
        if let voiceID, let voice = AVSpeechSynthesisVoice(identifier: voiceID) { return voice }
        let installed = AVSpeechSynthesisVoice.speechVoices().map {
            CompanionSpeech.Voice(id: $0.identifier, language: $0.language, quality: $0.quality.rawValue,
                                  isNovelty: $0.voiceTraits.contains(.isNoveltyVoice))
        }
        let language = Self.language
        guard let best = CompanionSpeech.bestVoice(installed, language: language, region: Locale.current.region?.identifier) else {
            return AVSpeechSynthesisVoice(language: language)
        }
        voiceID = best.id
        AppLog.info("Companion voice: \(best.id) (quality \(best.quality))")
        return AVSpeechSynthesisVoice(identifier: best.id)
    }

    /// The interface language: Lumen speaks and listens in it.
    static var language: String { SkillReviewer.languageCode }

    // MARK: - Listening (§5.1)

    /// Asks for the microphone and speech recognition (the first switch-on); true when both are allowed.
    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    static var permitted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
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
        Self.tap(engine, into: request)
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
    private nonisolated static func tap(_ engine: AVAudioEngine, into request: SFSpeechAudioBufferRecognitionRequest) {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
    }

    /// Off the main actor: results come on the recognizer's queue; only the text and whether it is final go on.
    private nonisolated static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ handler: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}

/// The synthesizer's delegate: says when speaking starts and ends.
private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var changed: @Sendable (Bool) -> Void = { _ in }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) { changed(true) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { changed(false) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { changed(false) }
}
