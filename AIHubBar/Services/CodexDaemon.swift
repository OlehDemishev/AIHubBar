import Darwin
import Foundation

/// The few things AI Hub Bar asks Codex's background service (`codex app-server` on a Unix socket). Since codex-cli
/// 0.180.0 it holds the threads of the Terminal windows: a window is only its client, so who has a thread open and
/// whether it is answering is asked there (docs/specs/SPEC-session-window.md, «Codex»). Only a socket that is already
/// there and is this user's is connected to; the service is never started, updated or stopped. Anything unexpected —
/// no answer, an unknown value, a missing field — is a «no».
enum CodexDaemon {
    /// The only methods asked. `thread/read` goes without the conversation.
    enum Method: String {
        case initialize
        case loaded = "thread/loaded/list"
        case read = "thread/read"
        case servers = "mcpServerStatus/list"
        case delete = "thread/queue/delete"
    }

    enum Failure: Error { case noSocket, refused, timedOut, unexpected }

    /// How long one look at the service may take in all.
    static let timeout: TimeInterval = 10
    /// The tool server each Terminal window runs on a loopback port of its own, for its threads.
    static let windowServer = "codex_tui"

    static func socketURL(home: URL) -> URL { home.appending(path: "app-server-control/app-server-control.sock") }

    /// Where the socket is, when it is there and this user's (the path in Codex's folder is a link to it).
    static func socketPath(home: URL) -> String? {
        let link = socketURL(home: home).path
        var info = stat()
        guard lstat(link, &info) == 0, info.st_uid == getuid(), let resolved = realpath(link, nil) else { return nil }
        defer { free(resolved) }
        let path = String(cString: resolved)
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { return nil }
        return path
    }

    /// Whether this is the background service's own command line: what a hook finds above itself in a session it holds.
    static func isService(_ arguments: [String]) -> Bool {
        let own = arguments.dropFirst()
        return own.contains("app-server") && (own.contains("--managed-daemon") || own.contains { $0.hasPrefix("unix:") })
    }

    static func isService(pid: Int32) -> Bool { isService(CodexQueue.arguments(of: pid)) }

    /// What the service says now; nil — it isn't there, or didn't answer as expected.
    static func state(home: URL, window: (String, Int) -> CodexWindow? = { CodexProcesses.window(host: $0, port: $1) },
                      timeout: TimeInterval = CodexDaemon.timeout) -> CodexDaemonState? {
        do {
            let started = Date.now
            let client = try connect(home: home, timeout: timeout)
            var ids: [String] = []
            var cursor: String?
            repeat {
                let page = try client.call(.loaded, cursor.map { ["cursor": $0] } ?? [:])
                guard let data = page["data"] as? [String], ids.count + data.count <= 200 else { throw Failure.unexpected }
                ids += data
                cursor = page["nextCursor"] as? String
            } while cursor != nil
            ids = ids.filter(CodexQueue.isThreadID)

            var state = CodexDaemonState(daemonPID: client.peer, taken: started)
            var activity: [String: CodexDaemonState.Activity] = [:]
            let read = try client.calls(ids.map { (.read, ["threadId": $0, "includeTurns": false]) })
            for (id, answer) in zip(ids, read) {
                guard let thread = answer["thread"] as? [String: Any],
                      let status = (thread["status"] as? [String: Any])?["type"] as? String else { throw Failure.unexpected }
                if status == "notLoaded" { continue }
                state.loaded.insert(id)
                switch thread["parentThreadId"] {
                // A subagent's thread is not a conversation of the window.
                case is String: continue
                case is NSNull: activity[id] = status == "idle" ? .idle : status == "active" ? .busy : .unknown
                default: activity[id] = .unknown
                }
            }

            let mine = ids.filter { activity[$0] != nil }
            // Only the window's server, by name: asked for all of them, the service reads its settings again and may connect
            // to the thread's other servers (750 ms and 398 KB a thread on 0.180.0, 2 ms by name).
            let servers = try client.calls(mine.map {
                (.servers, ["threadId": $0, "serverName": windowServer, "detail": "toolsAndAuthOnly"])
            })
            var windows: [String: CodexWindow?] = [:]
            for (id, answer) in zip(mine, servers) {
                guard let data = answer["data"] as? [[String: Any]] else { throw Failure.unexpected }
                // The name is still looked at: a service that doesn't know the parameter answers with them all.
                let tool = data.first { $0["name"] as? String == windowServer }
                // No window's tool server: a thread of another client of the service.
                guard let tool else { continue }
                var found: CodexWindow?
                if let text = tool["httpUrl"] as? String, let address = loopback(text) {
                    let key = "\(address.host):\(address.port)"
                    if windows[key] == nil { windows[key] = .some(window(address.host, address.port)) }
                    found = windows[key] ?? nil
                }
                state.threads[id] = CodexDaemonState.Thread(window: found, activity: activity[id] ?? .unknown)
            }
            return state
        } catch {
            if case Failure.noSocket = error { return nil }
            AppLog.error("Codex service was not read: \(error)")
            return nil
        }
    }

    /// Takes a queued message back (`thread/queue/delete`).
    static func delete(_ message: String, thread: String, home: URL, timeout: TimeInterval = CodexDaemon.timeout) -> CodexQueue.Deletion {
        do {
            let client = try connect(home: home, timeout: timeout)
            let result = try client.call(.delete, ["threadId": thread, "queuedSubmissionId": message])
            guard let deleted = result["deleted"] as? Bool else { return .failed }
            return deleted ? .deleted : .notThere
        } catch {
            AppLog.error("Codex service: a message was not taken back: \(error)")
            return .failed
        }
    }

    /// `http://<loopback address>:<port>/…` and nothing else: the port is only looked up, never connected to.
    static func loopback(_ text: String) -> (host: String, port: Int)? {
        guard let url = URLComponents(string: text), url.scheme == "http", url.user == nil, url.password == nil,
              let port = url.port, (1...65535).contains(port), let named = url.host else { return nil }
        let host = named.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return ["127.0.0.1", "::1"].contains(host) ? (host, port) : nil
    }

    private static func connect(home: URL, timeout: TimeInterval) throws -> Client {
        guard let path = socketPath(home: home) else { throw Failure.noSocket }
        let client = try Client(path: path, deadline: Date(timeIntervalSinceNow: timeout))
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        _ = try client.call(.initialize, ["clientInfo": ["name": "ai-hub-bar", "title": "AI Hub Bar", "version": version],
                                          "capabilities": ["experimentalApi": true]])
        try client.send(["method": "initialized"])
        return client
    }

    /// One connection: WebSocket over the Unix socket, used from one thread and dropped.
    private final class Client {
        private let descriptor: Int32
        private let deadline: Date
        private var buffer = Data()
        private var lastID = 0
        private(set) var peer: pid_t = 0
        private static let largest = 16 * 1024 * 1024

        init(path: String, deadline: Date) throws {
            self.deadline = deadline
            var address = sockaddr_un()
            let name = Array(path.utf8)
            guard name.count < MemoryLayout.size(ofValue: address.sun_path), !name.contains(0) else { throw Failure.noSocket }
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
            descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw Failure.refused }
            var on: Int32 = 1
            var user = uid_t(), group = gid_t()
            var length = socklen_t(MemoryLayout<pid_t>.size)
            guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  SessionInbox.connected(descriptor, to: &address),
                  getpeereid(descriptor, &user, &group) == 0, user == getuid(),
                  getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) == 0 else {
                close(descriptor)
                throw Failure.refused
            }
            do { try handshake() } catch {
                close(descriptor)
                throw error
            }
        }

        deinit { close(descriptor) }

        func call(_ method: Method, _ params: [String: Any]) throws -> [String: Any] {
            try calls([(method, params)])[0]
        }

        /// All asked at once, the answers in the asking order.
        func calls(_ requests: [(Method, [String: Any])]) throws -> [[String: Any]] {
            var waiting: [Int: Int] = [:]
            for (index, request) in requests.enumerated() {
                lastID += 1
                waiting[lastID] = index
                try send(["id": lastID, "method": request.0.rawValue, "params": request.1])
            }
            var answers = [[String: Any]](repeating: [:], count: requests.count)
            while !waiting.isEmpty {
                guard let message = try JSONSerialization.jsonObject(with: receive()) as? [String: Any] else { throw Failure.unexpected }
                // Notifications and the service's own requests have a method; they are not answers.
                guard message["method"] == nil, let id = message["id"] as? Int, let index = waiting.removeValue(forKey: id) else { continue }
                guard message["error"] == nil else { throw Failure.refused }
                guard let result = message["result"] as? [String: Any] else { throw Failure.unexpected }
                answers[index] = result
            }
            return answers
        }

        func send(_ object: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: object)
            var frame = Data([0x81])
            switch data.count {
            case ..<126: frame.append(0x80 | UInt8(data.count))
            case ..<65536:
                frame.append(0x80 | 126)
                withUnsafeBytes(of: UInt16(data.count).bigEndian) { frame.append(contentsOf: $0) }
            default:
                frame.append(0x80 | 127)
                withUnsafeBytes(of: UInt64(data.count).bigEndian) { frame.append(contentsOf: $0) }
            }
            let mask = (0..<4).map { _ in UInt8.random(in: .min ... .max) }
            frame.append(contentsOf: mask)
            frame.append(contentsOf: data.enumerated().map { $1 ^ mask[$0 % 4] })
            try write(frame)
        }

        /// The next whole message.
        private func receive() throws -> Data {
            var message = Data()
            while true {
                let head = [UInt8](try take(2))
                var length = Int(head[1] & 0x7F)
                if length == 126 {
                    length = try take(2).reduce(0) { $0 << 8 | Int($1) }
                } else if length == 127 {
                    let wide = try take(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                    guard wide <= UInt64(Self.largest) else { throw Failure.unexpected }
                    length = Int(wide)
                }
                // A server's frames are never masked.
                guard head[1] & 0x80 == 0, message.count + length <= Self.largest else { throw Failure.unexpected }
                let payload = try take(length)
                switch head[0] & 0x0F {
                case 0x0, 0x1: message.append(payload)
                case 0x9, 0xA: continue
                default: throw Failure.unexpected
                }
                if head[0] & 0x80 != 0 { return message }
            }
        }

        private func handshake() throws {
            let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
            try write(Data(("GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n").utf8))
            let end = Data("\r\n\r\n".utf8)
            while true {
                if let found = buffer.range(of: end) {
                    guard buffer.starts(with: Data("HTTP/1.1 101".utf8)) else { throw Failure.refused }
                    buffer = Data(buffer[found.upperBound...])
                    return
                }
                guard buffer.count < 16 * 1024 else { throw Failure.unexpected }
                try fill()
            }
        }

        private func take(_ count: Int) throws -> Data {
            while buffer.count < count { try fill() }
            let taken = Data(buffer.prefix(count))
            buffer = Data(buffer.dropFirst(count))
            return taken
        }

        /// Waits no longer than the deadline leaves.
        private func wait(_ option: Int32) throws {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw Failure.timedOut }
            var limit = timeval(tv_sec: Int(left), tv_usec: max(Int32((left - left.rounded(.down)) * 1_000_000), 1000))
            guard setsockopt(descriptor, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size)) == 0 else { throw Failure.refused }
        }

        private func fill() throws {
            var piece = [UInt8](repeating: 0, count: 65536)
            while true {
                try wait(SO_RCVTIMEO)
                let count = Darwin.read(descriptor, &piece, piece.count)
                if count < 0, errno == EINTR { continue }
                if count < 0, errno == EAGAIN { throw Failure.timedOut }
                guard count > 0 else { throw Failure.refused }
                buffer.append(contentsOf: piece.prefix(count))
                return
            }
        }

        private func write(_ data: Data) throws {
            try wait(SO_SNDTIMEO)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw Failure.refused }
                    offset += count
                }
            }
        }
    }
}
