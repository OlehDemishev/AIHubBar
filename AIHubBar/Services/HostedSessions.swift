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

    private struct Running {
        let process: Process
        let input: FileHandle
        let reader: Task<Void, Never>
        /// Claude's `request_id` → the approval card's id and the tool's input.
        var asked: [String: (approval: String, input: Data)] = [:]
        var interrupts = 0
    }

    @ObservationIgnored private var running: [String: Running] = [:]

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
        try? FileManager.default.createDirectory(at: Self.logDirectory, withIntermediateDirectories: true)
        let errorURL = Self.logDirectory.appending(path: "\(id).stderr.log")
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
        try? session.input.close()
        session.process.terminate()
    }

    func endAll() {
        for id in running.keys { end(id) }
    }

    // MARK: - What Claude says

    private func handle(_ id: String, _ event: HostedStream.Event) {
        guard var session = running[id] else { return }
        switch event {
        case .permission(let asked):
            if asked.tool == "AskUserQuestion" {
                _ = write(HostedStream.permission(asked.requestID, allow: false, input: asked.input, message: HostedStream.questionRefusal),
                          to: session.input)
                return
            }
            let approval = UUID().uuidString.lowercased()
            let request = ApprovalRequest(id: approval, sessionID: id, project: sessions[id]?.project, tool: asked.tool,
                                          summary: asked.summary, created: Date.now.timeIntervalSince1970,
                                          pid: session.process.processIdentifier, agent: "claude")
            do {
                try ApprovalFiles.open(request, in: approvalsDirectory)
            } catch {
                AppLog.error("Hosted session \(id): permission request not written: \(error.localizedDescription)")
                _ = write(HostedStream.permission(asked.requestID, allow: false, input: asked.input), to: session.input)
                return
            }
            session.asked[asked.requestID] = (approval, asked.input)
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
            var allow: Bool?
            while allow == nil, Date.now < deadline {
                guard self?.running[id]?.asked[requestID] != nil else { return }
                allow = ApprovalFiles.decision(approval, in: directory)
                if allow == nil { try? await Task.sleep(for: .milliseconds(400)) }
            }
            self?.answer(id, requestID: requestID, allow: allow)
        }
    }

    private func answer(_ id: String, requestID: String, allow: Bool?) {
        guard var session = running[id], let asked = session.asked.removeValue(forKey: requestID) else { return }
        running[id] = session
        ApprovalFiles.close(asked.approval, in: approvalsDirectory)
        let message = allow == nil ? "No answer in AI Hub Bar in time" : nil
        _ = write(HostedStream.permission(requestID, allow: allow == true, input: asked.input, message: message), to: session.input)
    }

    private func ended(_ id: String, status: Int32) {
        guard let session = running.removeValue(forKey: id) else { return }
        session.reader.cancel()
        for asked in session.asked.values { ApprovalFiles.close(asked.approval, in: approvalsDirectory) }
        let project = sessions.removeValue(forKey: id)?.project
        AppLog.info("Hosted session \(id) ended (status \(status))")
        ActionJournal.record(.sessionEnded, keys: [ActionJournal.sessionKey(id)], project: project, detail: "AI Hub Bar")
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
