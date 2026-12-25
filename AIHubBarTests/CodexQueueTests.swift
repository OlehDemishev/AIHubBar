import Darwin
import Foundation
import Testing
@testable import AIHubBar

/// Writing into a Codex session open in Terminal (`codex queue`, SPEC-session-window «Codex»): the command and what it
/// answers, who holds the thread, which session takes a message, and the message taken back from a closed one.
/// The answers and lines are Codex 0.173.0's own (2026-12-25).
@MainActor
struct CodexQueueTests {
    private let thread = "01a2abf3-b575-7371-8725-86f13985283c"
    private let message = "01a2abf4-5d5d-7462-96cf-1aec6a364c11"

    @Test func theTextGoesAsOneArgument() {
        #expect(CodexQueue.arguments(thread: thread, text: "-n first\nsecond") == ["queue", "--thread", thread, "--message=-n first\nsecond"])
        #expect(CodexQueue.isThreadID(thread))
        // A name would match any session so called.
        #expect(!CodexQueue.isThreadID("my session") && !CodexQueue.isThreadID("--help") && !CodexQueue.isThreadID(""))
    }

    @Test func theAnswersAreRead() {
        #expect(CodexQueue.queuedID("Queued message \(message) for thread \(thread).\n") == message)
        #expect(CodexQueue.queuedID("Done.\n") == nil)
        #expect(CodexQueue.failure("Error: failed to queue session message: thread/queue/add failed: failed to read thread: invalid thread-store request: no rollout found for thread id \(thread) (code -32603)\n") == .noMessages)
        #expect(CodexQueue.failure("error: unexpected argument '--thread' found\n\n  tip: to pass '--thread' as a value, use '-- --thread'\n") == .outdated)
        #expect(CodexQueue.failure("Error: No active session found matching 'x'.\n") == .refused)
    }

    @Test func onlyAnInteractiveCodexReadsTheQueue() {
        #expect(CodexQueue.isInteractive(["/opt/codex", "-c", "model_reasoning_effort=low"]))
        #expect(CodexQueue.isInteractive(["codex", "resume", thread]))
        #expect(!CodexQueue.isInteractive(["codex", "exec", "fix it"]))
        #expect(!CodexQueue.isInteractive(["codex", "-c", "a=b", "app-server", "--listen", "stdio://"]))

        var buffer = withUnsafeBytes(of: Int32(2)) { Array($0) }
        buffer += Array("/opt/codex".utf8) + [0, 0, 0] + Array("codex".utf8) + [0] + Array("exec".utf8) + [0] + Array("HOME=/u".utf8) + [0]
        #expect(CodexQueue.parsedArguments(buffer) == ["codex", "exec"])
        #expect(CodexQueue.parsedArguments([1, 0]).isEmpty)
        #expect(!CodexQueue.arguments(of: getpid()).isEmpty)
    }

    @Test func theThreadIsHeldWhileTheProcessKeepsItsLockOpen() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "codex-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let locks = home.appending(path: "thread-writer-locks")
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let lock = locks.appending(path: "\(thread).lock")
        try Data().write(to: lock)
        #expect(!CodexQueue.holds(pid: getpid(), thread: thread, home: home))

        let open = try FileHandle(forReadingFrom: lock)
        #expect(CodexQueue.holds(pid: getpid(), thread: thread, home: home))
        #expect(!CodexQueue.holds(pid: getpid(), thread: message, home: home))
        #expect(!CodexQueue.holds(pid: 0, thread: thread, home: home))
        try open.close()
        #expect(!CodexQueue.holds(pid: getpid(), thread: thread, home: home))
    }

    private func session(_ id: String? = nil, state: Session.State = .done, tty: String? = "/dev/ttys001",
                         updated: Date = .now) throws -> SessionStore.Item {
        var more: [String: Any] = ["agent": "codex"]
        if let tty { more["tty"] = tty }
        return try openSession(id ?? thread, socket: nil, state: state, updated: updated, more: more)
    }

    @Test func onlyAnOpenCodexSessionInTerminalTakesAMessage() throws {
        func takes(_ item: SessionStore.Item, _ others: [SessionStore.Item] = [], held: Bool = true) -> Bool {
            SessionInbox.takes(item, among: [item] + others) { _, _ in held }
        }
        let now = Date.now
        let item = try session(updated: now)
        #expect(takes(item))
        #expect(try takes(session(state: .running)))
        #expect(!takes(item, held: false))
        #expect(try !takes(session(state: .ended)))
        // The Codex app and a headless run have no terminal.
        #expect(try !takes(session(tty: nil)))
        // The same process went on to another conversation.
        #expect(try !takes(item, [session(message, updated: now.addingTimeInterval(5))]))
    }

    @Test func aMessageFromHereIsToldFromTheirOwn() {
        let record = #"{"timestamp":"2026-12-25T06:48:58.004Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"From AI Hub Bar: Reply with exactly: THREE"}]}}"#
        let sent = SessionTranscript.lines(fromJSONL: record)
        #expect(sent.map(\.text) == ["Reply with exactly: THREE"] && sent.first?.via == .hub)
        let typed = SessionTranscript.lines(fromJSONL: record.replacingOccurrences(of: "From AI Hub Bar: ", with: ""))
        #expect(typed.map(\.text) == ["Reply with exactly: THREE"] && typed.first?.via == nil)
    }

    /// A stand-in for `codex`: `queue` writes its arguments down and answers as Codex does (or with `failing`), and
    /// `app-server` takes the queued message back.
    private func fakeCodex(in folder: URL, failing: String? = nil) throws -> URL {
        let script = folder.appending(path: "codex")
        let answer = failing.map { "echo \"\($0)\" >&2; exit 1" } ?? "echo \"Queued message \(message) for thread $3.\""
        try """
        #!/bin/sh
        here="$(dirname "$0")"
        if [ "$1" = queue ]; then
          printf '%s\\n' "$@" "$CODEX_HOME" > "$here/queue.txt"
          \(answer)
          exit 0
        fi
        while read -r line; do
          case "$line" in
            *'"method":"initialize"'*) echo '{"id":1,"result":{}}' ;;
            *'thread/queue/delete'*) printf '%s\\n' "$line" >> "$here/delete.txt"; echo '{"id":2,"result":{"deleted":true}}' ;;
          esac
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func hosted(_ folder: URL, codex: URL) -> HostedSessions {
        let hosted = HostedSessions()
        hosted.directory = folder.appending(path: "hosted")
        hosted.sessionsDirectory = folder.appending(path: "sessions")
        hosted.codexHome = folder
        hosted.codexPath = { codex.path }
        hosted.queueWatchInterval = .milliseconds(20)
        return hosted
    }

    private func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "codex-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Codex's queue with the message still in it.
    private func queue(in home: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [home.appending(path: "queue_1.sqlite").path,
                             "CREATE TABLE queued_items (id TEXT PRIMARY KEY, thread_id TEXT); INSERT INTO queued_items VALUES ('\(message)', '\(thread)');"]
        try process.run()
        process.waitUntilExit()
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<250 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func theMessageGoesThroughCodexAndStaysWhileTheSessionIsOpen() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try hosted(folder, codex: fakeCodex(in: folder))
        hosted.codexHolds = { _, _ in true }
        try queue(in: folder)

        try await hosted.queue("  -n привет\u{1B}\nвторая  ", into: thread, pid: getpid())
        let sent = try String(contentsOf: folder.appending(path: "queue.txt"), encoding: .utf8)
        #expect(sent == "queue\n--thread\n\(thread)\n--message=From AI Hub Bar: -n привет\nвторая\n\(folder.path)/\n"
                || sent == "queue\n--thread\n\(thread)\n--message=From AI Hub Bar: -n привет\nвторая\n\(folder.path)\n")
        try await Task.sleep(for: .milliseconds(200))
        #expect(hosted.withdrawn.isEmpty && !FileManager.default.fileExists(atPath: folder.appending(path: "delete.txt").path))
    }

    @Test func aMessageLeftByAClosedSessionIsTakenBack() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try hosted(folder, codex: fakeCodex(in: folder))
        hosted.codexHolds = { _, _ in false }
        try queue(in: folder)

        try await hosted.queue("привет", into: thread, pid: getpid())
        await until { !hosted.withdrawn.isEmpty }
        #expect(hosted.withdrawn == [thread: ["привет"]])
        let asked = try String(contentsOf: folder.appending(path: "delete.txt"), encoding: .utf8)
        #expect(asked.contains(#""queuedSubmissionId":"\#(message)""#) && asked.contains(#""threadId":"\#(thread)""#))
    }

    @Test func aRefusalIsSaidInWords() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try fakeCodex(in: folder, failing: "error: unexpected argument '--thread' found")
        let hosted = hosted(folder, codex: old)
        await #expect(throws: CodexQueue.Failure.outdated) { try await hosted.queue("привет", into: thread, pid: getpid()) }

        hosted.codexPath = { nil }
        await #expect(throws: CodexQueue.Failure.noCodex) { try await hosted.queue("привет", into: thread, pid: getpid()) }
        hosted.codexPath = { folder.appending(path: "nothing").path }
        await #expect(throws: CodexQueue.Failure.noCodex) { try await hosted.queue("привет", into: thread, pid: getpid()) }
    }

    @Test func aDeviceWritesIntoAnOpenCodexSession() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let codex = try fakeCodex(in: folder)
        mac.hosted.codexHome = folder
        mac.hosted.codexPath = { codex.path }
        mac.hosted.codexHolds = { _, _ in true }
        mac.sessions.showDemo(items: [try session()], approvals: [:])
        let row = try #require(mac.state.collections()["sessions"]?.first)
        #expect(try Mobile.parseJSON(row.value.bytes).object?["inbox"] == .bool(true))

        #expect(await mac.send(.sessionSend(session: thread, text: "секретный текст")) == true)
        let sent = try String(contentsOf: folder.appending(path: "queue.txt"), encoding: .utf8)
        #expect(sent.contains("--message=From AI Hub Bar: секретный текст\n"))
        #expect(mac.noted.map(\.session) == [thread])
        #expect(!mac.lines.joined().contains("секретный") && !mac.noted.map(\.words).joined().contains("секретный"))
        #expect(await mac.send(.sessionInterrupt(session: thread)) == false)

        // Closed meanwhile: nothing goes, and nothing opens it.
        mac.hosted.codexHolds = { _, _ in false }
        try FileManager.default.removeItem(at: folder.appending(path: "queue.txt"))
        #expect(await mac.send(.sessionSend(session: thread, text: "ещё")) == false)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "queue.txt").path) && !mac.hosted.isHosted(thread))
    }

    @Test func aClosedSessionIsNotOpenedByAMessage() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try hosted(folder, codex: fakeCodex(in: folder))
        let store = SessionStore(directory: folder.appending(path: "sessions"), approvalsDirectory: folder.appending(path: "approvals"))
        #expect(await hosted.write("привет", into: thread, in: store) != nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "queue.txt").path))
        #expect(!hosted.isHosted(thread))
    }
}
