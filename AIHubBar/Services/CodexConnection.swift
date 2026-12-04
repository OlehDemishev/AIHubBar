import Darwin
import Foundation

/// One `codex app-server` process of a hosted Codex session (`HostedSessions`, `CodexAppServer`): our requests wait
/// for their answers; everything else Codex says goes to `onEvent`, in order, on the main actor.
@MainActor
final class CodexConnection {
    let process: Process
    private let input: FileHandle
    private var reader: Task<Void, Never>?
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    var onEvent: (CodexAppServer.Event) -> Void = { _ in }
    var onExit: (Int32) -> Void = { _ in }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    init(executable: String, folder: String, environment: [String: String], errorURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = CodexAppServer.arguments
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
            throw ProcessError.launchFailed("codex", underlying: error.localizedDescription)
        }
        reader = Task { @MainActor [weak self] in
            for await line in lines {
                self?.received(CodexAppServer.event(Substring(String(decoding: line, as: UTF8.self))))
            }
        }
    }

    /// Sends a request and waits for its result; throws on Codex's error, the process's end or the time running out.
    func call(timeout: Duration = .seconds(90), _ request: (Int) -> Data) async throws -> Data {
        nextID += 1
        let id = nextID
        let line = request(id)
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.finish(id, .failure(Failure(message: "Codex didn't answer in time")))
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            if !send(line) { finish(id, .failure(Failure(message: "Codex is not running"))) }
        }
    }

    /// Writes a line (a notification, an answer to Codex's request); false — the process is gone.
    @discardableResult
    func send(_ line: Data) -> Bool {
        do {
            try input.write(contentsOf: line)
            return true
        } catch {
            AppLog.error("Hosted Codex: write failed: \(error.localizedDescription)")
            return false
        }
    }

    func close() {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    private func received(_ event: CodexAppServer.Event) {
        if case let .response(id, result, error) = event {
            finish(id, error.map { .failure(Failure(message: $0)) } ?? .success(result ?? Data()))
        } else {
            onEvent(event)
        }
    }

    private func finish(_ id: Int, _ result: Result<Data, Error>) {
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func exited(_ status: Int32) {
        reader?.cancel()
        for id in Array(pending.keys) { finish(id, .failure(Failure(message: "Codex stopped (status \(status))"))) }
        onExit(status)
    }
}
