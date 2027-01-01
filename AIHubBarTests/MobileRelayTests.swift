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

    /// The Keychain takes a plain token only: JSON as it is was refused and the sign-in was never kept.
    @Test func theRelaySignInIsKeptInAFormTheKeychainTakes() async throws {
        let auth = Mobile.RelayAuth(url: "https://relay.example.com", device: "0123456789abcdef", token: "tok_en-1.~+/=")
        let text = try #require(Mobile.RelayKeychain.encoded(auth))
        #expect(APIKeyStore.isValid(text))
        #expect(Mobile.RelayKeychain.decoded(Mobile.RelayAuth.self, from: text) == auth)
        let keychain = Mobile.RelayKeychain(account: "test", memory: .init())
        await keychain.save(auth)
        #expect(await keychain.load() == auth)
        // Many earlier relays: the newest that fit one Keychain item are kept, none is lost to an oversized text.
        let many = (0..<12).map {
            Mobile.RelayAuth(url: "https://relay-\($0).example.com", device: "0123456789abcdef", token: String(repeating: "t", count: 43))
        }
        await keychain.saveEarlier(many)
        let kept = await keychain.loadEarlier()
        #expect(!kept.isEmpty && kept.last == many.last && kept.count < many.count)
    }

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

    @Test func aStuckSessionIsPushedOncePerAlert() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var kept = StuckWatch.Kept()
        kept.note([.init(sessionID: "a", reason: .quiet(minutes: 20)), .init(sessionID: "gone", reason: .quiet(minutes: 20))],
                  running: ["a", "b"], now: start)
        #expect(kept.entries.keys.sorted() == ["a"], "only a session that still works")
        func candidates() -> [(key: String, body: Mobile.PushBody)] {
            kept.entries.map { id, entry in
                (Mobile.stuckPushKey(session: id, at: entry.at),
                 Mobile.PushBody(kind: .stuck, title: "t", text: StuckWatch.body(entry.reason), computer: "c", session: id))
            }
        }
        var watch = Mobile.PushWatch()
        #expect(watch.changes([]).isEmpty)
        #expect(watch.changes(candidates()).map(\.kind) == [.stuck])
        kept.note([], running: ["a", "b"], now: start.addingTimeInterval(60))
        #expect(watch.changes(candidates()).isEmpty, "the same alert is not pushed again")
        kept.note([.init(sessionID: "a", reason: .loop(times: 5, command: "npm test"))], running: ["a"], now: start.addingTimeInterval(600))
        #expect(watch.changes(candidates()).map(\.session) == ["a"], "a new alert of the same session is a new push")
        kept.note([], running: [], now: start.addingTimeInterval(700))
        #expect(kept.entries.isEmpty, "the session stopped working: the alert goes")
    }

    @Test func relayNotices() {
        let presence = Mobile.relayNotice(Mobile.utf8(#"{"relay":"presence","side":"phone","online":false}"#))
        #expect(presence == .some(Mobile.RelayNotice(side: "phone", online: false)))
        #expect(Mobile.relayNotice(Mobile.utf8(#"{"relay":"later"}"#)) == .some(nil), "skipped, not a frame")
        #expect(Mobile.relayNotice(Mobile.utf8(#"{"p":"00","d":0}"#)) == .none)
    }

    @Test func relaySetting() {
        #expect(Mobile.RelaySetting.usable("") == nil)
        #expect(Mobile.RelaySetting.resolved(nil) == "https://aihubbar-relay.oleh-demishev.workers.dev")
        #expect(Mobile.RelaySetting.resolved("") == nil)
        #expect(Mobile.RelaySetting.resolved("https://relay.example.com/") == "https://relay.example.com")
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
        /// How long the relay takes to answer a registration.
        var delay: Duration = .zero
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
            if delay > .zero { try? await Task.sleep(for: delay) }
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

    @Test func aSlowRelayDoesNotHoldTheLANUp() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let events = fixture.events, clock = fixture.clock
        let hub = MobileHub(
            identity: fixture.identity, store: fixture.store,
            handler: Mobile.BasicHandler(computer: fixture.identity.computer, name: fixture.info.name), info: fixture.info,
            now: { clock.now }, relayWait: .milliseconds(300), events: { events.add($0) })
        let relay = FakeRelay()
        relay.delay = .seconds(20)
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        let started = ContinuousClock.now
        await hub.decide(true)
        #expect(ContinuousClock.now - started < .seconds(5), "«Привязать» waited for the relay")
        #expect(try phone.open(try #require(socket.sent.last)).t == .pairAccept)
        await until { !relay.connected.isEmpty }
        #expect(relay.connected.count == 1, "its relay socket is opened anyway, and registers it when it can")
    }

    @Test func aFullRelayLeavesThePairingOnTheLAN() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        relay.answer = .full
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        #expect(try phone.open(try #require(socket.sent.last)).t == .pairAccept)
        try await Task.sleep(for: .milliseconds(300))
        #expect(relay.connected.isEmpty, "no socket tries again and again on a relay that is full")
    }

    /// 2026-12-05: the token wasn't read at one start, the Mac took a new id and three pairings were refused as «taken».
    @Test func aTokenThatCannotBeReadIsNotReplaced() async throws {
        let host = "relay-\(UUID().uuidString.lowercased()).test"
        let routes = MockRelay.Routes()
        MockRelay.register(host, routes)
        defer { MockRelay.unregister(host) }
        let memory = Mobile.RelayKeychain.Memory()
        let keychain = Mobile.RelayKeychain(account: "test", memory: memory)
        let auth = Mobile.RelayAuth(url: "https://\(host)", device: "0123456789abcdef", token: "kept-token")
        await keychain.save(auth)
        memory.unreadable = true
        let relay = MobileRelay(
            url: auth.url, device: auth.device, http: MockRelay.http, keychain: keychain, removals: Mobile.RelayRemovals(file: nil))
        #expect(await relay.ensureDevice() == false)
        #expect(routes.requests.isEmpty, "nothing registered anew")
        memory.unreadable = false
        #expect(await relay.authForLinks() == auth)
        #expect(routes.requests.isEmpty)
        await relay.stop()
    }

    // MARK: Removing pairings on the relay

    @Test func aFailedRemovalIsKeptAndTriedAgain() async throws {
        let host = "relay-\(UUID().uuidString.lowercased()).test"
        let url = "https://\(host)"
        let routes = MockRelay.Routes()
        MockRelay.register(host, routes)
        defer { MockRelay.unregister(host) }
        routes.deleteStatus = 503
        let folder = FileManager.default.temporaryDirectory.appending(path: "relay-removals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let removals = Mobile.RelayRemovals(file: folder.appending(path: "removals.json"))
        let relayID = String(repeating: "ab", count: 16)

        let relay = MobileRelay(
            url: url, device: "0123456789abcdef", http: MockRelay.http, keychain: .none, removals: removals,
            removalPause: .milliseconds(200))
        await relay.disconnect(relay: relayID)
        #expect(await relay.pendingRemovals == [relayID], "503: kept")
        #expect(removals.load().map(\.relay) == [relayID], "on disk, for after a restart")
        // After a restart the removal is still there to try.
        let restarted = MobileRelay(url: url, device: "0123456789abcdef", http: MockRelay.http, keychain: .none, removals: removals)
        #expect(await restarted.pendingRemovals == [relayID])
        await restarted.stop()

        routes.deleteStatus = 204
        for _ in 0..<50 where !(await relay.pendingRemovals.isEmpty) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await relay.pendingRemovals.isEmpty, "tried again until the relay said 204")
        #expect(!removals.hasPending)
        let deletes = routes.requests.filter { $0.method == "DELETE" }
        #expect(deletes.count >= 2 && deletes.allSatisfy { $0.path == "/v1/pairings/\(relayID)" && $0.authorized })
        #expect(routes.requests.first?.path == "/v1/devices", "registered before the first DELETE")
        await relay.stop()
    }

    private final class Problems: @unchecked Sendable {
        private let lock = NSLock()
        private var _seen: [Mobile.RelayProblem] = []
        var seen: [Mobile.RelayProblem] { lock.withLock { _seen } }
        func add(_ problem: Mobile.RelayProblem) { lock.withLock { _seen.append(problem) } }
    }

    @Test func aPairingRefusedAsOneTooManyIsTakenOnceAnotherIsRemoved() async throws {
        let host = "relay-\(UUID().uuidString.lowercased()).test"
        let routes = MockRelay.Routes()
        MockRelay.register(host, routes)
        defer { MockRelay.unregister(host) }
        routes.pairingStatus = 429
        let problems = Problems()
        let relay = MobileRelay(
            url: "https://\(host)", device: "0123456789abcdef", http: MockRelay.http, keychain: .none,
            removals: Mobile.RelayRemovals(file: nil), problems: { problems.add($0) })
        let pairing = String(repeating: "cd", count: 16)
        let target = Mobile.RelayTarget(relay: String(repeating: "ab", count: 16), pairing: pairing, phone: "fedcba9876543210")
        #expect(await relay.register(target) == .full)
        #expect(problems.seen == [.full(pairing: pairing)])

        // Another phone is unpaired while the relay is still full for some reason: nothing changes.
        await relay.disconnect(relay: String(repeating: "11", count: 16))
        #expect(problems.seen.last == .full(pairing: pairing))

        routes.pairingStatus = 201
        await relay.disconnect(relay: String(repeating: "22", count: 16))
        #expect(problems.seen.last == .cleared(pairing: pairing), "registered again after the removal, no restart")
        let posts = routes.requests.filter { $0.method == "POST" && $0.path == "/v1/pairings" }.count
        await relay.disconnect(relay: String(repeating: "33", count: 16))
        #expect(routes.requests.filter { $0.method == "POST" && $0.path == "/v1/pairings" }.count == posts, "it is not full any more: not asked again")
        await relay.stop()
    }

    // MARK: Refused for Pro (4402)

    /// A hub signed in on a local WebSocket server standing for the relay, keeping one pairing's socket.
    private func keeping(on server: QuietRelay, proPause: Duration) async throws -> MobileRelay {
        let url = "http://127.0.0.1:\(try await server.start())"
        let keychain = Mobile.RelayKeychain(account: "test", memory: .init())
        await keychain.save(Mobile.RelayAuth(url: url, device: "0123456789abcdef", token: "token-1"))
        let relay = MobileRelay(
            url: url, device: "0123456789abcdef", keychain: keychain, removals: Mobile.RelayRemovals(file: nil),
            proPause: proPause)
        let target = Mobile.RelayTarget(
            relay: String(repeating: "ab", count: 16), pairing: String(repeating: "cd", count: 16), phone: "fedcba9876543210")
        Task { _ = await relay.connect(target) }
        return relay
    }

    /// The relay closes the socket with 4402 (beyond the free tier, no Pro; burned the relay's free requests on
    /// 2026-12-21 when retried every 30 s with a repair every minute): no repair, the next try after the pause.
    @Test func aSocketRefusedForProIsTriedAgainOnlyAfterThePause() async throws {
        let server = try QuietRelay(closing: Mobile.CloseCode.proRequired.rawValue)
        defer { server.stop() }
        let relay = try await keeping(on: server, proPause: .seconds(4))
        await until { server.opened >= 1 }
        #expect(server.opened == 1)
        try await Task.sleep(for: .milliseconds(2500))
        #expect(server.accepted == 1, "no socket after 1 s and 2 s, and no repair (it would come over HTTP)")
        for _ in 0..<80 where server.opened < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.opened == 2, "one more try once the pause is over")
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.accepted == 2)
        await relay.stop()
    }

    /// Any other close of a socket that opened keeps the usual pause: 1 s, then 2 s.
    @Test func aSocketClosedOtherwiseIsTriedAgainSoon() async throws {
        let server = try QuietRelay(closing: 1000, greeting: #"{"relay":"presence","side":"phone","online":false}"#)
        defer { server.stop() }
        let relay = try await keeping(on: server, proPause: .seconds(600))
        for _ in 0..<80 where server.opened < 3 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.opened >= 3, "the usual backoff, not the Pro pause")
        await relay.stop()
    }

    /// A socket that didn't open for another reason is still repaired (its HTTP calls reach the server too, which is
    /// what the Pro test counts on to see that no repair came).
    @Test func aSocketThatDidNotOpenIsStillRepaired() async throws {
        let server = try QuietRelay(closing: 1000)
        defer { server.stop() }
        let relay = try await keeping(on: server, proPause: .seconds(600))
        for _ in 0..<50 where server.accepted < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.opened == 1 && server.accepted >= 2, "the repair's call came")
        await relay.stop()
    }

    // MARK: The relay down (5xx / 429)

    private static let pairingA = Mobile.RelayTarget(
        relay: String(repeating: "ab", count: 16), pairing: String(repeating: "cd", count: 16), phone: "fedcba9876543210")
    private static let pairingB = Mobile.RelayTarget(
        relay: String(repeating: "12", count: 16), pairing: String(repeating: "34", count: 16), phone: "0123012301230123")

    /// A hub signed in on a local server standing for a relay that refuses everything with one status.
    private func hub(on server: RefusingRelay, downPause: Mobile.RelayDownPause, outage: Mobile.RelayOutage) async throws
        -> (relay: MobileRelay, url: String) {
        let url = "http://127.0.0.1:\(try await server.start())"
        let keychain = Mobile.RelayKeychain(account: "test", memory: .init())
        await keychain.save(Mobile.RelayAuth(url: url, device: "0123456789abcdef", token: "token-1"))
        let relay = MobileRelay(
            url: url, device: "0123456789abcdef", keychain: keychain, removals: Mobile.RelayRemovals(file: nil),
            proPause: .seconds(600), downPause: downPause, outage: outage)
        return (relay, url)
    }

    /// Cloudflare's free plan answers 500 to everything once the day's Durable Objects requests are spent (till 01:00;
    /// 2026-12-22: about 130 such answers per 10 min per Mac). No repair, and the next try only after the pause.
    @Test func aSocketTheRelayAnswers500ToIsTriedAgainOnlyAfterThePause() async throws {
        let server = try RefusingRelay(status: 500)
        defer { server.stop() }
        let outage = Mobile.RelayOutage()
        let (relay, url) = try await hub(on: server, downPause: .init(first: .seconds(7), cap: .seconds(7)), outage: outage)
        Task { _ = await relay.connect(Self.pairingA) }
        await until { server.upgrades >= 1 }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(server.upgrades == 1, "no socket after 1 s and 2 s")
        #expect(server.calls.isEmpty, "no repair: its calls would be refused too")
        #expect(outage.pausedUntil(url) != nil)
        for _ in 0..<120 where server.upgrades < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.upgrades == 2, "one more try once the pause is over")
        #expect(server.calls.isEmpty)
        await relay.stop()
    }

    /// 429 and 503 with `Retry-After`: no try before it, even when the pause would be shorter; no repair either.
    @Test(arguments: [429, 503]) func aSocketTheRelayRefusesWithRetryAfterWaitsForIt(status: Int) async throws {
        let server = try RefusingRelay(status: status, retryAfter: 7)
        defer { server.stop() }
        let (relay, _) = try await hub(
            on: server, downPause: .init(first: .seconds(1), cap: .seconds(30)), outage: Mobile.RelayOutage())
        Task { _ = await relay.connect(Self.pairingA) }
        await until { server.upgrades >= 1 }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(server.upgrades == 1, "Retry-After (7 s) wins over the 1 s pause")
        #expect(server.calls.isEmpty, "no repair")
        for _ in 0..<120 where server.upgrades < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.upgrades == 2)
        await relay.stop()
    }

    /// Any other refusal (404: the relay let the pairing go) is the relay working for that socket: repaired and tried
    /// again soon. It doesn't clear the relay's pause either (only a socket that opens does): the next 5xx doubles it.
    @Test func aSocketTheRelayAnswers404ToIsRepairedAndTriedAgainSoon() async throws {
        let server = try RefusingRelay(status: 404)
        defer { server.stop() }
        let outage = Mobile.RelayOutage()
        let pause = Mobile.RelayDownPause(first: .seconds(1), cap: .seconds(600))
        let (relay, url) = try await hub(on: server, downPause: pause, outage: outage)
        outage.down(url, status: 500, retryAfter: nil, pause: pause, now: .now - .seconds(2)) // over a second ago
        Task { _ = await relay.connect(Self.pairingA) }
        for _ in 0..<60 where server.upgrades < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.upgrades >= 2, "the usual backoff, not the pause")
        #expect(server.calls.contains("/v1/devices/me") && server.calls.contains("/v1/pairings"), "repaired")
        #expect(outage.pausedUntil(url) == nil)
        await relay.stop()
        let now = ContinuousClock.now
        #expect(outage.down(url, status: 500, retryAfter: nil, pause: pause, now: now) == now + .seconds(2), "not reset by 404")
    }

    /// All pairings of one relay are down together: one refused try pauses the others, which don't ask on their own.
    @Test func otherPairingsWaitOutTheRelaysPause() async throws {
        let server = try RefusingRelay(status: 500)
        defer { server.stop() }
        let (relay, _) = try await hub(
            on: server, downPause: .init(first: .seconds(600), cap: .seconds(600)), outage: Mobile.RelayOutage())
        Task { _ = await relay.connect(Self.pairingA) }
        await until { server.upgrades >= 1 }
        try await Task.sleep(for: .milliseconds(300))
        Task { _ = await relay.connect(Self.pairingB) }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(server.upgrades == 1, "the second pairing waits for the pause too")
        #expect(server.calls.isEmpty)
        await relay.stop()
    }

    /// The pause doubles while the relay stays down, up to the cap, honours a longer `Retry-After` within the cap,
    /// starts over once a socket opens, and forgets a pause that ended more than `cap` ago.
    @Test func theRelaysPauseDoublesUpToTheCap() {
        let outage = Mobile.RelayOutage(), url = "https://relay.test"
        let pause = Mobile.RelayDownPause(first: .seconds(100), cap: .seconds(400))
        var now = ContinuousClock.now
        /// The next refusal, the moment the pause before it is over (or `later` after that).
        func next(_ retryAfter: Duration? = nil, later: Duration = .zero) -> Duration {
            now += later
            let until = outage.down(url, status: 500, retryAfter: retryAfter, pause: pause, now: now)
            defer { now = until }
            return until - now
        }
        #expect(next() == .seconds(100))
        #expect(next() == .seconds(200))
        #expect(next() == .seconds(400))
        #expect(next() == .seconds(400), "at most the cap")
        #expect(next(.seconds(6000)) == .seconds(400), "Retry-After within the cap")
        #expect(next(later: .seconds(399)) == .seconds(400), "still the grown pause within `cap` after the last")
        #expect(next(later: .seconds(401)) == .seconds(100), "a pause that ended longer ago is forgotten")
        outage.up(url)
        #expect(next() == .seconds(100), "back to the first pause once a socket opened")
        #expect(next(.seconds(300)) == .seconds(300), "a longer Retry-After is waited for")
        // A pause still running is kept as it is: the second socket refused in the same moment doesn't double it.
        let long = Mobile.RelayDownPause(first: .seconds(60), cap: .seconds(600))
        let first = outage.down("https://other.test", status: 500, retryAfter: nil, pause: long)
        #expect(outage.down("https://other.test", status: 503, retryAfter: nil, pause: long) == first)
        #expect(outage.pausedUntil("https://other.test") == first)
    }

    /// A socket waiting out the pause goes on soon after another socket opened (a stray 502 during a relay deploy must
    /// not keep it out for minutes), looking again every `recheck`.
    @Test func aSocketWaitingGoesOnOnceAnotherOpened() async throws {
        let outage = Mobile.RelayOutage(), url = "https://relay.test"
        let pause = Mobile.RelayDownPause(first: .seconds(600), cap: .seconds(600), recheck: .milliseconds(100))
        outage.down(url, status: 502, retryAfter: nil, pause: pause)
        let waiting = Task { await outage.waitWhileDown(url, pause: pause) }
        try await Task.sleep(for: .milliseconds(300))
        outage.up(url)
        let start = ContinuousClock.now
        await waiting.value
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func removalsForAnEarlierRelayGoWithItsToken() async throws {
        let old = "relay-\(UUID().uuidString.lowercased()).test", new = "relay-\(UUID().uuidString.lowercased()).test"
        let oldRoutes = MockRelay.Routes(), newRoutes = MockRelay.Routes()
        MockRelay.register(old, oldRoutes)
        MockRelay.register(new, newRoutes)
        defer { MockRelay.unregister(old); MockRelay.unregister(new) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "relay-removals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let removals = Mobile.RelayRemovals(file: folder.appending(path: "removals.json"))
        let relayID = String(repeating: "ab", count: 16)
        removals.save([.init(url: "https://\(old)", relay: relayID)])
        let keychain = Mobile.RelayKeychain(account: "test", memory: .init())
        await keychain.save(Mobile.RelayAuth(url: "https://\(old)", device: "0123456789abcdef", token: "token-1"))

        oldRoutes.deleteStatus = 503
        let relay = MobileRelay(
            url: "https://\(new)", device: "0123456789abcdef", http: MockRelay.http, keychain: keychain, removals: removals,
            removalPause: .milliseconds(200))
        await relay.retryRemovals()
        #expect(removals.load().count == 1, "the earlier relay is away: kept")
        #expect(await keychain.loadEarlier().map(\.url) == ["https://\(old)"], "its token is kept aside")
        // This relay's token replaces the saved one; the earlier relay's stays aside.
        #expect(await relay.ensureDevice())
        #expect(await keychain.load()?.url == "https://\(new)")

        oldRoutes.deleteStatus = 204
        for _ in 0..<50 where removals.hasPending {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!removals.hasPending, "tried again until the earlier relay said 204")
        let deletes = oldRoutes.requests.filter { $0.method == "DELETE" }
        #expect(deletes.count >= 2 && deletes.allSatisfy { $0.path == "/v1/pairings/\(relayID)" && $0.authorized })
        #expect(!newRoutes.requests.contains { $0.method == "DELETE" })
        #expect(await keychain.loadEarlier().isEmpty, "nothing left to remove there: the token goes")
        await relay.stop()
    }

    @Test func removalsForARelayWhoseTokenIsGoneAreLetGo() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "relay-removals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let removals = Mobile.RelayRemovals(file: folder.appending(path: "removals.json"))
        removals.save([.init(url: "https://gone.test", relay: String(repeating: "ab", count: 16))])
        let relay = MobileRelay(url: "https://now.test", device: "0123456789abcdef", http: MockRelay.http, keychain: .none, removals: removals)
        await relay.retryRemovals()
        #expect(!removals.hasPending)
        await relay.stop()
    }

    @Test func pairingThroughTheMailbox() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let relay = FakeRelay()
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: []))
        #expect(await hub.openRendezvous == [Mobile.rendezvous(secret: phone.code.secret)])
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
        #expect(!(await hub.openRendezvous).isEmpty, "still read while the request waits for the press")
        await hub.mailboxRequest(Libsodium.base64URL(try second.request(at: fixture.clock.now).sealed))
        #expect(fixture.events.all.contains(.conflict))
        #expect((await hub.openRendezvous).isEmpty, "the code is dead")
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

/// The relay's HTTP side for tests: answers by host, so tests running at once don't meet.
final class MockRelay: URLProtocol, @unchecked Sendable {
    final class Routes: @unchecked Sendable {
        struct Request: Sendable {
            let method: String
            let path: String
            let authorized: Bool
        }

        private let lock = NSLock()
        private var _deleteStatus = 204
        private var _pairingStatus = 201
        var pairingStatus: Int {
            get { lock.withLock { _pairingStatus } }
            set { lock.withLock { _pairingStatus = newValue } }
        }
        private var _requests: [Request] = []
        var deleteStatus: Int {
            get { lock.withLock { _deleteStatus } }
            set { lock.withLock { _deleteStatus = newValue } }
        }
        var requests: [Request] { lock.withLock { _requests } }

        func answer(_ request: URLRequest) -> (Int, Data) {
            let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
            let authorized = request.value(forHTTPHeaderField: "Authorization") == "Bearer 0123456789abcdef.token-1"
            lock.withLock { _requests.append(Request(method: method, path: path, authorized: authorized)) }
            switch (method, path) {
            case ("POST", "/v1/devices"): return (201, Data(#"{"token":"token-1"}"#.utf8))
            case ("POST", "/v1/pairings"): return (pairingStatus, Data())
            case ("DELETE", _): return (deleteStatus, Data())
            default: return (404, Data())
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Routes] = [:]

    static func register(_ host: String, _ table: Routes) { lock.withLock { routes[host] = table } }
    static func unregister(_ host: String) { _ = lock.withLock { routes.removeValue(forKey: host) } }

    static var http: Mobile.RelayHTTP {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockRelay.self]
        return Mobile.RelayHTTP(session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let table = Self.lock.withLock { request.url?.host.flatMap { Self.routes[$0] } }
        let (status, body) = table?.answer(request) ?? (404, Data())
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
