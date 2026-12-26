import Darwin
import Foundation

/// What an agent's process says, one line each: the answer to one of our requests, or something of its own.
protocol AgentEvent: Sendable {
    /// Our request's number with its result or its error; nil — not an answer.
    var reply: (id: Int, result: Result<Data, AgentFailure>)? { get }
    static func event(_ line: Substring) -> Self
}

/// The agent's error to one of our requests; `code` — JSON-RPC's, where the agent's is read.
struct AgentFailure: LocalizedError {
    let message: String
    var code: Int?
    /// The request never reached the process.
    var unsent = false
    var errorDescription: String? { message }
}

/// How a process is started and called in what it says went wrong.
struct AgentProgram: Sendable {
    /// «Codex», in texts and the log.
    let name: String
    /// `codex`, in a launch error.
    let binary: String
    let arguments: [String]

    static let codex = AgentProgram(name: "Codex", binary: "codex", arguments: CodexAppServer.arguments)
    static let antigravity = AgentProgram(name: "Antigravity", binary: "agy", arguments: AntigravityACP.arguments)
}

extension CodexAppServer.Event: AgentEvent {
    static func event(_ line: Substring) -> Self { CodexAppServer.event(line) }

    var reply: (id: Int, result: Result<Data, AgentFailure>)? {
        guard case let .response(id, result, error) = self else { return nil }
        return (id, error.map { .failure(AgentFailure(message: $0)) } ?? .success(result ?? Data()))
    }
}

extension AntigravityACP.Event: AgentEvent {
    static func event(_ line: Substring) -> Self { AntigravityACP.event(line) }

    var reply: (id: Int, result: Result<Data, AgentFailure>)? {
        guard case let .response(id, result, error, code) = self else { return nil }
        return (id, error.map { .failure(AgentFailure(message: $0, code: code)) } ?? .success(result ?? Data()))
    }
}

/// `codex app-server` of a hosted Codex session.
typealias CodexConnection = AgentConnection<CodexAppServer.Event>

extension AgentConnection where Event == CodexAppServer.Event {
    convenience init(executable: String, folder: String, environment: [String: String], errorURL: URL) throws {
        try self.init(.codex, executable: executable, folder: folder, environment: environment, errorURL: errorURL)
    }
}

/// One agent process of a hosted session (`HostedSessions`: `codex app-server`, `agy acp`): our requests wait for their
/// answers; everything else it says goes to `onEvent`, in order, on the main actor.
@MainActor
final class AgentConnection<Event: AgentEvent> {
    let process: Process
    private let input: FileHandle
    private var reader: Task<Void, Never>?
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private let program: AgentProgram
    var onEvent: (Event) -> Void = { _ in }
    var onExit: (Int32) -> Void = { _ in }

    typealias Failure = AgentFailure

    init(_ program: AgentProgram, executable: String, folder: String, environment: [String: String], errorURL: URL) throws {
        self.program = program
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = program.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        process.environment = environment

        let stdin = Pipe(), stdout = Pipe()
        // A write after the process ended must fail, not raise SIGPIPE (also ignored app-wide).
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdin
        process.standardOutput = stdout
        try? FileManager.default.createDirectory(at: errorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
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
        self.process = process
        self.input = stdin.fileHandleForWriting
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor [weak self] in self?.exited(status) }
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            feed.finish()
            throw ProcessError.launchFailed(program.binary, underlying: error.localizedDescription)
        }
        reader = Task { @MainActor [weak self] in
            for await line in lines {
                self?.received(Event.event(Substring(String(decoding: line, as: UTF8.self))))
            }
        }
    }

    /// Sends a request and waits for its result; throws on the agent's error, the process's end or the time running out
    /// (nil — a turn's request, answered when the turn ends, whenever that is).
    func call(timeout: Duration? = .seconds(90), _ request: (Int) -> Data) async throws -> Data {
        nextID += 1
        let id = nextID
        let line = request(id)
        let name = program.name
        let timer = timeout.map { timeout in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.finish(id, .failure(Failure(message: "\(name) didn't answer in time")))
            }
        }
        defer { timer?.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            if !send(line) { finish(id, .failure(Failure(message: "\(name) is not running", unsent: true))) }
        }
    }

    /// Writes a line (a notification, an answer to the agent's request); false — the process is gone.
    @discardableResult
    func send(_ line: Data) -> Bool {
        do {
            try input.write(contentsOf: line)
            return true
        } catch {
            AppLog.error("Hosted \(program.name): write failed: \(error.localizedDescription)")
            return false
        }
    }

    func close() {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    private func received(_ event: Event) {
        if let reply = event.reply {
            finish(reply.id, reply.result.mapError { $0 as Error })
        } else {
            onEvent(event)
        }
    }

    private func finish(_ id: Int, _ result: Result<Data, Error>) {
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func exited(_ status: Int32) {
        reader?.cancel()
        for id in Array(pending.keys) { finish(id, .failure(Failure(message: "\(program.name) stopped (status \(status))"))) }
        onExit(status)
    }
}
