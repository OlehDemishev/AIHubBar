import Foundation
import Testing
@testable import AIHubBar

/// The hub's side of pairing and connections (protocol README «Pairing», «Same network»), with a phone made of the
/// same primitives the vectors check.
struct MobileHubTests {
    // MARK: A phone and a connection for the tests

    final class FakeConnection: MobileConnection, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [String] = []
        private var _closed: (code: UInt16, reason: String)?

        var sent: [String] { lock.withLock { _sent } }
        var closed: (code: UInt16, reason: String)? { lock.withLock { _closed } }

        func send(_ text: String) { lock.withLock { _sent.append(text) } }
        func close(code: UInt16, reason: String) { lock.withLock { _closed = (code, reason) } }
    }

    /// The phone's side: a fresh key per pairing, its request, its frames.
    struct Phone {
        let keys = Mobile.KeyPair.generate()
        let code: Mobile.PairingCode
        let name: String
        var session: Mobile.SessionKeys?
        var next: Int64 = 0
        var window = Mobile.ReplayWindow()

        init(url: String, name: String = "iPhone Олега") throws {
            code = try Mobile.parsePairingURL(url)
            self.name = name
        }

        /// `{"rv", "sealed"}` as the phone sends it.
        func request(at: Int64) throws -> (text: String, sealed: [UInt8]) {
            let body = Mobile.JSONOut.object([
                ("v", .integer(1)), ("t", .string("pair.request")), ("phone_key", .string(Libsodium.base64URL(keys.publicKey))),
                ("device", .string("fedcba9876543210")), ("name", .string(name)), ("platform", .string("ios")),
                ("model", .string("iPhone18,2")), ("app", .string("1.0.0")),
                ("proof", .string(Libsodium.base64URL(Mobile.proof(secret: code.secret, phoneKey: keys.publicKey)))),
                ("at", .integer(at)),
            ])
            let sealed = try #require(Libsodium.seal(body.bytes, publicKey: code.hubKey))
            let text = Mobile.JSONOut.object([
                ("rv", .string(Mobile.rendezvous(secret: code.secret))), ("sealed", .string(Libsodium.base64URL(sealed))),
            ]).text
            return (text, sealed)
        }

        mutating func keysReady() throws -> Mobile.SessionKeys {
            if let session { return session }
            let made = try Mobile.phoneSessionKeys(phone: keys, hubKey: code.hubKey, secret: code.secret)
            session = made
            return made
        }

        /// A frame for one message.
        mutating func frame(_ t: String, _ body: Mobile.JSONOut, id: String = Mobile.newMessageID(), at: Int64) throws -> [UInt8] {
            let keys = try keysReady()
            let frame = try Mobile.sealFrame(keys: keys, counter: next, message: Mobile.message(t, body: body, id: id, at: at))
            next += 1
            return Mobile.utf8(frame.json)
        }

        /// Opens what the hub sent.
        mutating func open(_ text: String) throws -> Mobile.Message {
            let keys = try keysReady()
            var receiver = Mobile.FrameReceiver(keys: keys, window: window) { _ in }
            let bytes = try receiver.receive(Mobile.utf8(text))
            window = receiver.window
            guard case .known(let message) = try Mobile.parseMessage(bytes) else { throw Mobile.Refusal.shape }
            return message
        }
    }

    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [Mobile.HubEvent] = []
        var all: [Mobile.HubEvent] { lock.withLock { _all } }
        func add(_ event: Mobile.HubEvent) { lock.withLock { _all.append(event) } }
    }

    /// The hub's lines for «Журнал».
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [String] = []
        var all: [String] { lock.withLock { _all } }
        func add(_ line: String) { lock.withLock { _all.append(line) } }
    }

    struct Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-hub-\(UUID().uuidString)")
        let identity = Mobile.HubIdentity(
            device: "0123456789abcdef", computer: "C0FFEE00-0000-4000-8000-000000000001", keys: .generate())
        var info = Mobile.HubInfo(name: "Mac mini", relay: "https://relay.example", app: "0.16.0")
        let events = Events()
        let journal = Lines()
        let clock = Clock()
        var store: Mobile.PairingStore { Mobile.PairingStore(folder: folder, machine: "MAC-A") }

        func hub() -> MobileHub {
            let events = events, clock = clock, journal = journal
            return MobileHub(
                identity: identity, store: store,
                handler: Mobile.BasicHandler(computer: identity.computer, name: info.name), info: info,
                now: { clock.now }, events: { events.add($0) }, journal: { journal.add($0) })
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now: Int64 = 1_764_420_000
        var now: Int64 {
            get { lock.withLock { _now } }
            set { lock.withLock { _now = newValue } }
        }
    }

    /// Pairs a phone with the hub over a fake connection; returns the phone with its keys and the connection.
    private func pair(_ hub: MobileHub, _ fixture: Fixture) async throws -> (Phone, FakeConnection) {
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        let accept = try phone.open(try #require(socket.sent.last))
        #expect(accept.t == .pairAccept)
        return (phone, socket)
    }

    // MARK: Pairing

    @Test func pairsAfterThePressOnly() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let url = try await hub.newCode(lan: ["192.168.1.20:47321"])
        #expect(await hub.isNeeded)
        var phone = try Phone(url: url)
        let socket = FakeConnection()
        let request = try phone.request(at: fixture.clock.now)
        await hub.received(Mobile.utf8(request.text), from: socket)
        #expect(socket.sent.isEmpty && socket.closed == nil)
        let digits = Mobile.sas(hubKey: phone.code.hubKey, phoneKey: phone.keys.publicKey, secret: phone.code.secret)
        #expect(fixture.events.all.last == .pending(.init(name: "iPhone Олега", platform: .ios, model: "iPhone18,2", digits: digits)))
        #expect(await hub.pairings.isEmpty)

        await hub.decide(true)
        let accept = try phone.open(try #require(socket.sent.first))
        #expect(accept.t == .pairAccept)
        #expect(accept.b["request"] == .string(Mobile.requestHash(sealed: request.sealed)))
        #expect(accept.b["hub"] == .string("0123456789abcdef"))
        #expect(accept.b["computer"] == .string(fixture.identity.computer))
        let pairings = await hub.pairings
        #expect(pairings.count == 1 && pairings[0].phone.name == "iPhone Олега" && pairings[0].next == 1)
        // The pairing is on disk; the code is used up.
        #expect(fixture.store.loadAll().records == pairings)
        await hub.received(Mobile.utf8(try Phone(url: url, name: "Other").request(at: fixture.clock.now).text), from: FakeConnection())
        #expect(await hub.pairings.count == 1)
    }

    @Test func declinedRequestIsRejected() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var phone = try Phone(url: try await hub.newCode(lan: []))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(false)
        let reject = try phone.open(try #require(socket.sent.first))
        #expect(reject.t == .pairReject && reject.b["reason"] == .string("declined"))
        #expect(await hub.pairings.isEmpty)
        #expect(fixture.store.loadAll().records.isEmpty)
    }

    /// Someone who saw the QR code sends the same request again after «Отклонить»: the question must not come back.
    @Test func aDeclinedRequestCantBeOfferedAgain() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let phone = try Phone(url: try await hub.newCode(lan: []))
        let request = Mobile.utf8(try phone.request(at: fixture.clock.now).text)
        await hub.received(request, from: FakeConnection())
        await hub.decide(false)
        await hub.received(request, from: FakeConnection())
        await hub.decide(true)
        #expect(await hub.pairings.isEmpty)
    }

    /// Not only commands: a phone app gone wrong can't ask for the state without end. Past the limit nothing is
    /// answered, known type or not.
    @Test func everyMessageOfAPhoneIsCounted() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var (phone, socket) = try await pair(hub, fixture)
        for _ in 0..<Mobile.messagesPerMinute {
            await hub.received(try phone.frame("future.thing", .object([]), at: fixture.clock.now), from: socket)
        }
        let answered = socket.sent.count
        await hub.received(try phone.frame("future.thing", .object([]), at: fixture.clock.now), from: socket)
        await hub.received(try phone.frame("sync", .object([("rev", .null)]), at: fixture.clock.now), from: socket)
        #expect(socket.sent.count == answered, "over the limit: no answer")
        fixture.clock.now += 61
        await hub.received(try phone.frame("future.thing", .object([]), at: fixture.clock.now), from: socket)
        #expect(socket.sent.count == answered + 1)
    }

    @Test func secondRequestForOneCodeCancelsBoth() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let url = try await hub.newCode(lan: [])
        var first = try Phone(url: url), second = try Phone(url: url, name: "Чужой")
        let one = FakeConnection(), two = FakeConnection()
        await hub.received(Mobile.utf8(try first.request(at: fixture.clock.now).text), from: one)
        await hub.received(Mobile.utf8(try second.request(at: fixture.clock.now).text), from: two)
        #expect(try first.open(try #require(one.sent.first)).b["reason"] == .string("conflict"))
        #expect(try second.open(try #require(two.sent.first)).b["reason"] == .string("conflict"))
        #expect(two.closed?.code == 4003 && two.closed?.reason == "conflict")
        #expect(fixture.events.all.contains(.conflict))
        await hub.decide(true)
        #expect(await hub.pairings.isEmpty)
        // The same first request again: still dead.
        let three = FakeConnection()
        await hub.received(Mobile.utf8(try first.request(at: fixture.clock.now).text), from: three)
        #expect(three.closed?.code == 4003)
    }

    @Test func refusedRequestsCloseWithTheirCode() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let noCode = FakeConnection()
        await hub.received(Mobile.utf8(#"{"rv":"00","sealed":"AAAA"}"#), from: noCode)
        #expect(noCode.closed?.code == 4003)

        let phone = try Phone(url: try await hub.newCode(lan: []))
        fixture.clock.now += 301
        let late = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: late)
        #expect(late.closed?.code == 4003 && late.closed?.reason == "expired")

        let garbage = FakeConnection()
        await hub.received(Mobile.utf8("not json"), from: garbage)
        #expect(garbage.closed?.code == 4002)
    }

    @Test func aNewCodeDropsTheWaitingRequest() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var phone = try Phone(url: try await hub.newCode(lan: []))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        _ = try await hub.newCode(lan: [])
        #expect(try phone.open(try #require(socket.sent.first)).b["reason"] == .string("expired"))
        #expect(fixture.events.all.last == .pending(nil))
    }

    @Test func theRequestGoesWhenItsSocketCloses() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let phone = try Phone(url: try await hub.newCode(lan: []))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.closed(socket)
        #expect(fixture.events.all.last == .pending(nil))
        await hub.decide(true)
        #expect(await hub.pairings.isEmpty)
    }

    // MARK: A connection

    @Test func helloAndSync() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var (phone, _) = try await pair(hub, fixture)
        let socket = FakeConnection()
        let at = fixture.clock.now
        await hub.received(try phone.frame("hello", .object([
            ("device", .string("fedcba9876543210")), ("name", .string("iPhone Олега")), ("role", .string("phone")),
            ("platform", .string("ios")), ("app", .string("1.0.0")), ("protocols", .array([.integer(1)])),
        ]), at: at), from: socket)
        await hub.received(try phone.frame("sync", .object([("rev", .null)]), at: at), from: socket)
        #expect(socket.sent.count == 2)
        let hello = try phone.open(socket.sent[0])
        #expect(hello.t == .hello && hello.b["role"] == .string("hub") && hello.b["computer"] == .string(fixture.identity.computer))
        let state = try phone.open(socket.sent[1])
        #expect(state.t == .state)
        #expect(state.b["c"]?.object?["computers"]?.array?.count == 1)
    }

    @Test func refusedFramesAreDroppedAndUnknownTypesAnswered() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var (phone, _) = try await pair(hub, fixture)
        let socket = FakeConnection()
        let sync = try phone.frame("sync", .object([("rev", .null)]), at: fixture.clock.now)
        await hub.received(sync, from: socket)
        await hub.received(sync, from: socket) // a replay: dropped, no answer
        #expect(socket.sent.count == 1)
        let id = Mobile.newMessageID()
        await hub.received(try phone.frame("future.thing", .object([]), id: id, at: fixture.clock.now), from: socket)
        let reply = try phone.open(try #require(socket.sent.last))
        #expect(reply.t == .reply && reply.re == id && reply.b["error"]?.object?["code"] == .string("unknown"))
    }

    @Test func commandsAreCheckedBeforeTheHandler() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var (phone, socket) = try await pair(hub, fixture)
        func code(of index: Int) throws -> Mobile.JSON? {
            try phone.open(socket.sent[index]).b["error"]?.object?["code"]
        }
        let answer = Mobile.JSONOut.object([("id", .string("req-1")), ("allow", .bool(true))])
        await hub.received(try phone.frame("approval.answer", answer, at: fixture.clock.now - 301), from: socket)
        #expect(try code(of: 1) == .string("expired"))
        await hub.received(try phone.frame("approval.answer", .object([("id", .string("req-1"))]), at: fixture.clock.now), from: socket)
        #expect(try code(of: 2) == .string("invalid"))
        for _ in 0..<30 {
            await hub.received(try phone.frame("approval.answer", answer, at: fixture.clock.now), from: socket)
        }
        #expect(try code(of: 32) == .string("not_allowed")) // BasicHandler: nothing on this Mac yet
        await hub.received(try phone.frame("approval.answer", answer, at: fixture.clock.now), from: socket)
        #expect(try code(of: 33) == .string("rate_limited"))
        fixture.clock.now += 61
        await hub.received(try phone.frame("approval.answer", answer, at: fixture.clock.now), from: socket)
        #expect(try code(of: 34) == .string("not_allowed"))
    }

    @Test func socketBelongsToOnePairing() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var (first, _) = try await pair(hub, fixture)
        var (second, _) = try await pair(hub, fixture)
        let socket = FakeConnection()
        await hub.received(try first.frame("sync", .object([("rev", .null)]), at: fixture.clock.now), from: socket)
        await hub.received(try second.frame("sync", .object([("rev", .null)]), at: fixture.clock.now), from: socket)
        #expect(socket.closed?.code == 4001)
        let stranger = FakeConnection()
        await hub.received(Mobile.utf8(#"{"p":"00000000000000000000000000000000","d":1,"q":0,"n":"","c":""}"#), from: stranger)
        #expect(stranger.closed?.code == 4004)
    }

    @Test func countersAndWindowSurviveARestart() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        var (phone, socket) = try await pair(fixture.hub(), fixture)
        let hub = fixture.hub() // the app restarted: the pairing is read back
        #expect(await hub.pairings.count == 1)
        let sync = try phone.frame("sync", .object([("rev", .null)]), at: fixture.clock.now)
        await hub.received(sync, from: socket)
        let state = try phone.open(try #require(socket.sent.last)) // q 1, after pair.accept's 0
        #expect(state.t == .state)
        let restarted = fixture.hub()
        let again = FakeConnection()
        await restarted.received(sync, from: again) // the window was on disk: still a replay
        #expect(again.sent.isEmpty)
        #expect(await restarted.pairings.first?.next == 2)
    }

    @Test func unpairFromEitherSide() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        var (phone, socket) = try await pair(hub, fixture)
        let id = try #require(await hub.pairings.first?.pairing)
        await hub.unpair(id)
        #expect(try phone.open(try #require(socket.sent.last)).t == .unpair)
        #expect(socket.closed?.code == 4000)
        #expect(await hub.pairings.isEmpty && fixture.store.loadAll().records.isEmpty)
        #expect(!(await hub.isNeeded))

        var (other, otherSocket) = try await pair(hub, fixture)
        await hub.received(try other.frame("unpair", .object([]), at: fixture.clock.now), from: otherSocket)
        #expect(otherSocket.closed?.code == 4000)
        #expect(await hub.pairings.isEmpty)

        // «Журнал»: the phone by name, and which side unpaired.
        #expect(fixture.journal.all == [
            "Mobile: paired with «iPhone Олега» (ios)",
            "Mobile: «iPhone Олега» unpaired on this Mac",
            "Mobile: paired with «iPhone Олега» (ios)",
            "Mobile: «iPhone Олега» unpaired itself",
        ])
    }

    @Test func pairingFromAnotherMacIsDropped() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        _ = try await pair(fixture.hub(), fixture)
        let events = Events()
        let elsewhere = MobileHub(
            identity: fixture.identity, store: Mobile.PairingStore(folder: fixture.folder, machine: "MAC-B"),
            handler: Mobile.BasicHandler(computer: "x", name: "x"), info: fixture.info, events: { events.add($0) })
        #expect(await elsewhere.pairings.isEmpty)
        guard case .lost(let ids)? = events.all.first else {
            Issue.record("not reported as lost")
            return
        }
        #expect(ids.count == 1)
        #expect(fixture.store.loadAll().records.isEmpty)
    }

    @Test func pairingFilesAreKeptOutOfBackups() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        _ = try await pair(hub, fixture)
        let id = try #require(await hub.pairings.first?.pairing)
        #expect(try fixture.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.folder.appending(path: "\(id).json").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    // MARK: Over a real socket

    /// A callback the system calls twice — a ping's handler after its socket was cancelled — gives its first answer and
    /// does not stop the app (#887, #888).
    @Test func aSecondCallbackIsDropped() async {
        let answer = await Mobile.firstCallback { (answer: @escaping @Sendable (Bool) -> Void) in
            answer(true)
            answer(false)
            DispatchQueue.global().async { answer(false) }
        }
        #expect(answer)
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test func pairAndSyncOverTheLANSocket() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        defer { server.stop() }
        let url = try #require(URL(string: "ws://127.0.0.1:\(port)/v1"))
        var phone = try Phone(url: try await hub.newCode(lan: ["127.0.0.1:\(port)"]))

        let pairing = URLSession.shared.webSocketTask(with: url)
        pairing.resume()
        try await pairing.send(.string(try phone.request(at: fixture.clock.now).text))
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true)
        guard case .string(let acceptText) = try await pairing.receive() else { throw Mobile.Refusal.shape }
        #expect(try phone.open(acceptText).t == .pairAccept)
        pairing.cancel(with: .normalClosure, reason: nil)

        let link = URLSession.shared.webSocketTask(with: url)
        link.resume()
        try await link.send(.string(String(decoding: try phone.frame("sync", .object([("rev", .null)]), at: fixture.clock.now), as: UTF8.self)))
        guard case .string(let stateText) = try await link.receive() else { throw Mobile.Refusal.shape }
        #expect(try phone.open(stateText).t == .state)

        try await link.send(.data(Data([1, 2, 3])))
        _ = try? await link.receive()
        #expect(link.closeCode.rawValue == 4002)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(condition())
    }
}
