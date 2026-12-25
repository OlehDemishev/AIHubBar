import Darwin
import Foundation
import Testing
@testable import AIHubBar

/// Codex's background service (`CodexDaemon`, SPEC-session-window «Codex»): what is read from it, which window a thread
/// is in, and the messages held until Codex is free. The service is a stand-in on a temporary socket; its answers are
/// shaped as codex-cli 0.180.0's own (2026-12-25).
@MainActor
@Suite(.serialized)
struct CodexDaemonTests {
    private let thread = "01a2ae08-a7d1-7623-9db8-ed1b1797561e"
    private let other = "01a2ae0e-4edd-7841-b13f-211ddbf54b30"
    private let message = "01a2abf4-5d5d-7462-96cf-1aec6a364c11"

    /// The service on a socket of its own, linked from a Codex folder as the real one is.
    final class FakeDaemon: @unchecked Sendable {
        struct FakeThread {
            var status = "idle"
            var parent: String?
            /// The window's tool server; nil — a thread of another client.
            var url: String? = "http://127.0.0.1:59171/mcp"
            var noParentKey = false
            var noStatus = false
        }

        let home: URL
        private let path = "/tmp/ahb-\(UUID().uuidString.prefix(8)).sock"
        private let lock = NSLock()
        private var listener: Int32 = -1
        private var _threads: [String: FakeThread] = [:]
        private var _asked: [(method: String, params: [String: Any])] = []
        var silent = false
        var deleted: Bool? = true

        var threads: [String: FakeThread] {
            get { lock.withLock { _threads } }
            set { lock.withLock { _threads = newValue } }
        }
        var asked: [(method: String, params: [String: Any])] { lock.withLock { _asked } }

        init(home: URL) throws {
            self.home = home
            let control = home.appending(path: "app-server-control")
            try FileManager.default.createDirectory(at: control, withIntermediateDirectories: true)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            try #require(bound == 0 && listen(listener, 8) == 0)
            try FileManager.default.createSymbolicLink(atPath: CodexDaemon.socketURL(home: home).path, withDestinationPath: path)
            let descriptor = listener
            Thread.detachNewThread { [weak self] in
                while true {
                    let client = accept(descriptor, nil, nil)
                    guard client >= 0 else { return }
                    var on: Int32 = 1
                    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    Thread.detachNewThread { self?.serve(client) }
                }
            }
        }

        func stop() {
            close(listener)
            unlink(path)
        }

        private func serve(_ client: Int32) {
            defer { close(client) }
            var buffer: [UInt8] = []
            func more() -> Bool {
                var piece = [UInt8](repeating: 0, count: 65536)
                let count = read(client, &piece, piece.count)
                guard count > 0 else { return false }
                buffer += piece.prefix(count)
                return true
            }
            func take(_ count: Int) -> [UInt8]? {
                while buffer.count < count { guard more() else { return nil } }
                defer { buffer.removeFirst(count) }
                return Array(buffer.prefix(count))
            }
            func put(_ bytes: [UInt8]) {
                _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            }
            /// A frame as a server sends it: unmasked.
            func frame(_ data: Data, opcode: UInt8 = 1) {
                var out: [UInt8] = [0x80 | opcode]
                if data.count < 126 {
                    out.append(UInt8(data.count))
                } else if data.count < 65536 {
                    out += [126, UInt8(data.count >> 8), UInt8(data.count & 0xFF)]
                } else {
                    out.append(127)
                    out += withUnsafeBytes(of: UInt64(data.count).bigEndian) { Array($0) }
                }
                put(out + Array(data))
            }
            while !buffer.contains(array: Array("\r\n\r\n".utf8)) { guard more() else { return } }
            buffer = []
            put(Array("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n".utf8))
            while true {
                guard let head = take(2) else { return }
                var length = Int(head[1] & 0x7F)
                if length == 126, let wide = take(2) { length = Int(wide[0]) << 8 | Int(wide[1]) }
                guard let mask = take(4), let payload = take(length) else { return }
                let data = Data(payload.enumerated().map { $1 ^ mask[$0 % 4] })
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let method = object["method"] as? String else { return }
                let params = object["params"] as? [String: Any] ?? [:]
                lock.withLock { _asked.append((method, params)) }
                guard let id = object["id"] as? Int, !silent else { continue }
                // A ping and a notification come between, as they may.
                frame(Data(), opcode: 9)
                frame(Data(#"{"method":"account/updated","params":{}}"#.utf8))
                let reply: [String: Any] = answer(method, params).map { ["id": id, "result": $0] }
                    ?? ["id": id, "error": ["code": -32601, "message": "no"]]
                frame((try? JSONSerialization.data(withJSONObject: reply)) ?? Data())
            }
        }

        private func answer(_ method: String, _ params: [String: Any]) -> [String: Any]? {
            let threads = self.threads
            let id = params["threadId"] as? String ?? ""
            switch method {
            case "initialize": return [:]
            case "thread/loaded/list": return ["data": Array(threads.keys), "nextCursor": NSNull()]
            case "thread/read":
                guard let found = threads[id] else { return nil }
                var thread: [String: Any] = ["id": id, "preview": String(repeating: "я", count: 40_000)]
                if !found.noStatus { thread["status"] = ["type": found.status] }
                if !found.noParentKey { thread["parentThreadId"] = found.parent ?? NSNull() as Any }
                return ["thread": thread]
            case "mcpServerStatus/list":
                // Only ever asked by name; a server the thread hasn't is an empty list, not an error.
                guard let found = threads[id], let name = params["serverName"] as? String else { return nil }
                var servers: [[String: Any]] = []
                if name == "codex_tui", let url = found.url {
                    servers.append(["name": name, "httpUrl": url, "runtimeStatus": "connected"])
                }
                return ["data": servers, "nextCursor": NSNull()]
            case "thread/queue/delete": return deleted.map { ["deleted": $0] }
            default: return nil
            }
        }
    }

    private func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "codex-daemon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func daemon() throws -> FakeDaemon { try FakeDaemon(home: temporary()) }

    private func remove(_ daemon: FakeDaemon) {
        daemon.stop()
        try? FileManager.default.removeItem(at: daemon.home)
    }

    /// Ports 59171 and 59172 have a window each.
    private func windows(_ host: String, _ port: Int) -> CodexWindow? {
        [59171: CodexWindow(pid: 501, tty: "/dev/ttys001"), 59172: CodexWindow(pid: 502, tty: "/dev/ttys002")][port]
    }

    private func look(_ daemon: FakeDaemon, timeout: TimeInterval = 5) -> CodexDaemonState? {
        CodexDaemon.state(home: daemon.home, window: windows, timeout: timeout)
    }

    private let first = CodexWindow(pid: 501, tty: "/dev/ttys001")

    // MARK: Reading the service

    @Test func theServiceIsReadAsItSaysIt() throws {
        let daemon = try daemon()
        defer { remove(daemon) }
        let busy = UUID().uuidString, app = UUID().uuidString, agent = UUID().uuidString, asleep = UUID().uuidString
        daemon.threads = [
            thread: .init(),
            busy: .init(status: "active", url: "http://127.0.0.1:59172/mcp"),
            app: .init(url: nil),
            agent: .init(parent: thread),
            asleep: .init(status: "notLoaded"),
        ]
        let state = try #require(look(daemon))
        #expect(state.reading(thread) == .idle(first))
        #expect(state.reading(busy) == .busy(CodexWindow(pid: 502, tty: "/dev/ttys002")))
        // Another client's thread and a subagent's are loaded, but in no window.
        #expect(state.reading(app) == .closed && state.reading(agent) == .closed)
        #expect(state.loaded == [thread, busy, app, agent])
        #expect(Set(state.threads.keys) == [thread, busy])
        #expect(state.daemonPID == getpid())

        let asked = daemon.asked
        #expect(Set(asked.map(\.method)) == ["initialize", "initialized", "thread/loaded/list", "thread/read", "mcpServerStatus/list"])
        #expect(asked.filter { $0.method == "thread/read" }.allSatisfy { $0.params["includeTurns"] as? Bool == false })
        let servers = asked.filter { $0.method == "mcpServerStatus/list" }
        #expect(!servers.isEmpty && servers.allSatisfy { $0.params["serverName"] as? String == "codex_tui" })
    }

    @Test func aWindowWithTwoThreadsTakesNothing() throws {
        let daemon = try daemon()
        defer { remove(daemon) }
        daemon.threads = [thread: .init(), other: .init()]
        let state = try #require(look(daemon))
        #expect(state.reading(thread) == .shared(first) && state.reading(other) == .shared(first))
        // A subagent in the same window does not make it two.
        daemon.threads = [thread: .init(), other: .init(parent: thread)]
        #expect(try #require(look(daemon)).reading(thread) == .idle(first))
    }

    @Test func onlyALoopbackAddressNamesAWindow() throws {
        #expect(CodexDaemon.loopback("http://127.0.0.1:59171/mcp")! == ("127.0.0.1", 59171))
        #expect(CodexDaemon.loopback("http://[::1]:5/mcp")! == ("::1", 5))
        for foreign in ["http://10.0.0.1:59171/mcp", "https://127.0.0.1:59171/mcp", "http://example.com:59171",
                        "http://localhost:59171", "http://127.0.0.1/mcp", "http://a@127.0.0.1:59171", "file:///tmp", ""] {
            #expect(CodexDaemon.loopback(foreign) == nil, "\(foreign)")
        }
        let daemon = try daemon()
        defer { remove(daemon) }
        daemon.threads = [thread: .init(url: "http://10.0.0.1:59171/mcp"),
                          // Nothing listens there.
                          other: .init(url: "http://127.0.0.1:40000/mcp")]
        let state = try #require(look(daemon))
        #expect(state.reading(thread) == .closed && state.reading(other) == .closed)
    }

    @Test func whatIsNotUnderstoodIsANo() throws {
        let daemon = try daemon()
        defer { remove(daemon) }
        daemon.threads = [thread: .init(noStatus: true)]
        #expect(look(daemon) == nil)
        daemon.threads = [thread: .init(noParentKey: true)]
        #expect(try #require(look(daemon)).reading(thread) == .unreadable(first))
        daemon.threads = [thread: .init(status: "systemError")]
        #expect(try #require(look(daemon)).reading(thread) == .unreadable(first))
        daemon.threads = [thread: .init()]
        daemon.silent = true
        let start = Date.now
        #expect(look(daemon, timeout: 0.3) == nil)
        #expect(Date.now.timeIntervalSince(start) < 3)
    }

    @Test func onlyASocketThatIsThereIsAsked() throws {
        let home = try temporary()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(CodexDaemon.socketPath(home: home) == nil && CodexDaemon.state(home: home) == nil)
        try FileManager.default.createDirectory(at: home.appending(path: "app-server-control"), withIntermediateDirectories: true)
        try Data().write(to: CodexDaemon.socketURL(home: home))
        #expect(CodexDaemon.socketPath(home: home) == nil)
        #expect(CodexDaemon.delete(message, thread: thread, home: home) == .failed)
    }

    @Test func aQueuedMessageIsTakenBackThroughTheService() throws {
        let daemon = try daemon()
        defer { remove(daemon) }
        #expect(CodexDaemon.delete(message, thread: thread, home: daemon.home) == .deleted)
        let asked = try #require(daemon.asked.last)
        #expect(asked.method == "thread/queue/delete" && asked.params["queuedSubmissionId"] as? String == message
                && asked.params["threadId"] as? String == thread)
        daemon.deleted = false
        #expect(CodexDaemon.delete(message, thread: thread, home: daemon.home) == .notThere)
        daemon.deleted = nil
        #expect(CodexDaemon.delete(message, thread: thread, home: daemon.home) == .failed)
    }

    @Test func theServiceIsToldByItsCommandLine() {
        #expect(CodexDaemon.isService(["/c/codex", "app-server", "--listen", "unix://", "--managed-daemon"]))
        #expect(CodexDaemon.isService(["codex", "app-server", "--listen", "unix:///tmp/x"]))
        // AI Hub Bar's own and a window.
        #expect(!CodexDaemon.isService(["codex", "app-server", "--disable", "hooks"]))
        #expect(!CodexDaemon.isService(["codex", "resume", "unix:"]) && !CodexDaemon.isService([]))
    }

    // MARK: The window's process

    @Test func theWindowIsTheCodexListeningOnThePort() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 1) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        try #require(bound)
        let port = Int(UInt16(bigEndian: address.sin_port))
        #expect(CodexProcesses.listens(getpid(), host: "127.0.0.1", port: port))
        #expect(!CodexProcesses.listens(getpid(), host: "::1", port: port))
        #expect(!CodexProcesses.listens(getpid(), host: "127.0.0.1", port: port + 1))
        #expect(CodexProcesses.ofThisUser().contains(getpid()))

        func window(isCodex: Bool, tty: String?) -> CodexWindow? {
            CodexProcesses.window(host: "127.0.0.1", port: port, among: [getpid()], isCodex: { _ in isCodex }, terminal: { _ in tty })
        }
        #expect(window(isCodex: true, tty: "/dev/ttys009") == CodexWindow(pid: getpid(), tty: "/dev/ttys009"))
        #expect(window(isCodex: false, tty: "/dev/ttys009") == nil)
        // With no terminal it is no window.
        #expect(window(isCodex: true, tty: nil) == nil)
        #expect(!CodexProcesses.isCodex(getpid()))
    }

    // MARK: Rows

    private func row(_ id: String? = nil, pid: Int32? = 999, updated: Date = .now.addingTimeInterval(-60)) throws -> SessionStore.Item {
        try openSession(id ?? thread, socket: nil, pid: pid, updated: updated, more: ["agent": "codex"])
    }

    private func state(_ threads: [String: CodexDaemonState.Thread], loaded: Set<String>? = nil, taken: Date = .now) -> CodexDaemonState {
        CodexDaemonState(threads: threads, loaded: loaded ?? Set(threads.keys), daemonPID: 999, taken: taken)
    }

    private func shown(_ activity: CodexDaemonState.Activity = .idle, window: CodexWindow? = nil) -> CodexDaemonState.Thread {
        CodexDaemonState.Thread(window: window ?? first, activity: activity)
    }

    @Test func aRowOfTheServiceIsOverWhenNoWindowShowsIt() throws {
        let session = try row().session
        func alive(_ state: CodexDaemonState?, window: Bool = true, process: Bool? = true, of session: Session) -> Bool? {
            CodexLook(state: state, isWindowAlive: { _ in window }, isService: { $0 == 999 }).alive(session, process: process)
        }
        #expect(alive(state([thread: shown()]), of: session) == true)
        // Its window closed: the service keeps the thread a while, then drops it.
        #expect(alive(state([thread: .init(window: nil, activity: .idle)]), of: session) == false)
        #expect(alive(state([thread: shown()]), window: false, of: session) == false)
        #expect(alive(state([:]), of: session) == false)
        // Another client's thread: no window to speak of.
        #expect(alive(state([:], loaded: [thread]), of: session) == true)
        // No answer, or one from before the row's last sign of life: nothing changes.
        #expect(alive(nil, of: session) == true)
        #expect(alive(state([:], taken: .now.addingTimeInterval(-600)), of: session) == true)
        // The service restarted and the row still names the old one.
        #expect(alive(state([thread: shown()]), process: false, of: session) == true)
        // A window without the service keeps its own process.
        #expect(try alive(state([:]), of: row(pid: getpid()).session) == true)
    }

    @Test func aRowOfTheServiceIsShownWhereItsWindowIs() throws {
        // What a hook run by the service records: no terminal, and the program the service was started from.
        let session = try openSession(thread, socket: nil, pid: 999, updated: .now,
                                      more: ["agent": "codex", "tty": NSNull(), "term_program": "claude-desktop"]).session
        let terminal = CodexWindow(pid: 501, tty: "/dev/ttys001", program: "Apple_Terminal")
        func placed(_ state: CodexDaemonState?, window: Bool = true, _ session: Session) -> [String?] {
            let row = CodexLook(state: state, isWindowAlive: { _ in window }, isService: { $0 == 999 }).placed(session)
            return [row.tty, row.termProgram]
        }
        #expect(placed(state([thread: shown(window: terminal)]), session) == ["/dev/ttys001", "Apple_Terminal"])
        #expect(CodexLook(state: state([thread: shown(window: terminal)]), isWindowAlive: { _ in true }, isService: { _ in true })
            .placed(session).isInTerminalApp)
        // No window, or no word yet: not the service's own program.
        #expect(placed(state([thread: shown(window: terminal)]), window: false, session) == [nil, nil])
        #expect(placed(nil, session) == [nil, nil])
        // A window without the service keeps what its hook recorded.
        let own = try row(pid: getpid()).session
        #expect(placed(state([thread: shown(window: terminal)]), own) == [own.tty, own.termProgram])
    }

    @Test func aLinkFindsTheWindowAsTheListDoes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "codex-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let records = folder.appending(path: "sessions")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let record: [String: Any] = ["session_id": thread, "cwd": "/p/Ambo", "project": "Ambo", "state": "done", "agent": "codex",
                                     "claude_pid": 999, "term_program": "claude-desktop", "updated_at": Date.now.ISO8601Format()]
        try JSONSerialization.data(withJSONObject: record).write(to: records.appending(path: "\(thread).json"))
        let store = SessionStore(directory: records, approvalsDirectory: folder.appending(path: "approvals"))
        store.codexWindows.isService = { $0 == 999 }
        store.codexWindows.isWindowAlive = { _ in true }
        let answer = state([thread: shown(window: CodexWindow(pid: 501, tty: "/dev/ttys001", program: "Apple_Terminal"))])
        store.codexWindows.read = { _ in answer }
        await store.codexWindows.refresh()
        let session = try #require(store.sessionNow(thread))
        #expect(session.tty == "/dev/ttys001" && session.isInTerminalApp)
        #expect(store.sessionNow(other) == nil)
    }

    @Test func aHookAfterTheLastWordIsAskedAboutBeforeItIsShown() async throws {
        let windows = CodexWindows()
        windows.isService = { $0 == 999 }
        let old = state([:], taken: .now.addingTimeInterval(-30))
        windows.read = { _ in old }
        // Before the first word, and for a row newer than it.
        let fresh = try row(updated: .now)
        #expect(windows.cantTell(fresh))
        await windows.refresh()
        #expect(windows.cantTell(fresh))
        #expect(try !windows.cantTell(row(updated: .now.addingTimeInterval(-60))))
        // A window without the service, and one the word already shows a window for.
        #expect(try !windows.cantTell(row(pid: getpid(), updated: .now)))
        let shownNow = state([thread: shown()], taken: .now.addingTimeInterval(-30))
        windows.read = { _ in shownNow }
        windows.isWindowAlive = { _ in true }
        let again = CodexWindows()
        again.isService = windows.isService
        again.read = windows.read
        await again.refresh()
        #expect(!again.cantTell(fresh))
    }

    @Test func rowsOfOneServiceEachTakeForTheirOwnWindow() async throws {
        let hosted = HostedSessions()
        hosted.codexWindows.isWindowAlive = { _ in true }
        hosted.codexWindows.isService = { $0 == 999 }
        hosted.codexHolds = { _, _ in false }
        let now = Date.now
        let items = [try row(updated: now), try row(other, updated: now.addingTimeInterval(5))]
        func takes(_ threads: [String: CodexDaemonState.Thread], taken: Date = .now) async -> [Bool] {
            let answer = state(threads, taken: taken)
            hosted.codexWindows.read = { _ in answer }
            await hosted.codexWindows.refresh()
            return items.map { hosted.takesMessage($0, among: items) }
        }
        let second = CodexWindow(pid: 502, tty: "/dev/ttys002")
        let each = await takes([thread: shown(), other: shown(.busy, window: second)])
        let shared = await takes([thread: shown(), other: shown()])
        let unreadable = await takes([thread: shown(.unknown)])
        #expect(each == [true, true])
        #expect(shared == [false, false] && unreadable == [false, false])
        // An old word shows no field.
        hosted.codexWindows = CodexWindows()
        hosted.codexWindows.isWindowAlive = { _ in true }
        hosted.codexWindows.isService = { $0 == 999 }
        let old = await takes([thread: shown()], taken: .now.addingTimeInterval(-120))
        #expect(old == [false, false])
    }

    @Test func aThreadOfTheServiceIsOpenWhileItsLockIsHeld() throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["session_id": thread, "agent": "codex", "claude_pid": 999, "state": "done",
                                                    "cwd": "/p", "updated_at": Date.now.ISO8601Format()])
            .write(to: folder.appending(path: "\(thread).json"))
        func open(service: Bool, held: Bool) -> Bool? {
            OpenSessions.isOpen(thread, records: folder, isAlive: { _ in true }, isCodexService: { _ in service },
                                codexHeld: { _ in held })
        }
        #expect(open(service: true, held: false) == false)
        #expect(open(service: true, held: true) == true)
        #expect(open(service: false, held: false) == true)
    }

    // MARK: Held messages

    /// What the service says, changed by the test while AI Hub Bar asks.
    final class Word: @unchecked Sendable {
        private let lock = NSLock()
        private var _threads: [String: CodexDaemonState.Thread] = [:]
        private var _alive = true
        var threads: [String: CodexDaemonState.Thread] {
            get { lock.withLock { _threads } }
            set { lock.withLock { _threads = newValue } }
        }
        var alive: Bool {
            get { lock.withLock { _alive } }
            set { lock.withLock { _alive = newValue } }
        }
    }

    /// A stand-in for `codex queue`: each message is written down.
    private func fakeCodex(in folder: URL, failing: Bool = false) throws -> URL {
        let script = folder.appending(path: "codex")
        let answer = failing ? "echo 'Error: no' >&2; exit 1" : "echo \"Queued message \(message) for thread $3.\""
        try """
        #!/bin/sh
        printf '%s\\n' "$4" >> "$(dirname "$0")/queue.txt"
        \(answer)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// Codex's queue: empty — it read the message; `holding` — it still waits.
    private func queue(in home: URL, holding: Bool = false) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        let row = holding ? "INSERT INTO queued_items VALUES ('\(message)', '\(thread)');" : ""
        process.arguments = [home.appending(path: "queue_1.sqlite").path,
                             "CREATE TABLE IF NOT EXISTS queued_items (id TEXT PRIMARY KEY, thread_id TEXT); \(row)"]
        try process.run()
        process.waitUntilExit()
    }

    private func hosted(_ folder: URL, word: Word, codex: URL, on hosted: HostedSessions = HostedSessions()) -> HostedSessions {
        hosted.directory = folder.appending(path: "hosted")
        hosted.codexHome = folder
        hosted.codexPath = { codex.path }
        hosted.codexHolds = { _, _ in false }
        hosted.queueWatchInterval = .milliseconds(20)
        hosted.queueRetryInterval = .milliseconds(20)
        hosted.settleInterval = .milliseconds(5)
        hosted.codexWindows.read = { _ in
            CodexDaemonState(threads: word.threads, loaded: Set(word.threads.keys), daemonPID: 999, taken: .now)
        }
        hosted.codexWindows.isWindowAlive = { _ in word.alive }
        hosted.codexWindows.isService = { $0 == 999 }
        return hosted
    }

    private func sent(_ folder: URL) -> [String] {
        ((try? String(contentsOf: folder.appending(path: "queue.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.replacingOccurrences(of: "--message=From AI Hub Bar: ", with: "") }
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A folder with a queue, a word with the thread in the first window, and the sessions that use them.
    private func setUp(_ activity: CodexDaemonState.Activity, failing: Bool = false) async throws
        -> (folder: URL, word: Word, hosted: HostedSessions, item: SessionStore.Item) {
        let folder = try temporary()
        try queue(in: folder)
        let word = Word()
        word.threads = [thread: shown(activity)]
        let hosted = try hosted(folder, word: word, codex: fakeCodex(in: folder, failing: failing))
        await hosted.codexWindows.refresh()
        return (folder, word, hosted, try row())
    }

    @Test func aFreeCodexGetsTheMessageAtOnce() async throws {
        let (folder, _, hosted, item) = try await setUp(.idle)
        defer { try? FileManager.default.removeItem(at: folder) }
        let problem = await hosted.hold("  привет ", for: item, fromDevice: false)
        #expect(problem == nil)
        #expect(sent(folder) == ["привет"])
        #expect(hosted.held.isEmpty && hosted.returned.isEmpty)
    }

    @Test func aBusyCodexIsWaitedForAndTheOrderKept() async throws {
        let (folder, word, hosted, item) = try await setUp(.busy)
        defer { try? FileManager.default.removeItem(at: folder) }
        let answer1 = await hosted.hold("один", for: item, fromDevice: false)
        #expect(answer1 == nil)
        let answer2 = await hosted.hold("два", for: item, fromDevice: false)
        #expect(answer2 == nil)
        let answer3 = await hosted.hold("три", for: item, fromDevice: false)
        #expect(answer3 == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(sent(folder).isEmpty)
        #expect(hosted.held[thread]?.map(\.text) == ["один", "два", "три"])
        // Cancelled: its text comes back, and it never goes.
        let second = try #require(hosted.held[thread]?[1])
        #expect(hosted.cancelHeld(second.id, in: thread) == "два")
        word.threads = [thread: shown()]
        await until { hosted.held.isEmpty && sent(folder).count == 2 }
        #expect(sent(folder) == ["один", "три"])
        #expect(hosted.returned.isEmpty)
    }

    @Test func aWindowClosedWhileItWaitsGivesTheTextBack() async throws {
        let (folder, word, hosted, item) = try await setUp(.busy)
        defer { try? FileManager.default.removeItem(at: folder) }
        let answer4 = await hosted.hold("привет", for: item, fromDevice: false)
        #expect(answer4 == nil)
        word.alive = false
        await until { !hosted.returned.isEmpty }
        #expect(hosted.returned[thread]?.map(\.reason) == [.windowClosed])
        #expect(hosted.returned[thread]?.map(\.text) == ["привет"])
        #expect(hosted.held.isEmpty && sent(folder).isEmpty)
        hosted.dismissReturned(try #require(hosted.returned[thread]?.first?.id), in: thread)
        #expect(hosted.returned.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "hosted/codex-held.json").path))
    }

    @Test func aWindowTheServiceNoLongerNamesGivesTheTextBack() async throws {
        let (folder, word, hosted, item) = try await setUp(.busy)
        defer { try? FileManager.default.removeItem(at: folder) }
        let answer5 = await hosted.hold("привет", for: item, fromDevice: false)
        #expect(answer5 == nil)
        // The thread moved to another window: the message was not written for it.
        word.threads = [thread: shown(window: CodexWindow(pid: 502, tty: "/dev/ttys002"))]
        await until { !hosted.returned.isEmpty }
        #expect(hosted.returned[thread]?.map(\.reason) == [.windowClosed] && sent(folder).isEmpty)
    }

    @Test func whatWaitedAtTheQuitIsShownAndNeverSent() async throws {
        let (folder, word, hosted, item) = try await setUp(.busy)
        defer { try? FileManager.default.removeItem(at: folder) }
        let answer6 = await hosted.hold("привет", for: item, fromDevice: false)
        #expect(answer6 == nil)
        hosted.quit(keep: true)
        let file = folder.appending(path: "hosted/codex-held.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)

        let next = try self.hosted(folder, word: word, codex: fakeCodex(in: folder))
        word.threads = [thread: shown()]
        next.restoreHeld()
        try await Task.sleep(for: .milliseconds(150))
        #expect(next.returned[thread]?.map(\.reason) == [.appQuit] && next.held.isEmpty)
        #expect(sent(folder).isEmpty)
        // Shown again after one more launch, and only once.
        next.restoreHeld()
        #expect(next.returned[thread]?.count == 1)
    }

    @Test func aDeviceIsCheckedAgainWhenItsTurnComes() async throws {
        let (folder, word, hosted, _) = try await setUp(.busy)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rollout = folder.appending(path: "rollout.jsonl")
        func turn(_ sandbox: String) throws {
            try Data((#"{"type":"turn_context","payload":{"approval_policy":"on-request","sandbox_policy":{"type":"\#(sandbox)"}}}"# + "\n").utf8)
                .write(to: rollout)
        }
        try turn("read-only")
        let item = try openSession(thread, socket: nil, pid: 999, more: ["agent": "codex", "transcript_path": rollout.path])
        let answer7 = await hosted.hold("привет", for: item, fromDevice: true)
        #expect(answer7 == nil)
        // The person took the sandbox away while it waited.
        try turn("danger-full-access")
        word.threads = [thread: shown()]
        await until { !hosted.returned.isEmpty }
        #expect(hosted.returned[thread]?.map(\.reason) == [.noSandbox] && sent(folder).isEmpty)
    }

    @Test func aFailureAtOnceIsSaidToTheCaller() async throws {
        let (folder, _, hosted, item) = try await setUp(.idle, failing: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let answer8 = await hosted.hold("привет", for: item, fromDevice: false)
        #expect(answer8 == CodexQueue.Failure.refused.errorDescription)
        #expect(hosted.held.isEmpty && hosted.returned.isEmpty)
    }

    @Test func aMessageCodexDidNotTakeBecauseItGotBusyWaitsHereAgain() async throws {
        let daemon = try daemon()
        defer { remove(daemon) }
        let folder = daemon.home
        try queue(in: folder, holding: true)
        let word = Word()
        word.threads = [thread: shown()]
        let script = try fakeCodex(in: folder)
        // As `codex queue` returns, the thread is answering something typed in the window.
        try String(contentsOf: script, encoding: .utf8)
            .appending("\ntouch \"$(dirname \"$0\")/busy\"\n").write(to: script, atomically: true, encoding: .utf8)
        let hosted = hosted(folder, word: word, codex: script)
        hosted.codexWindows.read = { _ in
            let busy = FileManager.default.fileExists(atPath: folder.appending(path: "busy").path)
            return CodexDaemonState(threads: [self.threadID: .init(window: CodexWindow(pid: 501, tty: "t"), activity: busy ? .busy : .idle)],
                                    loaded: [self.threadID], daemonPID: 999, taken: .now)
        }
        await hosted.codexWindows.refresh()
        let answer9 = await hosted.hold("привет", for: try row(), fromDevice: false)
        #expect(answer9 == nil)
        await until { hosted.held[thread]?.isEmpty == false }
        #expect(hosted.held[thread]?.map(\.text) == ["привет"])
        #expect(daemon.asked.contains { $0.method == "thread/queue/delete" })
        #expect(hosted.returned.isEmpty && sent(folder).count == 1)
        hosted.quit(keep: true)
    }

    private nonisolated var threadID: String { "01a2ae08-a7d1-7623-9db8-ed1b1797561e" }

    @Test func theWindowsWriteGoesThroughTheService() async throws {
        let (folder, _, hosted, item) = try await setUp(.idle)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SessionStore(directory: folder.appending(path: "sessions"), approvalsDirectory: folder.appending(path: "approvals"))
        store.showDemo(items: [item], approvals: [:])
        let answer10 = await hosted.write("привет", into: thread, in: store)
        #expect(answer10 == nil)
        #expect(sent(folder) == ["привет"])
    }
}

private extension Array where Element == UInt8 {
    func contains(array: [UInt8]) -> Bool {
        count >= array.count && (0...(count - array.count)).contains { Array(self[$0..<($0 + array.count)]) == array }
    }
}
