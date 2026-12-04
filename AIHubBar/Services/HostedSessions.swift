import AppKit
import Darwin
import Foundation
import Observation

/// Claude Code sessions AI Hub Bar runs itself («в пульте», docs/specs/SPEC-remote-sessions.md stage 2): the process
/// stays, so any device can type into it (`session.send`), stop the answer in progress (`session.interrupt`) and read it
/// as it comes (`session.log`, from the same transcript file a terminal session writes). Its row comes from the hooks as
/// any session's; its permission requests are written as the hook's own (`ApprovalFiles`), so «Разрешить» /
/// «Отклонить» work from the panel, a notification, the phone and another Mac as they do now.
@MainActor
@Observable
final class HostedSessions {
    struct Info: Equatable, Sendable {
        let id: String
        let folder: String
        let project: String
        /// A message went in and its answer hasn't ended yet.
        var answering: Bool
    }

    private(set) var sessions: [String: Info] = [:]

    /// The `claude` binary to run.
    @ObservationIgnored var claudePath: () -> String = { ClaudeLocator.resolve(configured: "") }
    @ObservationIgnored var approvalsDirectory = ApprovalFiles.directory
    /// Where their list and their processes' stderr go (a test gives its own).
    @ObservationIgnored var directory = HostedSessions.logDirectory
    /// The sessions running here, kept so a quit or a crash of the app doesn't lose them: resumed at the next launch.
    private var listURL: URL { directory.appending(path: "sessions.json") }
    /// A crashed process is resumed in place, at most this many times in `restartWindow`.
    @ObservationIgnored var restartLimit = 3
    @ObservationIgnored var restartWindow: TimeInterval = 600
    @ObservationIgnored var restartDelay: Duration = .seconds(2)

    /// What `sessions.json` keeps of a session.
    struct Kept: Codable, Equatable, Sendable {
        let id: String
        let folder: String
        let project: String
    }

    private struct Running {
        let process: Process
        let input: FileHandle
        let reader: Task<Void, Never>
        /// Claude's `request_id` → the approval card's id and the tool's input.
        var asked: [String: (approval: String, tool: String, input: Data)] = [:]
        var interrupts = 0
    }

    @ObservationIgnored private var running: [String: Running] = [:]
    /// Ended on purpose («Завершить», the quit): not restarted.
    @ObservationIgnored private var ending: Set<String> = []
    @ObservationIgnored private var restarts: [String: [Date]] = [:]
    /// The app is quitting: the list stays as `quit(keep:)` left it.
    @ObservationIgnored private(set) var quitting = false

    nonisolated static let logDirectory = SessionFiles.supportDirectory.appending(path: "hosted", directoryHint: .isDirectory)

    func isHosted(_ id: String) -> Bool { sessions[id] != nil }

    /// Starts a session in `folder`: a new one with its first message, or an existing one (`resume`) going on here in
    /// place. Returns the session's id. The caller makes sure no other process has that session open.
    @discardableResult
    func start(folder: String, project: String, text: String?, resume: String? = nil) throws -> String {
        let id = resume ?? UUID().uuidString.lowercased()
        guard running[id] == nil else { throw ProcessError.launchFailed("claude", underlying: "already running here") }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudePath())
        process.arguments = HostedStream.arguments(session: id, resume: resume != nil)
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        var environment = ProcessRunner.environment()
        environment[HostedStream.environmentKey] = "1"
        process.environment = environment

        let stdin = Pipe(), stdout = Pipe()
        // A write after the process ended must fail, not raise SIGPIPE (also ignored app-wide).
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdin
        process.standardOutput = stdout
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let errorURL = directory.appending(path: "\(id).stderr.log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        process.standardError = (try? FileHandle(forWritingTo: errorURL)) ?? FileHandle.nullDevice

        let (lines, feed) = AsyncStream.makeStream(of: Data.self)
        let splitter = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                feed.finish()
            } else {
                for line in splitter.lines(chunk) { feed.yield(line) }
            }
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor [weak self] in self?.ended(id, status: status) }
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            feed.finish()
            throw ProcessError.launchFailed("claude", underlying: error.localizedDescription)
        }

        let reader = Task { @MainActor [weak self] in
            for await line in lines {
                self?.handle(id, HostedStream.event(Substring(String(decoding: line, as: UTF8.self))))
            }
        }
        running[id] = Running(process: process, input: stdin.fileHandleForWriting, reader: reader)
        sessions[id] = Info(id: id, folder: folder, project: project, answering: false)
        saveList()
        AppLog.info("Hosted session \(id) started in \(folder)\(resume == nil ? "" : " (resumed)")")
        ActionJournal.record(.sessionStarted, keys: [ActionJournal.sessionKey(id)], project: project,
                             detail: resume == nil ? "AI Hub Bar" : "AI Hub Bar, resumed")
        if let text, !text.isEmpty { _ = send(id, text) }
        return id
    }

    /// Types a message into the session; one sent while it answers waits in Claude's queue. False — not running here.
    @discardableResult
    func send(_ id: String, _ text: String) -> Bool {
        guard let session = running[id], write(HostedStream.userMessage(text), to: session.input) else { return false }
        sessions[id]?.answering = true
        return true
    }

    /// Stops the answer in progress; the session stays and takes the next message.
    @discardableResult
    func interrupt(_ id: String) -> Bool {
        guard var session = running[id] else { return false }
        session.interrupts += 1
        running[id] = session
        return write(HostedStream.interrupt(requestID: "aihubbar-interrupt-\(session.interrupts)"), to: session.input)
    }

    /// Ends the session's process: its conversation stays in its transcript, `claude --resume` opens it later.
    func end(_ id: String) {
        guard let session = running[id] else { return }
        ending.insert(id)
        try? session.input.close()
        session.process.terminate()
    }

    func endAll() {
        for id in running.keys { end(id) }
    }

    /// The app quits: its sessions end; `keep` leaves them in the list, to be resumed at the next launch.
    func quit(keep: Bool) {
        if !keep {
            sessions.removeAll()
            saveList()
        }
        quitting = true
        endAll()
    }

    /// At launch: the sessions the app left running go on, each resumed in place; one whose folder is gone is dropped.
    func restore() {
        let kept = (try? JSONDecoder().decode([Kept].self, from: Data(contentsOf: listURL))) ?? []
        for session in kept where running[session.id] == nil {
            guard FileManager.default.fileExists(atPath: session.folder) else { continue }
            do {
                try start(folder: session.folder, project: session.project, text: nil, resume: session.id)
            } catch {
                AppLog.error("Hosted session \(session.id) not resumed: \(error.localizedDescription)")
            }
        }
        saveList()
    }

    private func saveList() {
        guard !quitting else { return }
        let kept = sessions.values.map { Kept(id: $0.id, folder: $0.folder, project: $0.project) }.sorted { $0.id < $1.id }
        do {
            try FileManager.default.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(kept).write(to: listURL, options: .atomic)
        } catch {
            AppLog.error("Hosted sessions list not written: \(error.localizedDescription)")
        }
    }

    // MARK: - What Claude says

    private func handle(_ id: String, _ event: HostedStream.Event) {
        guard var session = running[id] else { return }
        switch event {
        case .permission(let asked):
            var questions: [ApprovalQuestion]?
            if asked.tool == HostedStream.questionTool {
                questions = HostedStream.questions(asked.input)
                guard questions != nil else {
                    _ = write(HostedStream.permission(asked.requestID, allow: false, input: asked.input, message: HostedStream.questionRefusal),
                              to: session.input)
                    return
                }
            }
            let approval = UUID().uuidString.lowercased()
            let request = ApprovalRequest(id: approval, sessionID: id, project: sessions[id]?.project, tool: asked.tool,
                                          summary: questions?.first?.question ?? asked.summary, created: Date.now.timeIntervalSince1970,
                                          pid: session.process.processIdentifier, agent: "claude", questions: questions)
            do {
                try ApprovalFiles.open(request, in: approvalsDirectory)
            } catch {
                AppLog.error("Hosted session \(id): permission request not written: \(error.localizedDescription)")
                _ = write(HostedStream.permission(asked.requestID, allow: false, input: asked.input), to: session.input)
                return
            }
            session.asked[asked.requestID] = (approval, asked.tool, asked.input)
            running[id] = session
            watch(id, requestID: asked.requestID, approval: approval)
        case .cancelled(let requestID):
            if let asked = session.asked.removeValue(forKey: requestID) {
                ApprovalFiles.close(asked.approval, in: approvalsDirectory)
                running[id] = session
            }
        case .turnEnded:
            sessions[id]?.answering = false
        case .other:
            break
        }
    }

    /// Waits for «Разрешить» / «Отклонить» on the card; past the card's time Claude is told no, so it doesn't wait for good.
    private func watch(_ id: String, requestID: String, approval: String) {
        let directory = approvalsDirectory
        Task { @MainActor [weak self] in
            let deadline = Date.now.addingTimeInterval(Double(ApprovalFiles.waitSeconds))
            var decision: ApprovalDecision?
            while decision == nil, Date.now < deadline {
                guard self?.running[id]?.asked[requestID] != nil else { return }
                decision = ApprovalFiles.answer(approval, in: directory)
                if decision == nil { try? await Task.sleep(for: .milliseconds(400)) }
            }
            self?.answer(id, requestID: requestID, decision: decision)
        }
    }

    private func answer(_ id: String, requestID: String, decision: ApprovalDecision?) {
        guard var session = running[id], let asked = session.asked.removeValue(forKey: requestID) else { return }
        running[id] = session
        ApprovalFiles.close(asked.approval, in: approvalsDirectory)
        _ = write(Self.reply(requestID, tool: asked.tool, input: asked.input, decision: decision), to: session.input)
    }

    /// What Claude is told: a permission allowed or denied; a question answered, declined, or (a plain «Разрешить»,
    /// answers that don't fit) turned down so the agent asks it in text.
    nonisolated static func reply(_ requestID: String, tool: String, input: Data, decision: ApprovalDecision?) -> Data {
        let question = tool == HostedStream.questionTool
        switch decision {
        case nil:
            return HostedStream.permission(requestID, allow: false, input: input, message: "No answer in AI Hub Bar in time")
        case .deny:
            return HostedStream.permission(requestID, allow: false, input: input, message: question ? HostedStream.questionDeclined : nil)
        case .allow:
            return question ? HostedStream.permission(requestID, allow: false, input: input, message: HostedStream.questionRefusal)
                : HostedStream.permission(requestID, allow: true, input: input)
        case .answers(let answers):
            guard question, let answered = HostedStream.answered(input, answers: answers) else {
                return HostedStream.permission(requestID, allow: false, input: input, message: HostedStream.questionRefusal)
            }
            return HostedStream.permission(requestID, allow: true, input: answered)
        }
    }

    private func ended(_ id: String, status: Int32) {
        guard let session = running.removeValue(forKey: id) else { return }
        session.reader.cancel()
        for asked in session.asked.values { ApprovalFiles.close(asked.approval, in: approvalsDirectory) }
        let wanted = ending.remove(id) != nil
        let info = sessions.removeValue(forKey: id)
        AppLog.info("Hosted session \(id) ended (status \(status))")
        // A process that died by itself goes on, in place (the spec's «Sessions in AI Hub Bar survive the app»).
        if !wanted, !quitting, status != 0, let info, restartAllowed(id) {
            AppLog.info("Hosted session \(id): resumed after it stopped")
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: restartDelay)
                guard !quitting, running[id] == nil else { return }
                do {
                    try start(folder: info.folder, project: info.project, text: nil, resume: id)
                } catch {
                    AppLog.error("Hosted session \(id) not resumed: \(error.localizedDescription)")
                    saveList()
                }
            }
            return
        }
        saveList()
        ActionJournal.record(.sessionEnded, keys: [ActionJournal.sessionKey(id)], project: info?.project, detail: "AI Hub Bar")
    }

    private func restartAllowed(_ id: String) -> Bool {
        let now = Date.now
        let recent = (restarts[id] ?? []).filter { now.timeIntervalSince($0) < restartWindow }
        guard recent.count < restartLimit else { return false }
        restarts[id] = recent + [now]
        return true
    }

    private func write(_ data: Data, to handle: FileHandle) -> Bool {
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            AppLog.error("Hosted session: write failed: \(error.localizedDescription)")
            return false
        }
    }
}

/// Splits a pipe's chunks into lines; the end of a line that has not come yet is kept for the next chunk.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var carry = Data()

    func lines(_ chunk: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        carry.append(chunk)
        var out: [Data] = []
        while let end = carry.firstIndex(of: 0x0A) {
            let line = carry[carry.startIndex..<end]
            if !line.isEmpty { out.append(Data(line)) }
            carry.removeSubrange(carry.startIndex...end)
        }
        return out
    }
}

/// The quit while sessions AI Hub Bar runs are going (SPEC-remote-sessions stage 2): asked when the person quits — ⌘Q,
/// the menu; an update or a logout is not asked and keeps them for the next launch.
@MainActor
enum HostedQuit {
    static func ask(_ hosted: HostedSessions) -> NSApplication.TerminateReply {
        guard !hosted.sessions.isEmpty, !hosted.quitting else { return .terminateNow }
        let byPerson: Set<NSEvent.EventType> = [.keyDown, .leftMouseDown, .leftMouseUp]
        guard let event = NSApp.currentEvent, byPerson.contains(event.type) else {
            hosted.quit(keep: true)
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Сессии в AI Hub Bar: \(hosted.sessions.count)")
        alert.informativeText = String(localized: "Без AI Hub Bar они не идут. Продолжить их при следующем запуске или завершить? Ответ, который идёт сейчас, прервётся.")
        alert.addButton(withTitle: String(localized: "Продолжить при запуске"))
        alert.addButton(withTitle: String(localized: "Завершить"))
        alert.addButton(withTitle: String(localized: "Отмена"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: hosted.quit(keep: true)
        case .alertSecondButtonReturn: hosted.quit(keep: false)
        default: return .terminateCancel
        }
        return .terminateNow
    }
}
