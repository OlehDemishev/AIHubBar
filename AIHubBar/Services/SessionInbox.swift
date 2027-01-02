import Darwin
import Foundation

/// Writing into a session open elsewhere on this Mac (docs/specs/SPEC-session-window.md, stage 1, «Codex» and «Security»).
/// Claude Code listens on a Unix socket its hooks name, and takes one line of JSON from it. The agent reads it as a message
/// of another process, not as the person's: it gives no permission and runs no «/» command. A Codex session open in
/// Terminal gets the text through `codex queue` (`CodexQueue`), marked the same way. The text is never logged.
enum SessionInbox {
    /// In front of every message: who wrote it, for the agent, and how the transcript tells it back (`SessionTranscript`).
    static let prefix = "From AI Hub Bar: "
    static let maxText = 16_000

    enum Failure: Error, Equatable {
        /// Nothing there, or not a socket of this user's.
        case notASocket
        /// Something else listens there: nothing was written to it.
        case wrongProcess
        case refused
    }

    /// Whether this session of `items` takes a message. Sessions AI Hub Bar runs are the caller's to leave out.
    /// `holdsThread`: whether a Codex session's process still has its thread open (`CodexQueue.holds`). `inService`:
    /// the answer for a Codex session its background service holds (`HostedSessions.takesThroughService`), else nil.
    static func takes(_ item: SessionStore.Item, among items: [SessionStore.Item],
                      holdsThread: (Int32, String) -> Bool = { CodexQueue.holds(pid: $0, thread: $1) },
                      inService: (Session) -> Bool? = { _ in nil }) -> Bool {
        let session = item.session
        guard session.machine == nil, item.state != .ended, let pid = session.claudePID, pid > 0 else { return false }
        switch session.agent {
        case .claudeCode:
            // In `bypassPermissions` Claude Code holds such a message for approval, which the Claude app can't show.
            guard session.messagingSocket != nil, session.permissionMode != "bypassPermissions" else { return false }
        case .codex:
            // The service holds it for every window, so one process stands for many sessions.
            if let answer = inService(session) { return answer }
            // Terminal's only: the Codex app and `codex exec` were not tried or don't read the queue.
            guard session.tty != nil, holdsThread(pid, session.id) else { return false }
        default:
            return false
        }
        // One process that moved to another conversation (or a reused pid): the text would land in the wrong one.
        return !items.contains {
            $0.id != item.id && $0.session.machine == nil && $0.session.claudePID == pid && $0.session.updatedAt > session.updatedAt
        }
    }

    /// The text as it is sent: trimmed, at most `maxText`, with no control characters but the line break and the tab —
    /// Terminal shows the message, and an escape sequence from a paired device has no business there.
    static func cleaned(_ text: String) -> String {
        let plain = String(String.UnicodeScalarView(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter {
            $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t"
        }))
        return String(plain.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxText)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The line that goes into the socket; nil for an empty text.
    static func message(_ text: String) -> Data? {
        let cleaned = cleaned(text)
        guard !cleaned.isEmpty else { return nil }
        let content = prefix + cleaned
        let object: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else { return nil }
        // JSON allows these two as they are; some line readers would break the line at them, so they go escaped.
        let line = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return Data((line + "\n").utf8)
    }

    /// Sends the text to the socket at `path`, only if the process listening there is `pid`; nil once it is written.
    static func send(_ text: String, socket path: String, pid: Int32) async -> Failure? {
        guard let line = message(text) else { return .refused }
        return await Task.detached(priority: .userInitiated) { deliver(line, to: path, pid: pid) }.value
    }

    /// How long connecting, a write, and the wait for the other end to close may each take.
    private static let patience: TimeInterval = 2

    private static func deliver(_ line: Data, to path: String, pid: Int32) -> Failure? {
        var info = stat()
        var address = sockaddr_un()
        let name = Array(path.utf8)
        // `lstat`: a link to a socket is not taken for one. The name must fit the address with its final zero.
        guard name.count < MemoryLayout.size(ofValue: address.sun_path), !name.contains(0),
              lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { return .notASocket }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .refused }
        defer { close(descriptor) }
        var wait = timeval(tv_sec: Int(patience), tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &wait, size) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, size) == 0,
              connected(descriptor, to: &address) else { return .refused }

        // Before a single byte goes: the other end is this user's, and the very process of the session.
        var user = uid_t(), group = gid_t()
        var peer = pid_t()
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(descriptor, &user, &group) == 0, user == getuid(),
              getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) == 0, pid > 0, peer == pid else { return .wrongProcess }

        let written = line.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written else { return .refused }
        // Claude Code answers nothing and closes: waiting for that keeps our end open until it has read the line.
        shutdown(descriptor, SHUT_WR)
        var buffer = [UInt8](repeating: 0, count: 256)
        let until = Date(timeIntervalSinceNow: patience)
        while Date.now < until {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 || (count < 0 && errno == EINTR) { continue }
            break
        }
        return nil
    }

    /// `connect` that can't hang: without blocking, then at most `patience` for it to finish.
    static func connected(_ descriptor: Int32, to address: inout sockaddr_un) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { return false }
            var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            var failure: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&poller, 1, Int32(patience * 1000)) == 1,
                  getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &length) == 0, failure == 0 else { return false }
        }
        return fcntl(descriptor, F_SETFL, flags) == 0
    }
}

extension HostedSessions {
    /// One way into a session, for the window and the hub: the process of one AI Hub Bar runs, else the socket (Claude
    /// Code) or the queue (Codex) of one open elsewhere on this Mac. It never opens a closed one. Nil once sent, else why
    /// not, in words. `fromThisMac` false — a device asked, and the hub writes its own «Журнал» lines.
    @discardableResult
    func write(_ text: String, into id: String, in store: SessionStore, fromThisMac: Bool = true, device: String? = nil) async -> String? {
        let closed = String(localized: "Сообщение не отправлено: сессия там закрылась или не отвечает.")
        if isHosted(id) { return send(id, text, device: device) ? nil : closed }
        let known = store.items + store.hiddenItems
        // Which window shows a Codex thread is asked anew: the last word may be a poll old.
        if store.items.contains(where: { $0.id == id && $0.session.agent == .codex }) { await askCodexIfOlder(than: 5) }
        guard let item = store.items.first(where: { $0.id == id }), takesMessage(item, among: known),
              let pid = item.session.claudePID else { return closed }
        sent.record(text, into: id, device: device)
        if item.session.agent == .codex {
            // A device's request is checked again against the file as it is now, not as the row saw it.
            if !fromThisMac, await codexAccessNow(of: item.session) != .limited {
                AppLog.info("Message from a device into Codex session \(id) refused: it has no sandbox, or its mode can't be read")
                return closed
            }
            if takesThroughService(item.session) == true {
                if let problem = await hold(text, for: item, fromDevice: !fromThisMac) { return problem }
            } else {
                do {
                    try await queue(text, into: id, pid: pid)
                } catch {
                    AppLog.error("Message into open Codex session \(id) not sent: \(error)")
                    return error.localizedDescription
                }
            }
        } else {
            guard let path = item.session.messagingSocket else { return closed }
            if let failure = await SessionInbox.send(text, socket: path, pid: pid) {
                AppLog.error("Message into open session \(id) not sent: \(failure)")
                return closed
            }
        }
        // A message held for Codex is logged when it goes.
        if item.session.agent != .codex { AppLog.info("Message sent into open session \(id)") }
        if fromThisMac {
            ActionJournal.record(.other, keys: [ActionJournal.sessionKey(id)], project: item.session.displayProject,
                                 detail: String(localized: "Сообщение в открытую сессию"), origin: .mac)
        }
        return nil
    }
}
