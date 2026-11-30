import Foundation
import Testing
@testable import AIHubBar

/// The hub's side of the relay and of pushes (protocol README «Relay», «Push»): the vectors' relay id and pushes byte
/// for byte, and the hub with a stand-in relay — registered after the press and before `pair.accept`, pairing through
/// the mailbox, pushes only to phones that are away, unpairing there.
struct MobileRelayTests {
    typealias JSON = Mobile.JSON
    typealias Phone = MobileHubTests.Phone
    typealias Fixture = MobileHubTests.Fixture
    typealias FakeConnection = MobileHubTests.FakeConnection

    private func at(_ path: String...) -> JSON {
        var value = JSON.object(MobileProtocolTests.vectors)
        for key in path {
            value = value.object?[key] ?? .null
        }
        return value
    }

    private func b64(_ value: JSON?) -> [UInt8] {
        Libsodium.fromBase64URL(value?.string ?? "") ?? []
    }

    private var hub: Mobile.KeyPair {
        Mobile.KeyPair(publicKey: b64(at("keys", "hub", "public")), secretKey: b64(at("keys", "hub", "private")))
    }

    private var phone: Mobile.KeyPair {
        Mobile.KeyPair(publicKey: b64(at("keys", "phone", "public")), secretKey: b64(at("keys", "phone", "private")))
    }

    private var secret: [UInt8] {
        b64(at("pairing", "code", "secret"))
    }

    // MARK: Vectors

    @Test func relayID() throws {
        let id = Mobile.relayID(hubKey: hub.publicKey, phoneKey: phone.publicKey, secret: secret)
        #expect(id == at("pairing", "relay_id").string)
        #expect(id != Mobile.pairingID(hubKey: hub.publicKey, phoneKey: phone.publicKey, secret: secret))
    }

    @Test func pushesByteForByte() throws {
        let keys = try Mobile.hubSessionKeys(hub: hub, phoneKey: phone.publicKey, secret: secret)
        let cases = try #require(at("push", "pushes").array)
        #expect(cases.count == 2)
        for item in cases {
            let fields = try #require(item.object)
            let plaintext = Mobile.utf8(fields["plaintext"]?.string ?? "")
            #expect(Mobile.hex(Mobile.pushAdditionalData(pairing: keys.pairing)) == fields["ad_hex"]?.string)
            let sealed = try Mobile.sealPush(keys: keys, message: plaintext, nonce: b64(fields["nonce"]))
            let expected = try #require(fields["sealed"]?.object)
            #expect(sealed.p == expected["p"]?.string)
            #expect(sealed.n == expected["n"]?.string)
            #expect(sealed.c == expected["c"]?.string)
            // The phone opens it to the same bytes, padded to the bucket the vectors name.
            let phoneKeys = try Mobile.phoneSessionKeys(phone: phone, hubKey: hub.publicKey, secret: secret)
            let padded = try #require(Libsodium.aeadDecrypt(
                b64(expected["c"]), ad: Mobile.pushAdditionalData(pairing: keys.pairing), nonce: b64(expected["n"]),
                key: phoneKeys.rx))
            #expect(padded.count == Int(fields["padded_bytes"]?.safeInteger ?? 0))
            #expect(Libsodium.unpad(padded, blockSize: padded.count) == plaintext)
        }
    }

    /// What the phone refuses (`push.refuse`), opened the way README «Push» says: the hub's pushes must never be one.
    @Test func refusedPushes() throws {
        let phoneKeys = try Mobile.phoneSessionKeys(phone: phone, hubKey: hub.publicKey, secret: secret)
        let cases = try #require(at("push", "refuse").array)
        #expect(cases.count == 8)
        for item in cases {
            let fields = try #require(item.object)
            let code = openPush(phoneKeys, fields["sealed"], now: fields["now"]?.safeInteger ?? 0)
            #expect(code == fields["code"]?.string, "\(fields["why"]?.string ?? "")")
        }
    }

    /// The phone's checks, in the order of the TypeScript `openPush`; nil when the push opens.
    private func openPush(_ keys: Mobile.SessionKeys, _ value: JSON?, now: Int64) -> String? {
        guard let object = value?.object, Set(object.keys) == ["p", "n", "c"], let p = object["p"]?.string,
              let n = object["n"]?.string.flatMap(Libsodium.fromBase64URL),
              let c = object["c"]?.string.flatMap(Libsodium.fromBase64URL) else { return "shape" }
        guard p == keys.pairing else { return "pairing" }
        guard n.count == Libsodium.nonceBytes else { return "shape" }
        guard let padded = Libsodium.aeadDecrypt(c, ad: Mobile.pushAdditionalData(pairing: p), nonce: n, key: keys.rx) else {
            return "open"
        }
        guard Mobile.pushBuckets.contains(padded.count), let bytes = Libsodium.unpad(padded, blockSize: padded.count),
              case .known(let message)? = try? Mobile.parseMessage(bytes), message.t == .push else { return "shape" }
        if now - message.at > 86_400 || message.at - now > 60 { return "expired" }
        return nil
    }

    @Test func pushMessageFitsAndIsAPush() throws {
        let keys = try Mobile.hubSessionKeys(hub: hub, phoneKey: phone.publicKey, secret: secret)
        let body = Mobile.PushBody(
            kind: .approval, title: String(repeating: "Ж", count: 100), text: String(repeating: "я\n", count: 300),
            computer: "C0FFEE00-0000-4000-8000-000000000001", request: UUID().uuidString.lowercased(),
            session: "6f1d0c4e-9d1b-4f43-8a52-1e4b2c3d4e5f")
        let bytes = try #require(Mobile.pushMessage(body, at: 1_764_420_000))
        #expect(bytes.count <= Mobile.pushMaxMessageBytes)
        guard case .known(let message) = try Mobile.parseMessage(bytes) else {
            Issue.record("not a known message")
            return
        }
        #expect(message.t == .push)
        let title = try #require(message.b["title"]?.string)
        #expect(Mobile.textFits(title))
        #expect((message.b["text"]?.string ?? "").count <= 200 && !(message.b["text"]?.string ?? "").contains("\n"))
        #expect(message.b["request"]?.string == body.request)
        // Sealed into the bigger bucket; a random nonce every time.
        let one = try Mobile.sealPush(keys: keys, message: bytes)
        let two = try Mobile.sealPush(keys: keys, message: bytes)
        #expect(one.n != two.n && one.c != two.c)
        #expect(Libsodium.fromBase64URL(one.c)?.count == 1024 + Libsodium.tagBytes)
        // An id the schema refuses never goes out.
        var bad = body
        bad.request = "req 1"
        #expect(Mobile.pushMessage(bad, at: 1_764_420_000) == nil)
    }

    @Test func onlyTheHubSealsPushes() throws {
        let phoneKeys = try Mobile.phoneSessionKeys(phone: phone, hubKey: hub.publicKey, secret: secret)
        #expect(throws: Mobile.Refusal.direction) { try Mobile.sealPush(keys: phoneKeys, message: [0x7B, 0x7D]) }
        let keys = try Mobile.hubSessionKeys(hub: hub, phoneKey: phone.publicKey, secret: secret)
        #expect(throws: Mobile.Refusal.size) { try Mobile.sealPush(keys: keys, message: [UInt8](repeating: 0x20, count: 1024)) }
    }

    @Test func collapseIsOpaqueAndStable() throws {
        let keys = try Mobile.hubSessionKeys(hub: hub, phoneKey: phone.publicKey, secret: secret)
        let request = "8d7f6e5d4c3b2a190807060504030201"
        let one = Mobile.pushCollapse(keys: keys, kind: .approval, subject: request)
        #expect(one == Mobile.pushCollapse(keys: keys, kind: .approval, subject: request))
        #expect(one != Mobile.pushCollapse(keys: keys, kind: .waiting, subject: request))
        #expect(!one.contains(request) && one.wholeMatch(of: #/[A-Za-z0-9_.:\-]{1,64}/#) != nil)
    }

    @Test func pushWatchSaysWhatIsNew() {
        var watch = Mobile.PushWatch()
        let body = { (kind: Mobile.PushBody.Kind, subject: String) in
            Mobile.PushBody(kind: kind, title: "t", text: "x", computer: "C", run: subject)
        }
        #expect(watch.changes([("run|a", body(.run, "a"))]).isEmpty, "the first look learns only")
        #expect(watch.changes([("run|a", body(.run, "a")), ("run|b", body(.run, "b"))]).map(\.run) == ["b"])
        #expect(watch.changes([("run|b", body(.run, "b"))]).isEmpty)
        #expect(watch.changes([("run|a", body(.run, "a")), ("run|b", body(.run, "b"))]).map(\.run) == ["a"],
                "back again: a new push (a session waiting a second time)")
    }

    // MARK: The relay's words

    @Test func relayNotices() {
        let presence = Mobile.relayNotice(Mobile.utf8(#"{"relay":"presence","side":"phone","online":false}"#))
        #expect(presence == .some(Mobile.RelayNotice(side: "phone", online: false)))
        #expect(Mobile.relayNotice(Mobile.utf8(#"{"relay":"later"}"#)) == .some(nil), "skipped, not a frame")
        #expect(Mobile.relayNotice(Mobile.utf8(#"{"p":"00","d":0}"#)) == .none)
    }

    @Test func relaySetting() {
        #expect(Mobile.RelaySetting.usable("") == nil)
        #expect(Mobile.RelaySetting.usable(" https://relay.example.com/ ") == "https://relay.example.com")
        #expect(Mobile.RelaySetting.usable("http://relay.example.com") == nil)
        #expect(Mobile.RelaySetting.usable("http://192.168.1.20:8787") == nil)
        #expect(Mobile.RelaySetting.usable("ftp://relay.example.com") == nil)
        // Tests run the Debug build: a relay on this Mac (wrangler dev) is allowed there, never in a release.
        #expect(Mobile.RelaySetting.usable("http://localhost:8787") == (Mobile.allowsLocalRelay ? "http://localhost:8787" : nil))
        #expect(Mobile.RelaySetting.usable("http://localhost.evil.com:8787") == nil)
    }

    // MARK: The hub with a relay

    final class RelayLine: MobileConnection, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [String] = []
        var sent: [String] { lock.withLock { _sent } }
        var isRelay: Bool { true }
        func send(_ text: String) { lock.withLock { _sent.append(text) } }
        func close(code: UInt16, reason: String) {}
    }

    final class FakeRelay: MobileRelayRoute, @unchecked Sendable {
        let url = "https://relay.example"
        private let lock = NSLock()
        private var _registered: [Mobile.RelayTarget] = []
        private var _connected: [Mobile.RelayTarget] = []
        private var _disconnected: [String] = []
        private var _pushes: [(relay: String, kind: Mobile.PushBody.Kind, sealed: Mobile.SealedPush)] = []
        var answer: Mobile.RelayRegistration = .registered
        var online: Set<String> = []
        let line = RelayLine()
        /// Called when a pairing is registered: lets a test look at what was sent before.
        var onRegister: @Sendable () -> Void = {}

        var registered: [Mobile.RelayTarget] { lock.withLock { _registered } }
        var connected: [Mobile.RelayTarget] { lock.withLock { _connected } }
        var disconnected: [String] { lock.withLock { _disconnected } }
        var pushes: [(relay: String, kind: Mobile.PushBody.Kind, sealed: Mobile.SealedPush)] { lock.withLock { _pushes } }

        func register(_ target: Mobile.RelayTarget) async -> Mobile.RelayRegistration {
            onRegister()
            lock.withLock { _registered.append(target) }
            return answer
        }

        func connect(_ target: Mobile.RelayTarget) async -> (any MobileConnection)? {
            lock.withLock { _connected.append(target) }
            return answer == .registered ? line : nil
        }

        func disconnect(relay: String) async { lock.withLock { _disconnected.append(relay) } }
        func isPhoneOnline(relay: String) async -> Bool { lock.withLock { online.contains(relay) } }
        func push(relay: String, kind: Mobile.PushBody.Kind, collapse: String, sealed: Mobile.SealedPush) async {
            lock.withLock { _pushes.append((relay, kind, sealed)) }
        }
    }

    private func until(_ check: () -> Bool) async {
        for _ in 0..<100 where !check() {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func lanPairingIsRegisteredBeforePairAccept() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        relay.onRegister = { #expect(socket.sent.isEmpty, "pair.accept went out before the relay registration") }
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        let accept = try phone.open(try #require(socket.sent.last))
        #expect(accept.t == .pairAccept)
        let relayID = Mobile.relayID(hubKey: phone.code.hubKey, phoneKey: phone.keys.publicKey, secret: phone.code.secret)
        #expect(relay.registered.map(\.relay) == [relayID])
        #expect(relay.registered.first?.phone == "fedcba9876543210")
        #expect(await hub.pairings.first?.relay == relayID)
        await until { !relay.connected.isEmpty }
        #expect(relay.connected.map(\.relay) == [relayID], "its socket on the relay is kept open from now on")
    }

    @Test func lanPairingStillWorksWhenTheRelayIsAway() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        relay.answer = .unreachable
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        #expect(try phone.open(try #require(socket.sent.last)).t == .pairAccept)
        #expect(await hub.pairings.count == 1)
    }

    @Test func pairingThroughTheMailbox() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: []))
        #expect(await hub.openRendezvous == Mobile.rendezvous(secret: phone.code.secret))
        let request = try phone.request(at: fixture.clock.now)
        await hub.mailboxRequest(Libsodium.base64URL(request.sealed))
        await hub.mailboxRequest(Libsodium.base64URL(request.sealed)) // read again from the mailbox: the same request
        #expect(fixture.events.all.contains { if case .pending(_?) = $0 { true } else { false } })
        await hub.decide(true)
        let accept = try phone.open(try #require(relay.line.sent.first))
        #expect(accept.t == .pairAccept)
        #expect(accept.b["request"]?.string == Mobile.requestHash(sealed: request.sealed))
        #expect(relay.registered.count == 1 && relay.connected.count == 1)
        // The phone talks on the relay socket.
        await hub.received(try phone.frame("hello", .object([
            ("device", .string("fedcba9876543210")), ("name", .string("iPhone")), ("role", .string("phone")),
            ("platform", .string("ios")), ("app", .string("1.0.0")), ("protocols", .array([.integer(1)])),
        ]), at: fixture.clock.now), from: relay.line)
        #expect(try phone.open(try #require(relay.line.sent.last)).t == .hello)
    }

    @Test func secondRequestInTheMailboxIsAConflict() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        await hub.attach(relay: FakeRelay())
        let url = try await hub.newCode(lan: [])
        let first = try Phone(url: url), second = try Phone(url: url, name: "Чужой")
        await hub.mailboxRequest(Libsodium.base64URL(try first.request(at: fixture.clock.now).sealed))
        #expect(await hub.openRendezvous != nil, "still read while the request waits for the press")
        await hub.mailboxRequest(Libsodium.base64URL(try second.request(at: fixture.clock.now).sealed))
        #expect(fixture.events.all.contains(.conflict))
        #expect(await hub.openRendezvous == nil, "the code is dead")
    }

    @Test func mailboxPairingNeedsTheRelay() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        relay.answer = .taken
        await hub.attach(relay: relay)
        let phone = try Phone(url: try await hub.newCode(lan: []))
        await hub.mailboxRequest(Libsodium.base64URL(try phone.request(at: fixture.clock.now).sealed))
        await hub.decide(true)
        #expect(await hub.pairings.isEmpty)
        #expect(fixture.events.all.contains(.failed(.taken)))
        #expect(!fixture.events.all.contains { if case .paired = $0 { true } else { false } })
    }

    @Test func pushesGoOnlyToPhonesThatAreAway() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        let body = Mobile.PushBody(
            kind: .approval, title: "Claude просит разрешение", text: "ClaudePult: Bash: npm test",
            computer: fixture.identity.computer, request: "8d7f6e5d4c3b2a190807060504030201", session: "s-1")
        await hub.push(body)
        #expect(relay.pushes.isEmpty, "on the LAN: no push")
        await hub.closed(socket)
        let relayID = try #require(await hub.pairings.first?.relay)
        relay.online = [relayID]
        await hub.push(body)
        #expect(relay.pushes.isEmpty, "on the relay: no push")
        relay.online = []
        await hub.push(body)
        let sent = try #require(relay.pushes.first)
        #expect(sent.relay == relayID && sent.kind == .approval)
        let keys = try phone.keysReady()
        let ciphertext = try #require(Libsodium.fromBase64URL(sent.sealed.c))
        let nonce = try #require(Libsodium.fromBase64URL(sent.sealed.n))
        let padded = try #require(Libsodium.aeadDecrypt(
            ciphertext, ad: Mobile.pushAdditionalData(pairing: keys.pairing), nonce: nonce, key: keys.rx))
        #expect(Mobile.pushBuckets.contains(padded.count))
        let opened = try #require(Libsodium.unpad(padded, blockSize: padded.count))
        guard case .known(let message) = try Mobile.parseMessage(opened) else {
            Issue.record("not a push")
            return
        }
        #expect(message.t == .push && message.b["request"]?.string == body.request)
    }

    @Test func unpairingRemovesThePairingOnTheRelay() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        let relayID = try #require(await hub.pairings.first?.relay)
        await hub.received(try phone.frame("unpair", .object([]), at: fixture.clock.now), from: socket)
        #expect(await hub.pairings.isEmpty)
        for _ in 0..<60 where relay.disconnected.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(relay.disconnected == [relayID])
    }
}
