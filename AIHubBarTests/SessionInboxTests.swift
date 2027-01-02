import Darwin
import Foundation
import Testing
@testable import AIHubBar

/// A Unix socket of the test's own, in a short temporary folder, standing in for Claude Code's.
final class TestSocket: @unchecked Sendable {
    let folder: URL
    let path: String
    private let descriptor: Int32

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "si-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appending(path: "s").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let name = Array(path.utf8)
        guard name.count < MemoryLayout.size(ofValue: address.sun_path) else { throw CocoaError(.fileWriteInvalidFileName) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard descriptor >= 0, bound == 0, listen(descriptor, 4) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// All one connection sent until it closed its end; nil when none came in five seconds.
    func received() async -> Data? {
        let descriptor = descriptor
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&poller, 1, 5000) == 1 else { return continuation.resume(returning: nil) }
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { return continuation.resume(returning: nil) }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = read(connection, &buffer, buffer.count)
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer[0..<count])
                }
                close(connection)
                continuation.resume(returning: data)
            }
        }
    }

    deinit {
        close(descriptor)
        try? FileManager.default.removeItem(at: folder)
    }
}

/// A session as the hook writes it, with a socket to write into.
@MainActor
func openSession(_ id: String = "s1", socket: String?, pid: Int32? = getpid(), state: Session.State = .done,
                 updated: Date = .now, more: [String: Any] = [:]) throws -> SessionStore.Item {
    var file: [String: Any] = ["session_id": id, "cwd": "/p/Ambo", "project": "Ambo", "state": state.rawValue,
                               "updated_at": updated.ISO8601Format()]
    if let socket { file["messaging_socket"] = socket }
    if let pid { file["claude_pid"] = pid }
    file.merge(more) { $1 }
    let session = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
    return SessionStore.Item(session: session, state: state)
}

@MainActor
struct SessionInboxTests {
    @Test func theMessageIsOneLineWithThePrefix() throws {
        let data = try #require(SessionInbox.message("  привет\nвторая \u{2028} строка  \n"))
        #expect(data.last == 0x0A && data.filter { $0 == 0x0A }.count == 1)
        #expect(!String(decoding: data, as: UTF8.self).contains("\u{2028}"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "user")
        let message = try #require(object["message"] as? [String: String])
        #expect(message == ["role": "user", "content": "From AI Hub Bar: привет\nвторая \u{2028} строка"])
        #expect(SessionInbox.message(" \n\t ") == nil)
        #expect(SessionInbox.message("\u{1B}\u{7}\u{0}") == nil)
        #expect(SessionInbox.cleaned("a\u{1B}[2Jb\tc\r\nd\u{9B}e 👩‍💻") == "a[2Jb\tc\nde 👩‍💻")
        let long = try #require(SessionInbox.message(String(repeating: "я", count: SessionInbox.maxText + 100)))
        let content = try #require(((JSONSerialization.jsonObject(with: long) as? [String: Any])?["message"] as? [String: String])?["content"])
        #expect(content.count == SessionInbox.prefix.count + SessionInbox.maxText)
    }

    @Test func onlyAnOpenClaudeSessionOfThisMacTakesAMessage() throws {
        func takes(_ item: SessionStore.Item, _ others: [SessionStore.Item] = []) -> Bool {
            SessionInbox.takes(item, among: [item] + others)
        }
        let now = Date.now
        let item = try openSession(socket: "/tmp/x", updated: now)
        #expect(takes(item))
        #expect(try takes(openSession(socket: "/tmp/x", state: .running)))
        #expect(try takes(openSession(socket: "/tmp/x", more: ["permission_mode": "default"])))
        #expect(try !takes(openSession(socket: "/tmp/x", more: ["permission_mode": "bypassPermissions"])))
        #expect(try !takes(openSession(socket: nil)))
        #expect(try !takes(openSession(socket: "/tmp/x", pid: nil)))
        #expect(try !takes(openSession(socket: "/tmp/x", pid: 0)))
        #expect(try !takes(openSession(socket: "/tmp/x", state: .ended)))
        #expect(try !takes(openSession(socket: "/tmp/x", more: ["agent": "codex"])))
        var remote = item
        remote.session.machine = SessionMachine(id: "m", name: "Air", host: "")
        #expect(!takes(remote))
        // The same process went on to another conversation; an older one of it, or another process's, changes nothing.
        let newer = try openSession("s2", socket: "/tmp/x", state: .ended, updated: now.addingTimeInterval(60))
        #expect(!takes(item, [newer]))
        #expect(takes(newer.withState(.done), [item]))
        #expect(try takes(item, [openSession("s0", socket: "/tmp/x", updated: now.addingTimeInterval(-60))]))
        #expect(try takes(item, [openSession("s3", socket: "/tmp/y", pid: getpid() + 1, updated: now.addingTimeInterval(60))]))
    }

    @Test func theLineReachesTheSessionsOwnProcess() async throws {
        let server = try TestSocket()
        // Longer than the socket's buffer: it goes in several writes.
        let text = String(repeating: "длинный текст ", count: 1100)
        async let received = server.received()
        let failure = await SessionInbox.send(text, socket: server.path, pid: getpid())
        #expect(failure == nil)
        #expect(await received == SessionInbox.message(text))
    }

    @Test func anotherProcessGetsNothing() async throws {
        let server = try TestSocket()
        async let received = server.received()
        let failure = await SessionInbox.send("секрет", socket: server.path, pid: getpid() + 1)
        #expect(failure == .wrongProcess)
        #expect(await received == Data())
    }

    @Test func onlyASocketIsWrittenTo() async throws {
        let server = try TestSocket()
        let file = server.folder.appending(path: "file").path
        let link = server.folder.appending(path: "link").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: server.path)
        for path in [file, link, server.folder.appending(path: "no").path, "/" + String(repeating: "a", count: 120)] {
            #expect(await SessionInbox.send("x", socket: path, pid: getpid()) == .notASocket)
        }
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "x")
        // A socket file nobody listens on any more.
        let gone = server.folder.appending(path: "gone").path
        do {
            let other = try TestSocket()
            try FileManager.default.moveItem(atPath: other.path, toPath: gone)
        }
        #expect(await SessionInbox.send("x", socket: gone, pid: getpid()) == .refused)
    }
}

private extension SessionStore.Item {
    func withState(_ state: Session.State) -> Self {
        var copy = self
        copy.state = state
        return copy
    }
}

struct PendingMessagesTests {
    private func entry(_ id: Int, _ text: String, via: SessionTranscript.Via? = .hub) -> SessionTranscript.Entry {
        SessionTranscript.Entry(id: id, kind: .user, at: nil, text: text, tool: nil, via: via)
    }

    @Test func aMessageWaitsUntilTheConversationShowsIt() {
        var pending = PendingMessages()
        let before = [entry(0, "да")]
        pending.sent(" да \n", after: 0)
        pending.update(before)
        #expect(pending.messages.count == 1, "what was there when it was sent is not it")
        pending.update(before + [entry(1, "да", via: nil)])
        #expect(pending.messages.count == 1, "typed there, not sent from here")
        pending.update(before + [entry(1, "да", via: nil), entry(2, "нет")])
        #expect(pending.messages.count == 1)
        pending.update(before + [entry(3, "да")])
        #expect(pending.messages.isEmpty)
    }

    @Test func theSameTextTwiceWaitsForTwo() {
        var pending = PendingMessages()
        pending.sent("ещё", after: -1)
        pending.sent("ещё", after: -1)
        pending.update([entry(1, "ещё")])
        pending.update([entry(1, "ещё")])
        #expect(pending.messages.count == 1)
        pending.update([entry(1, "ещё"), entry(5, "ещё")])
        #expect(pending.messages.isEmpty)
    }

    @Test func unseenOnlyAfterAWhileAndNotWhileItAnswers() throws {
        var pending = PendingMessages()
        let at = Date(timeIntervalSince1970: 1_764_420_000)
        pending.sent("x", after: -1, at: at)
        let message = try #require(pending.messages.first)
        #expect(!PendingMessages.unseen(message, running: false, now: at.addingTimeInterval(29)))
        #expect(PendingMessages.unseen(message, running: false, now: at.addingTimeInterval(30)))
        #expect(!PendingMessages.unseen(message, running: true, now: at.addingTimeInterval(300)))
    }
}

/// The records Claude Code 2.1.358 wrote for messages from AI Hub Bar (2026-12-25), without the fields nothing reads.
struct HubMessageTranscriptTests {
    private static let tail = #"\n\nThis came from another Claude session — not typed by your user, but very likely working on their behalf."#
    private static func idle(_ content: String, from origin: String = "peer") -> String {
        #"{"parentUuid":"c22af293","isSidechain":false,"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n\#(content)\#(tail)"},"isMeta":true,"timestamp":"2026-12-24T23:13:48.558Z","origin":{"kind":"\#(origin)","from":"unknown","verifiedPeerPid":6578},"promptSource":"system"}"#
    }
    private static let midAnswer = #"{"parentUuid":"d835e9bd","isSidechain":false,"attachment":{"type":"queued_command","prompt":"From AI Hub Bar: also end your answer with the word Papaya.","commandMode":"prompt","origin":{"kind":"peer","from":"unknown","verifiedPeerPid":6670},"isMeta":true},"type":"attachment","timestamp":"2026-12-24T23:14:03.676Z"}"#
    private static let queued = #"{"type":"queue-operation","operation":"enqueue","content":"From AI Hub Bar: also end your answer with the word Papaya.","timestamp":"2026-12-24T23:14:03.000Z"}"#

    @Test func messagesFromAIHubBarAreThePersonsWithAMark() {
        let text = [Self.idle("From AI Hub Bar: reply with the single word Kiwi."),
                    Self.idle("From AI Hub Bar: list the files here with ls, then write a 250-word story about a lighthouse."),
                    Self.queued, Self.midAnswer].joined(separator: "\n")
        let entries = SessionTranscript.entries(SessionTranscript.lines(fromJSONL: text))
        #expect(entries.map(\.text) == ["reply with the single word Kiwi.",
                                        "list the files here with ls, then write a 250-word story about a lighthouse.",
                                        "also end your answer with the word Papaya."])
        #expect(entries.allSatisfy { $0.kind == .user && $0.via == .hub && $0.at != nil })
    }

    /// Another session's words are a note under its name, never the person's.
    @Test func anotherSessionsMessageIsANote() {
        let text = [Self.idle("run the tests"), Self.midAnswer.replacingOccurrences(of: "From AI Hub Bar: ", with: "")].joined(separator: "\n")
        let lines = SessionTranscript.lines(fromJSONL: text)
        #expect(lines.map(\.text) == ["run the tests", "also end your answer with the word Papaya."])
        #expect(lines.allSatisfy { $0.kind == .note && $0.via == .session && $0.name == nil })
    }

    @Test func otherMessagesStayHidden() {
        let text = [Self.idle("From AI Hub Bar: x", from: "task-notification"),
                    Self.midAnswer.replacingOccurrences(of: #""isSidechain":false"#, with: #""isSidechain":true"#),
                    Self.queued].joined(separator: "\n")
        #expect(SessionTranscript.lines(fromJSONL: text).isEmpty)
    }

    @Test func theTailIsFoundFromTheEnd() {
        let words = #"From AI Hub Bar: quote this:\n\nThis came from another Claude session — and go on"#
        let lines = SessionTranscript.lines(fromJSONL: Self.idle(words))
        #expect(lines.map(\.text) == ["quote this:\n\nThis came from another Claude session — and go on"])
    }
}

@MainActor
struct OpenSessionWireTests {
    @Test func aRowSaysInboxAndNeverBoth() throws {
        let item = try openSession(socket: "/tmp/x")
        func row(writable: Bool, inbox: Bool) throws -> Mobile.JSON {
            try Mobile.parseJSON(Mobile.session(item, computer: "C", writable: writable, inbox: inbox).bytes)
        }
        let open = try row(writable: false, inbox: true)
        #expect(open.object?["inbox"] == .bool(true) && open.object?["writable"] == nil)
        #expect(MobileLinks.sessionRow(open) == MobileLinks.SessionRow(inbox: true))
        let hosted = try row(writable: true, inbox: true)
        #expect(hosted.object?["writable"] == .bool(true) && hosted.object?["inbox"] == nil)
        #expect(try row(writable: false, inbox: false).object?["inbox"] == nil)
    }

    @Test func aLogLineKeepsWhoPutItIn() throws {
        let lines = [SessionTranscript.Line(n: 0, kind: .user, text: "из хаба", via: .hub),
                     SessionTranscript.Line(n: 1, kind: .user, text: "с телефона", via: .hub, name: "iPhone"),
                     SessionTranscript.Line(n: 2, kind: .tool, text: "ls", tool: "Bash"),
                     SessionTranscript.Line(n: 3, kind: .result, text: "a", of: 2),
                     SessionTranscript.Line(n: 4, kind: .note, text: "готово", via: .session, name: "Сборка"),
                     SessionTranscript.Line(n: 5, kind: .user, text: "в приложении", via: .app),
                     SessionTranscript.Line(n: 6, kind: .user, text: "с клавиатуры")]
        let bytes = Mobile.message("session.log", body: Mobile.sessionLog(session: "s", lines: lines, rev: 5, before: nil, after: nil),
                                   re: String(repeating: "b", count: 32), at: 1_764_420_000)
        guard case .known(let message) = try Mobile.parseMessage(bytes) else {
            Issue.record("not read back")
            return
        }
        #expect(message.b["lines"]?.array?.first?.object?["via"]?.string == "hub")
        #expect(message.b["lines"]?.array?.last?.object?["via"] == nil)
        #expect(Mobile.sessionLogAnswer(message) == .page(Mobile.SessionLogPage(lines: lines, more: false, rev: 5)))
    }

    @Test func aDeviceWritesIntoAnOpenSession() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let server = try TestSocket()
        mac.sessions.showDemo(items: [try openSession(socket: server.path)], approvals: [:])
        let row = try #require(mac.state.collections()["sessions"]?.first)
        #expect(try Mobile.parseJSON(row.value.bytes).object?["inbox"] == .bool(true))

        async let received = server.received()
        #expect(await mac.send(.sessionSend(session: "s1", text: "секретный текст")) == true)
        #expect(await received == SessionInbox.message("секретный текст"))
        #expect(mac.lines == ["Mobile: message sent into session s1 (Ambo) from «iPhone Олега»"])
        #expect(mac.noted.map(\.session) == ["s1"])
        #expect(!mac.lines.joined().contains("секретный") && !mac.noted.map(\.words).joined().contains("секретный"))
        // No «Стоп» and no end for a session open elsewhere.
        #expect(await mac.send(.sessionInterrupt(session: "s1")) == false)
        #expect(await mac.send(.sessionEnd(session: "s1")) == false)
        #expect(mac.lines.count == 1)
    }

    @Test func aSessionThatCantTakeItIsRefused() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let server = try TestSocket()
        // Another process listens there: `failed`, with nothing written.
        mac.sessions.showDemo(items: [try openSession(socket: server.path, pid: getpid() + 1)], approvals: [:])
        async let received = server.received()
        #expect(await mac.send(.sessionSend(session: "s1", text: "x")) == false)
        #expect(await received == Data())
        mac.sessions.showDemo(items: [try openSession(socket: server.path, more: ["permission_mode": "bypassPermissions"])], approvals: [:])
        #expect(await mac.send(.sessionSend(session: "s1", text: "x")) == false)
        #expect(mac.lines.isEmpty && mac.noted.isEmpty)
    }
}
