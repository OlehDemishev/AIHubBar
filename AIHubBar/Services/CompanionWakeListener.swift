import AVFoundation
import CoreAudio
import Observation
import Speech

/// «Откликаться на имя» (SPEC-companion §5.1): while it is wanted, the microphone stays open and `SFSpeechRecognizer`
/// listens on the device only, restarted every `CompanionWake.restartEvery` so nothing heard piles up. When the name is
/// heard, the phrase after it is taken until a pause and handed on; nothing heard before the name leaves this class.
/// It steps aside while another app uses the microphone (a call).
@MainActor
@Observable
final class CompanionWakeListener {
    /// The microphone is open, waiting for the name.
    private(set) var isOn = false
    /// The name was heard: the phrase after it is being taken.
    private(set) var isAwake = false
    /// The phrase after the name so far.
    private(set) var phrase = ""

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
    @ObservationIgnored private let box = RequestBox()
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored private var callTask: Task<Void, Never>?
    @ObservationIgnored private var awokeAt: Date?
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
        }
    }

    private func start() {
        guard wanted, !busy, engine == nil else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: CompanionVoice.language)), recognizer.supportsOnDeviceRecognition else {
            AppLog.info("Companion: no on-device recognition for \(CompanionVoice.language), not listening for the name")
            return
        }
        let engine = AVAudioEngine()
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
        self.recognizer = recognizer
        isOn = true
        AppLog.info("Companion listening for its name")
        listen()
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
        recognizer = nil
        if isAwake { isAwake = false }
        phrase = ""
        if isOn {
            isOn = false
            AppLog.info("Companion stopped listening for its name")
        }
    }

    /// A fresh recognition: what the previous one heard is dropped.
    private func listen() {
        endTask()
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = [name]
        request.taskHint = .search
        box.set(request)
        round += 1
        let round = round
        task = Self.recognize(recognizer, request) { [weak self] text, done in
            Task { @MainActor in self?.heard(text, done: done, round: round) }
        }
    }

    private func endTask() {
        task?.cancel()
        task = nil
        box.set(nil)?.endAudio()
    }

    private func heard(_ text: String?, done: Bool, round: Int) {
        guard round == self.round, isOn else { return }
        if let text, let after = CompanionWake.phrase(after: name, in: text) {
            if !isAwake {
                isAwake = true
                awokeAt = .now
                AppLog.info("Companion heard its name")
                onWake()
            }
            if after != phrase { phrase = after }
            if CompanionWake.isStop(after) {
                finish(stop: true)
                return
            }
            waitForPause()
        }
        // The recognizer ended by itself (an error or its own limit): start again.
        if done, !isAwake { listen() }
    }

    /// The phrase ends when nothing new is heard for `CompanionWake.pause`; the name with nothing after it gives up after
    /// `CompanionWake.giveUpAfter`.
    private func waitForPause() {
        pauseTask?.cancel()
        let waited = phrase.isEmpty ? max(CompanionWake.giveUpAfter - Date.now.timeIntervalSince(awokeAt ?? .now), CompanionWake.pause) : CompanionWake.pause
        pauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(waited))
            guard !Task.isCancelled else { return }
            self?.finish(stop: false)
        }
    }

    private func finish(stop: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        let said = phrase
        isAwake = false
        phrase = ""
        listen()
        if stop {
            AppLog.info("Companion told to stop")
            onStop()
        } else if said.isEmpty {
            AppLog.info("Companion: the name and nothing after it")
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

    // MARK: - Off the main actor

    /// The tap runs on the audio thread and feeds whichever request is current.
    private nonisolated static func tap(_ engine: AVAudioEngine, into box: RequestBox) {
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            box.append(buffer)
        }
    }

    private nonisolated static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ handler: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}

/// The current recognition request, swapped on the main actor and fed on the audio thread.
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    /// Puts a new request in; returns the one it replaced.
    @discardableResult
    func set(_ new: SFSpeechAudioBufferRecognitionRequest?) -> SFSpeechAudioBufferRecognitionRequest? {
        lock.withLock {
            let old = request
            request = new
            return old
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { request?.append(buffer) }
    }
}
