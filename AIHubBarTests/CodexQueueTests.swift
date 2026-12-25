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
        // A command line that couldn't be read.
        #expect(!CodexQueue.isInteractive([]))

        var buffer = withUnsafeBytes(of: Int32(2)) { Array($0) }
        buffer += Array("/opt/codex".utf8) + [0, 0, 0] + Array("codex".utf8) + [0] + Array("exec".utf8) + [0] + Array("HOME=/u".utf8) + [0]
            + Array("TERM_PROGRAM=Apple_Terminal".utf8) + [0]
        #expect(CodexQueue.parsedArguments(buffer) == ["codex", "exec"])
        #expect(CodexQueue.parsedArguments([1, 0]).isEmpty)
        #expect(CodexQueue.parsedEnvironment("TERM_PROGRAM", buffer) == "Apple_Terminal")
        #expect(CodexQueue.parsedEnvironment("TERM", buffer) == nil && CodexQueue.parsedEnvironment("HOME", [1, 0]) == nil)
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
                         updated: Date = .now, rollout: URL? = nil) throws -> SessionStore.Item {
        var more: [String: Any] = ["agent": "codex"]
        if let tty { more["tty"] = tty }
        if let rollout { more["transcript_path"] = rollout.path }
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
    /// `app-server` takes the queued message back, after as many refusals as the file `fails` counts.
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
            *'thread/queue/delete'*)
              printf '%s\\n' "$line" >> "$here/delete.txt"
              left=$(cat "$here/fails" 2>/dev/null || echo 0)
              if [ "$left" -gt 0 ]; then
                echo $((left - 1)) > "$here/fails"
                echo '{"id":2,"error":{"code":-32603,"message":"database is locked"}}'
              else
                echo '{"id":2,"result":{"deleted":true}}'
              fi ;;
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
        hosted.queueRetryInterval = .milliseconds(20)
        return hosted
    }

    private func turn(_ approval: String = "never", sandbox: String = "read-only") -> String {
        #"{"timestamp":"2026-12-25T06:47:16.751Z","type":"turn_context","payload":{"cwd":"/p","approval_policy":"\#(approval)","sandbox_policy":{"type":"\#(sandbox)"},"model":"gpt-6-luna"}}"#
    }

    private func applied(_ approval: String, profile: String) -> String {
        #"{"timestamp":"2026-12-25T06:47:16.751Z","ordinal":10,"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"\#(thread)","thread_settings":{"approval_policy":"\#(approval)","permission_profile":\#(profile)}}}"#
    }

    private let readOnly = #"{"type":"managed","file_system":{"type":"restricted","entries":[{"path":{"type":"special","value":{"kind":"root"}},"access":"read"}]},"network":"restricted"}"#

    private func rollout(in folder: URL, _ lines: [String]) throws -> URL {
        let url = folder.appending(path: "rollout-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    private func add(_ line: String, to url: URL) throws {
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data((line + "\n").utf8))
    }

    @Test func theModeIsTheNewestRecords() throws {
        func mode(_ line: String) -> CodexAccess? { CodexAccess.mode(Data(line.utf8)) }
        #expect(mode(turn("never", sandbox: "danger-full-access")) == .free)
        #expect(mode(turn("never", sandbox: "read-only")) == .limited)
        #expect(mode(turn("never", sandbox: "workspace-write")) == .limited)
        // With no sandbox only `untrusted` asks; anything else runs commands without a question.
        #expect(mode(turn("on-request", sandbox: "danger-full-access")) == .free)
        #expect(mode(turn("untrusted", sandbox: "danger-full-access")) == .limited)
        #expect(mode(turn("on-request", sandbox: "workspace-write")) == .limited)
        #expect(mode(turn("never", sandbox: "external-sandbox")) == .free)
        #expect(mode(turn("on-request", sandbox: "something-new")) == .unknown)
        let granular = #"{"type":"turn_context","payload":{"approval_policy":{"granular":{"sandbox_approval":true,"rules":true}},"sandbox_policy":{"type":"danger-full-access"}}}"#
        #expect(mode(granular) == .free)
        #expect(mode(applied("never", profile: #"{"type":"disabled"}"#)) == .free)
        #expect(mode(applied("on-request", profile: #"{"type":"external","network":"restricted"}"#)) == .free)
        #expect(mode(applied("on-request", profile: #"{"type":"managed","file_system":{"type":"unrestricted"}}"#)) == .free)
        #expect(mode(applied("on-request", profile: #"{"type":"managed","file_system":{"type":"restricted","entries":[{"path":{"type":"special","value":{"kind":"root"}},"access":"write"}]}}"#)) == .free)
        #expect(mode(applied("on-request", profile: #"{"type":"managed","file_system":{"type":"new-kind"}}"#)) == .unknown)
        #expect(mode(applied("on-request", profile: #"{"type":"new-kind"}"#)) == .unknown)
        #expect(mode(applied("never", profile: readOnly)) == .limited)
        // The two fields disagree: the freer one counts.
        func both(_ sandbox: String, _ profile: String) -> String {
            #"{"type":"turn_context","payload":{"approval_policy":"on-request","sandbox_policy":{"type":"\#(sandbox)"},"permission_profile":\#(profile)}}"#
        }
        #expect(mode(both("read-only", readOnly)) == .limited)
        #expect(mode(both("read-only", #"{"type":"disabled"}"#)) == .free)
        #expect(mode(both("danger-full-access", readOnly)) == .free)
        #expect(mode(both("read-only", #"{"type":"new-kind"}"#)) == .unknown)
        #expect(mode(#"{"type":"turn_context","payload":{"cwd":"/p"}}"#) == .unknown)
        #expect(mode(#"{"type":"turn_context","payload":{"approval_policy":"never"}}"#) == .unknown)
        // Said in the conversation, not a record.
        #expect(mode(#"{"type":"response_item","payload":{"type":"message","content":"turn_context thread_settings_applied"}}"#) == nil)

        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A long answer after the record: found from the end, over many pieces.
        let long = #"{"type":"response_item","payload":{"text":"\#(String(repeating: "я", count: 3000))"}}"#
        let url = try rollout(in: folder, [turn("never", sandbox: "danger-full-access"), turn(), long, long])
        #expect(CodexAccess.read(url, piece: 100)?.access == .limited)
        #expect(try CodexAccess.read(rollout(in: folder, [long]))?.access == nil)
        #expect(CodexAccess.read(folder.appending(path: "nothing.jsonl")) == nil)
    }

    @Test func aChangeOfModeInTheSessionIsSeen() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try rollout(in: folder, [turn()])
        let hosted = HostedSessions()
        let session = try self.session(rollout: url).session
        #expect(hosted.codexAccess(of: session) == .limited)
        try add(applied("never", profile: #"{"type":"disabled"}"#), to: url)
        #expect(hosted.codexAccess(of: session) == .free)
        // What follows says nothing of the mode: it stays.
        try add(#"{"type":"event_msg","payload":{"type":"token_count"}}"#, to: url)
        #expect(hosted.codexAccess(of: session) == .free)
        #expect(await hosted.codexAccessNow(of: session) == .free)
        try add(turn("on-request", sandbox: "workspace-write"), to: url)
        #expect(hosted.codexAccess(of: session) == .limited)
        #expect(await hosted.codexAccessNow(of: session) == .limited)
        #expect(try hosted.codexAccess(of: self.session().session) == .unknown)
    }

    @Test func aDeviceIsNotLetIntoASessionThatAsksNothing() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let codex = try fakeCodex(in: folder)
        mac.hosted.codexHome = folder
        mac.hosted.codexPath = { codex.path }
        mac.hosted.codexHolds = { _, _ in true }
        let queued = folder.appending(path: "queue.txt")
        func inbox() throws -> Bool {
            let row = try #require(mac.state.collections()["sessions"]?.first)
            return try Mobile.parseJSON(row.value.bytes).object?["inbox"] == .bool(true)
        }

        // A mode that can't be read, then one that asks for nothing.
        for url in [nil, try rollout(in: folder, [turn("never", sandbox: "danger-full-access")])] {
            mac.sessions.showDemo(items: [try session(rollout: url)], approvals: [:])
            #expect(try !inbox())
            #expect(await mac.send(.sessionSend(session: thread, text: "x")) == false)
            #expect(await mac.hosted.write("x", into: thread, in: mac.sessions, fromThisMac: false) != nil)
        }
        #expect(!FileManager.default.fileExists(atPath: queued.path) && mac.noted.isEmpty)
        // The person at this Mac writes into it all the same.
        #expect(await mac.hosted.write("x", into: thread, in: mac.sessions) == nil)
        #expect(FileManager.default.fileExists(atPath: queued.path))

        // The mode changes between the row and the message.
        let url = try rollout(in: folder, [turn()])
        mac.sessions.showDemo(items: [try session(rollout: url)], approvals: [:])
        #expect(try inbox())
        try FileManager.default.removeItem(at: queued)
        try add(turn("never", sandbox: "danger-full-access"), to: url)
        #expect(await mac.send(.sessionSend(session: thread, text: "x")) == false)
        #expect(!FileManager.default.fileExists(atPath: queued.path))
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

    @Test func aQueueThatCantBeReadIsStillWatched() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try hosted(folder, codex: fakeCodex(in: folder))
        var open = true
        hosted.codexHolds = { _, _ in open }
        let database = folder.appending(path: "queue_1.sqlite")
        try Data("not a database, as one that can't be read just now".utf8).write(to: database)
        #expect(CodexQueue.queued(message, home: folder) == .unknown)

        try await hosted.queue("привет", into: thread, pid: getpid())
        try await Task.sleep(for: .milliseconds(200))
        try FileManager.default.removeItem(at: database)
        try queue(in: folder)
        #expect(CodexQueue.queued(message, home: folder) == .waiting)
        #expect(CodexQueue.queued(thread, home: folder) == .gone)
        open = false
        await until { !hosted.withdrawn.isEmpty }
        #expect(hosted.withdrawn == [thread: ["привет"]] && hosted.stuck.isEmpty)
    }

    @Test func aMessageNotTakenBackAtOnceIsTriedAgain() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try hosted(folder, codex: fakeCodex(in: folder))
        hosted.codexHolds = { _, _ in false }
        try queue(in: folder)
        try Data("2\n".utf8).write(to: folder.appending(path: "fails"))

        try await hosted.queue("привет", into: thread, pid: getpid())
        await until { !hosted.withdrawn.isEmpty }
        let asked = try String(contentsOf: folder.appending(path: "delete.txt"), encoding: .utf8)
        #expect(asked.split(separator: "\n").count == 3)
        #expect(hosted.withdrawn == [thread: ["привет"]] && hosted.stuck.isEmpty)
    }

    @Test func aMessageThatCantBeTakenBackIsSaidToStay() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hosted = try hosted(folder, codex: fakeCodex(in: folder))
        hosted.codexHolds = { _, _ in false }
        try queue(in: folder)
        try Data("100\n".utf8).write(to: folder.appending(path: "fails"))

        try await hosted.queue("привет", into: thread, pid: getpid())
        await until { !hosted.stuck.isEmpty }
        #expect(hosted.stuck == [thread: [message]] && hosted.withdrawn.isEmpty)
        let asked = try String(contentsOf: folder.appending(path: "delete.txt"), encoding: .utf8)
        #expect(asked.split(separator: "\n").count == HostedSessions.queueDeleteAttempts)
        // Gone later (the session was opened again): the line goes too.
        try FileManager.default.removeItem(at: folder.appending(path: "queue_1.sqlite"))
        let empty = Process()
        empty.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        empty.arguments = [folder.appending(path: "queue_1.sqlite").path, "CREATE TABLE queued_items (id TEXT PRIMARY KEY);"]
        try empty.run()
        empty.waitUntilExit()
        await until { hosted.stuck[thread]?.isEmpty != false }
        #expect(hosted.stuck[thread]?.isEmpty != false)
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
        mac.sessions.showDemo(items: [try session(rollout: rollout(in: folder, [turn()]))], approvals: [:])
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
