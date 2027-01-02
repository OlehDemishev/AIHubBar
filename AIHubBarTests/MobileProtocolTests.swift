import Foundation
import Testing
@testable import AIHubBar

/// Every case of the mobile protocol's test vectors (`Fixtures/mobile-protocol-v1.json`, copied from the private
/// repository AIHubBar-mobile, `protocol/vectors/v1.json`; test keys only).
struct MobileProtocolTests {
    typealias JSON = Mobile.JSON

    private final class Marker {}

    static let vectors = read("mobile-protocol-v1")

    /// Messages added to the protocol that the Windows app, which reads the same file, doesn't know yet. They go into it
    /// once it does.
    static let next = read("mobile-protocol-v1-next")

    private static func read(_ name: String) -> [String: JSON] {
        let bundle = Bundle(for: Marker.self)
        let url = bundle.url(forResource: name, withExtension: "json")
            ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).json")
        let data = (try? Data(contentsOf: url)) ?? Data()
        return (try? Mobile.parseJSON(Array(data)).object) ?? [:]
    }

    private func messages(_ kind: String) throws -> [JSON] {
        let old = try #require(Self.vectors["messages"]?.object?[kind]?.array)
        let new = try #require(Self.next["messages"]?.object?[kind]?.array)
        return old + new
    }

    // MARK: Helpers

    private func at(_ path: String...) -> JSON {
        var value = JSON.object(Self.vectors)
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

    private var expires: Int64 {
        at("pairing", "code", "expires").safeInteger ?? 0
    }

    private func hubKeys() throws -> Mobile.SessionKeys {
        try Mobile.hubSessionKeys(hub: hub, phoneKey: phone.publicKey, secret: secret)
    }

    private func phoneKeys() throws -> Mobile.SessionKeys {
        try Mobile.phoneSessionKeys(phone: phone, hubKey: hub.publicKey, secret: secret)
    }

    private func refusal(_ body: () throws -> Void) -> Mobile.Refusal? {
        do {
            try body()
            return nil
        } catch let error as Mobile.Refusal {
            return error
        } catch {
            Issue.record("not a refusal: \(error)")
            return nil
        }
    }

    // MARK: Keys

    @Test func vectorsLoaded() {
        #expect(Self.vectors["protocol"]?.safeInteger == 1)
    }

    @Test func keysFromSeeds() throws {
        for name in ["hub", "phone", "other_hub"] {
            let seed = try #require(Mobile.unhex(at("keys", name, "seed_hex").string ?? ""))
            let pair = try #require(Mobile.KeyPair.fromSeed(seed))
            #expect(pair.publicKey == b64(at("keys", name, "public")), "\(name)")
            #expect(pair.secretKey == b64(at("keys", name, "private")), "\(name)")
        }
        let second = try #require(Mobile.KeyPair.fromSeed(Mobile.unhex(at("pairing", "second_phone", "seed_hex").string ?? "") ?? []))
        #expect(second.publicKey == b64(at("pairing", "second_phone", "public")))
    }

    @Test func publicKeyFromAStoredSecretKey() throws {
        let pair = try #require(Mobile.KeyPair(secretKey: hub.secretKey))
        #expect(pair.publicKey == hub.publicKey)
        #expect(Mobile.KeyPair(secretKey: [1, 2, 3]) == nil)
    }

    // MARK: The QR code

    @Test func qrCodeImage() throws {
        let image = try #require(QRCode.image(at("pairing", "url").string ?? ""))
        #expect(image.size.width >= 41 && image.size.width == image.size.height)
    }

    @Test func pairingURLByteForByte() throws {
        let code = at("pairing", "code")
        let parsed = try Mobile.parsePairingURL(at("pairing", "url").string ?? "")
        #expect(parsed == pairingCode(code))
        #expect(try Mobile.pairingURL(pairingCode(code)) == at("pairing", "url").string)
    }

    private func pairingCode(_ value: JSON) -> Mobile.PairingCode {
        let fields = value.object ?? [:]
        return Mobile.PairingCode(
            hub: fields["hub"]?.string ?? "", hubKey: b64(fields["hub_key"]), secret: b64(fields["secret"]),
            expires: fields["expires"]?.safeInteger ?? 0, name: fields["name"]?.string ?? "",
            relay: fields["relay"]?.string ?? "", lan: fields["lan"]?.array?.compactMap { $0.string } ?? [])
    }

    @Test func acceptedURLs() throws {
        let cases = try #require(at("pairing", "accept_urls").array)
        #expect(cases.count == 2)
        for item in cases {
            let fields = try #require(item.object)
            let parsed = try Mobile.parsePairingURL(fields["url"]?.string ?? "")
            #expect(parsed == pairingCode(fields["code"] ?? .null), "\(fields["why"]?.string ?? "")")
        }
    }

    @Test func refusedURLs() throws {
        let cases = try #require(at("pairing", "refuse_urls").array)
        #expect(cases.count == 9)
        for item in cases {
            let fields = try #require(item.object)
            let code = refusal { _ = try Mobile.parsePairingURL(fields["url"]?.string ?? "") }
            #expect(code?.rawValue == fields["code"]?.string, "\(fields["why"]?.string ?? "")")
        }
    }

    @Test func hubMakesACodeItCanRead() throws {
        let made = try Mobile.OpenCode.make(
            hubID: "0123456789abcdef", hub: hub, name: "Mac mini Олега", relay: "https://relay.example",
            lan: ["192.168.1.20:47321"], now: 1_764_420_000)
        let parsed = try Mobile.parsePairingURL(made.url)
        #expect(parsed.secret == made.code.secret && parsed.secret.count == 32)
        #expect(parsed.expires == 1_764_420_300 && made.code.expires == 1_764_420_300)
        #expect(made.url.contains("&e=1764420300&"))
    }

    // MARK: Derived values

    @Test func derivedValues() throws {
        #expect(Mobile.rendezvous(secret: secret) == at("pairing", "rendezvous").string)
        #expect(Libsodium.base64URL(Mobile.proof(secret: secret, phoneKey: phone.publicKey)) == at("pairing", "proof").string)
        #expect(Mobile.sas(hubKey: hub.publicKey, phoneKey: phone.publicKey, secret: secret) == at("pairing", "sas").string)
        #expect(Mobile.pairingID(hubKey: hub.publicKey, phoneKey: phone.publicKey, secret: secret) == at("pairing", "pairing_id").string)
        #expect(Mobile.requestHash(sealed: b64(at("pairing", "request", "sealed"))) == at("pairing", "request", "request_hash").string)
        #expect(at("pairing", "request", "rv").string == at("pairing", "rendezvous").string)
    }

    @Test func sessionKeys() throws {
        let hubSide = try hubKeys(), phoneSide = try phoneKeys()
        #expect(Libsodium.base64URL(hubSide.tx) == at("pairing", "session", "hub_tx").string)
        #expect(Libsodium.base64URL(hubSide.rx) == at("pairing", "session", "hub_rx").string)
        #expect(Libsodium.base64URL(phoneSide.tx) == at("pairing", "session", "phone_tx").string)
        #expect(Libsodium.base64URL(phoneSide.rx) == at("pairing", "session", "phone_rx").string)
        #expect(hubSide.pairing == at("pairing", "pairing_id").string && phoneSide.pairing == hubSide.pairing)
        let kx = try #require(Libsodium.kxSessionKeys(
            server: true, publicKey: hub.publicKey, secretKey: hub.secretKey, other: phone.publicKey))
        #expect(Libsodium.base64URL(kx.tx) == at("pairing", "session", "kx_hub_tx").string)
    }

    @Test func earlierPairingOfTheSameKeys() throws {
        let earlier = b64(at("pairing", "earlier_pairing", "secret"))
        let keys = try Mobile.hubSessionKeys(hub: hub, phoneKey: phone.publicKey, secret: earlier)
        #expect(keys.pairing == at("pairing", "earlier_pairing", "pairing_id").string)
        #expect(Libsodium.base64URL(keys.tx) == at("pairing", "earlier_pairing", "hub_tx").string)
    }

    @Test func lowOrderKeysAreRefused() {
        let zero = [UInt8](repeating: 0, count: 32)
        var one = zero
        one[0] = 1
        for key in [zero, one] {
            #expect(throws: Mobile.Refusal.key) { try Mobile.hubSessionKeys(hub: hub, phoneKey: key, secret: secret) }
        }
        #expect(Libsodium.scalarMult(secretKey: hub.secretKey, publicKey: zero) == nil)
    }

    // MARK: pair.request

    @Test func openPairRequest() throws {
        let sealed = at("pairing", "request", "sealed").string ?? ""
        let request = try Mobile.openPairRequest(sealed: sealed, hub: hub, secret: secret, expires: expires, now: 1_764_420_100)
        let expected = try #require(at("pairing", "request", "opens_to").object)
        #expect(request.phoneKey == b64(expected["phone_key"]))
        #expect(request.device == expected["device"]?.string)
        #expect(request.name == expected["name"]?.string)
        #expect(request.platform.rawValue == expected["platform"]?.string)
        #expect(request.model == expected["model"]?.string)
        #expect(request.app == expected["app"]?.string)
        #expect(request.at == expected["at"]?.safeInteger)
        #expect(request.hash == at("pairing", "request", "request_hash").string)
        #expect(throws: Mobile.Refusal.open) {
            try Mobile.openPairRequest(
                sealed: sealed, hub: Mobile.KeyPair(publicKey: b64(at("keys", "other_hub", "public")),
                                                     secretKey: b64(at("keys", "other_hub", "private"))),
                secret: secret, expires: expires, now: 1_764_420_100)
        }
    }

    @Test func refusedRequests() throws {
        let cases = try #require(at("pairing", "refuse_requests").array)
        #expect(cases.count == 9)
        for item in cases {
            let fields = try #require(item.object)
            let code = refusal {
                _ = try Mobile.openPairRequest(
                    sealed: fields["sealed"]?.string ?? "", hub: hub, secret: secret, expires: expires,
                    now: fields["now"]?.safeInteger ?? 0)
            }
            #expect(code?.rawValue == fields["code"]?.string, "\(fields["why"]?.string ?? "")")
        }
    }

    @Test func requestsTheHubMustRefuseBeforeOpening() {
        let tooBig = Libsodium.base64URL([UInt8](repeating: 7, count: 4097))
        #expect(throws: Mobile.Refusal.size) {
            try Mobile.openPairRequest(sealed: tooBig, hub: hub, secret: secret, expires: expires, now: 1)
        }
        #expect(throws: Mobile.Refusal.shape) {
            try Mobile.openPairRequest(sealed: "not base64!", hub: hub, secret: secret, expires: expires, now: 1)
        }
    }

    @Test func oneRequestPerCode() throws {
        var code = Mobile.OpenCode(hub: hub, secret: secret, expires: expires)
        let steps = try #require(at("pairing", "conflict", "steps").array)
        #expect(steps.count == 4)
        for step in steps {
            let fields = try #require(step.object)
            let result = refusal {
                _ = try code.offer(fields["sealed"]?.string ?? "", now: fields["now"]?.safeInteger ?? 0)
            }
            #expect((result?.rawValue ?? "ok") == fields["expect"]?.string, "\(fields["note"]?.string ?? "")")
        }
        #expect(code.dead)
    }

    @Test func pairAcceptNamesTheRequest() throws {
        let cases = try #require(at("pairing", "accept_check").array)
        #expect(cases.count == 2)
        for item in cases {
            let fields = try #require(item.object)
            let matches = Mobile.requestHash(sealed: b64(fields["sent"])) == fields["request"]?.string
            #expect((matches ? "ok" : "proof") == fields["expect"]?.string, "\(fields["why"]?.string ?? "")")
        }
    }

    @Test func pairAcceptIsWrittenAsTheVectorsWriteIt() throws {
        let frame = try #require(at("frames").array?.first?.object)
        let plaintext = try #require(frame["plaintext"]?.string)
        let written = Mobile.pairAccept(
            hub: "0123456789abcdef", hubName: "Mac mini Олега (дом)", computer: "C0FFEE00-0000-4000-8000-000000000001",
            relay: "https://aihubbar-relay.example.workers.dev", request: at("pairing", "request", "request_hash").string ?? "",
            id: "11111111111111111111111111111111", at: 1_764_420_110)
        #expect(written == Mobile.utf8(plaintext))
    }

    // MARK: Padding and frames

    @Test func padding() throws {
        #expect(at("padding", "buckets").array?.compactMap { $0.safeInteger } == Mobile.buckets.map(Int64.init))
        let cases = try #require(at("padding", "cases").array)
        #expect(cases.count == 5)
        for item in cases {
            let pair = try #require(item.array?.compactMap { $0.safeInteger })
            let message = [UInt8](repeating: 0x61, count: Int(pair[0]))
            let padded = try Mobile.pad(message)
            #expect(padded.count == Int(pair[1]), "\(pair[0])")
            #expect(try Mobile.unpad(padded) == message)
        }
        #expect(throws: Mobile.Refusal.size) { try Mobile.pad([UInt8](repeating: 0x61, count: 65_520)) }
        #expect(throws: Mobile.Refusal.shape) { try Mobile.unpad([UInt8](repeating: 0, count: 256)) }
        #expect(throws: Mobile.Refusal.shape) { try Mobile.unpad([0x80] + [UInt8](repeating: 0, count: 254)) }
    }

    @Test func framesByteForByte() throws {
        let frames = try #require(at("frames").array)
        #expect(frames.count == 5)
        let hubSide = try hubKeys(), phoneSide = try phoneKeys()
        for item in frames {
            let fields = try #require(item.object)
            let fromHub = fields["from"]?.string == "hub"
            let sender = fromHub ? hubSide : phoneSide, receiver = fromHub ? phoneSide : hubSide
            let counter = try #require(fields["q"]?.safeInteger)
            let plaintext = Mobile.utf8(fields["plaintext"]?.string ?? "")
            #expect(Mobile.hex(Mobile.additionalData(pairing: sender.pairing, direction: sender.sends, counter: counter))
                    == fields["ad"]?.string)
            #expect(try Mobile.pad(plaintext).count == Int(fields["padded_bytes"]?.safeInteger ?? 0))
            let frame = try Mobile.sealFrame(keys: sender, counter: counter, message: plaintext, nonce: b64(fields["nonce"]))
            let expected = try #require(fields["frame"]?.object)
            #expect(frame.p == expected["p"]?.string)
            #expect(Int64(frame.d.rawValue) == expected["d"]?.safeInteger)
            #expect(frame.q == expected["q"]?.safeInteger)
            #expect(frame.n == expected["n"]?.string)
            #expect(frame.c == expected["c"]?.string, "frame \(counter) from \(fields["from"]?.string ?? "")")
            let parsed = try Mobile.parseFrame(Mobile.utf8(frame.json))
            #expect(parsed == frame)
            #expect(try Mobile.openFrame(keys: receiver, frame: parsed) == plaintext)
        }
    }

    @Test func counterPastTheLimitIsNotSealed() throws {
        #expect(throws: Mobile.Refusal.shape) {
            try Mobile.sealFrame(keys: try hubKeys(), counter: Mobile.maxSafeInteger + 1, message: [])
        }
    }

    @Test func refusedFrames() throws {
        let cases = try #require(at("refuse_frames").array)
        #expect(cases.count == 15)
        let hubSide = try hubKeys(), phoneSide = try phoneKeys()
        for item in cases {
            let fields = try #require(item.object)
            let keys = fields["to"]?.string == "hub" ? hubSide : phoneSide
            var receiver = Mobile.FrameReceiver(keys: keys, window: Mobile.ReplayWindow()) { _ in }
            let code = refusal { _ = try receiver.receive(Mobile.utf8(fields["json"]?.string ?? "")) }
            #expect(code?.rawValue == fields["code"]?.string, "\(fields["why"]?.string ?? "")")
            #expect(receiver.window == Mobile.ReplayWindow(), "\(fields["why"]?.string ?? ""): window changed")
        }
    }

    @Test func receiveStepByStep() throws {
        let keys = at("receive", "to").string == "hub" ? try hubKeys() : try phoneKeys()
        var persisted: [Mobile.ReplayWindow] = []
        var receiver = Mobile.FrameReceiver(keys: keys, window: Mobile.ReplayWindow()) { persisted.append($0) }
        let steps = try #require(at("receive", "steps").array)
        #expect(steps.count == 7)
        for (index, step) in steps.enumerated() {
            let fields = try #require(step.object)
            let before = receiver.window, writes = persisted.count
            let code = refusal { _ = try receiver.receive(Mobile.utf8(fields["json"]?.string ?? "")) }
            #expect((code?.rawValue ?? "ok") == fields["expect"]?.string, "step \(index)")
            if code == nil {
                #expect(persisted.count == writes + 1 && persisted.last == receiver.window, "step \(index): not persisted")
            } else {
                #expect(receiver.window == before && persisted.count == writes, "step \(index): window changed")
            }
        }
    }

    /// README «Replay»: a window that could not be written hands nothing on and stays as it was.
    @Test func nothingIsHandedOnWhenTheWindowIsNotWritten() throws {
        struct DiskFull: Error {}
        let first = try #require(at("receive", "steps").array?.first?.object?["json"]?.string)
        var receiver = Mobile.FrameReceiver(keys: try phoneKeys(), window: Mobile.ReplayWindow()) { _ in throw DiskFull() }
        #expect(throws: DiskFull.self) { _ = try receiver.receive(Mobile.utf8(first)) }
        #expect(receiver.window == Mobile.ReplayWindow())
    }

    @Test func replayWindow() throws {
        #expect(at("replay", "window").safeInteger == Int64(Mobile.ReplayWindow.size))
        var window = Mobile.ReplayWindow()
        let steps = try #require(at("replay", "steps").array)
        #expect(steps.count == 17)
        for (index, step) in steps.enumerated() {
            let pair = try #require(step.array)
            let counter = try #require(pair[0].safeInteger)
            let accepted = (try? window.accept(counter)) != nil
            #expect(accepted == pair[1].bool, "step \(index): q = \(counter)")
        }
    }

    @Test func replayWindowEdges() throws {
        var window = Mobile.ReplayWindow()
        try window.accept(Mobile.maxSafeInteger)
        #expect(!window.fresh(Mobile.maxSafeInteger))
        #expect(window.fresh(Mobile.maxSafeInteger - 255))
        #expect(!window.fresh(Mobile.maxSafeInteger - 256))
        var spread = Mobile.ReplayWindow()
        for counter in stride(from: Int64(0), through: 255, by: 1) { try spread.accept(counter) }
        #expect(!spread.fresh(0) && !spread.fresh(63) && !spread.fresh(64) && !spread.fresh(200))
        try spread.accept(300)
        #expect(spread.fresh(299) && !spread.fresh(255) && !spread.fresh(44))
    }

    // MARK: The pairing on disk

    private func vectorRecord() throws -> Mobile.PairingRecord {
        let keys = try hubKeys()
        return Mobile.PairingRecord(
            pairing: keys.pairing,
            phone: .init(device: "fedcba9876543210", name: "iPhone Олега", platform: "ios", model: "iPhone18,2", app: "1.0.0"),
            phoneKey: Libsodium.base64URL(phone.publicKey), tx: Libsodium.base64URL(keys.tx), rx: Libsodium.base64URL(keys.rx),
            paired: 1_764_420_110, next: 0, window: Mobile.ReplayWindow())
    }

    @Test func pairingStoreKeepsTheRecord() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Mobile.PairingStore(folder: folder, machine: "MAC-A")
        #expect(store.loadAll().records.isEmpty)
        var record = try vectorRecord()
        for counter: Int64 in [0, 1, 5, 63, 64, 200, 255] { try record.window.accept(counter) }
        record.next = 9_007_199_254_740_990
        try store.save(record)
        #expect(store.loadAll().records == [record])
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "\(record.pairing).json").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        #expect(throws: Mobile.PairingStore.Failure.self) {
            var bad = record
            bad.pairing = "../x"
            try store.save(bad)
        }

        // A copy on another Mac is lost: dropped, so the phone pairs again.
        let elsewhere = Mobile.PairingStore(folder: folder, machine: "MAC-B")
        let read = elsewhere.loadAll()
        #expect(read.records.isEmpty && read.lost == [record.pairing])
        #expect(store.loadAll().records.isEmpty)
    }

    @Test func sessionWritesTheWindowBeforeHandingOn() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Mobile.PairingStore(folder: folder, machine: "MAC-A")
        let frames = try #require(at("frames").array)
        let fromPhone = try #require(frames.compactMap { $0.object }.first { $0["from"]?.string == "phone" && $0["q"]?.safeInteger == 7 })
        let json = try #require(fromPhone["frame"]?.object)
        let text = Mobile.JSONOut.object([
            ("p", .string(json["p"]?.string ?? "")), ("d", .integer(1)), ("q", .integer(7)),
            ("n", .string(json["n"]?.string ?? "")), ("c", .string(json["c"]?.string ?? "")),
        ]).text
        var session = try #require(Mobile.PairingSession(record: try vectorRecord(), store: store))
        guard case .known(let message) = try session.open(Mobile.utf8(text)) else {
            Issue.record("not opened")
            return
        }
        #expect(message.t == .approvalAnswer)
        let saved = try #require(store.loadAll().records.first)
        #expect(saved.window == session.record.window && saved.window.highest == 7)
        #expect(throws: Mobile.Refusal.replay) { try session.open(Mobile.utf8(text)) }

        // Sealing: the next counter is on disk before the frame exists.
        let frame = try session.seal(Mobile.utf8("{}"))
        #expect(frame.contains(#""q":0"#))
        #expect(store.loadAll().records.first?.next == 1)
    }

    // MARK: Messages

    @Test func validMessages() throws {
        let cases = try messages("valid")
        #expect(cases.count == 132)
        for item in cases {
            let fields = try #require(item.object)
            let bytes = try JSONSerialization.data(withJSONObject: foundation(item))
            guard case .known(let message) = try Mobile.parseMessage(Array(bytes)) else {
                Issue.record("\(fields["t"]?.string ?? "") read as unknown")
                continue
            }
            #expect(message.t.rawValue == fields["t"]?.string)
            #expect(message.id == fields["id"]?.string)
            #expect(message.b == fields["b"]?.object)
            let command = try Mobile.hubCommand(message)
            if case .notForHub = command {
                #expect(!phoneSends(message.t), "\(message.t)")
            } else {
                #expect(phoneSends(message.t), "\(message.t)")
            }
        }
    }

    /// What the phone sends the hub (README «Messages», the table).
    private func phoneSends(_ t: Mobile.MessageType) -> Bool {
        ![.pairAccept, .pairReject, .state, .patch, .reply, .economics, .journal, .companionAnswer, .companionAudio, .push].contains(t)
    }

    @Test func invalidMessages() throws {
        let cases = try messages("invalid")
        #expect(cases.count == 81)
        var checkedBodies = 0
        for item in cases {
            let fields = try #require(item.object)
            let why = fields["why"]?.string ?? ""
            let bytes = Array(try JSONSerialization.data(withJSONObject: foundation(fields["message"] ?? .null)))
            if fields["envelope"]?.bool == true {
                #expect(refusal { _ = try Mobile.parseMessage(bytes) }?.rawValue == fields["code"]?.string, "\(why)")
                continue
            }
            guard case .known(let message) = try Mobile.parseMessage(bytes) else {
                Issue.record("\(why): envelope refused")
                continue
            }
            // Bodies of what only the hub sends are the phone's to check; the hub checks what it receives.
            guard phoneSends(message.t) else { continue }
            checkedBodies += 1
            #expect(refusal { _ = try Mobile.hubCommand(message) }?.rawValue == fields["code"]?.string, "\(why)")
        }
        #expect(checkedBodies == 58)
    }

    @Test func unknownTypeIsAnsweredUnknown() throws {
        let unknown = at("messages", "unknown")
        let bytes = Array(try JSONSerialization.data(withJSONObject: foundation(unknown)))
        let id = unknown.object?["id"]?.string ?? ""
        #expect(try Mobile.parseMessage(bytes) == .unknown(t: "future.thing", id: id))
        let reply = Mobile.unknownReply(to: id, id: "99999999999999999999999999999999", at: 1_764_420_001)
        #expect(String(decoding: reply, as: UTF8.self) == """
            {"v":1,"t":"reply","id":"99999999999999999999999999999999","re":"\(id)","at":1764420001,\
            "b":{"ok":false,"error":{"code":"unknown"}}}
            """)
        guard case .known(let parsed) = try Mobile.parseMessage(reply) else {
            Issue.record("reply not read back")
            return
        }
        #expect(parsed.t == .reply && parsed.re == id)
    }

    @Test func commandTime() throws {
        let cases = try #require(at("command_time").array)
        #expect(cases.count == 8)
        for item in cases {
            let fields = try #require(item.object)
            let type = try #require(Mobile.MessageType(rawValue: fields["t"]?.string ?? ""))
            let message = Mobile.Message(t: type, id: String(repeating: "0", count: 32), re: nil,
                                         at: fields["at"]?.safeInteger ?? 0, b: [:])
            let ok = refusal { try Mobile.checkCommandTime(message, now: fields["now"]?.safeInteger ?? 0) } == nil
            #expect(ok == fields["ok"]?.bool, "\(type) at \(message.at)")
        }
    }

    @Test func sealsTheBytesAsGiven() throws {
        // Spacing and key order a JSON encoder would change: the frame opens to exactly these bytes.
        let text = #"{ "v":1, "b":{}, "t":"sync", "id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "re":null, "at":5 }"#
        let frame = try Mobile.sealFrame(keys: try phoneKeys(), counter: 3, message: Mobile.utf8(text))
        let opened = try Mobile.openFrame(keys: try hubKeys(), frame: frame)
        #expect(opened == Mobile.utf8(text))
    }

    private func foundation(_ value: JSON) -> Any {
        switch value {
        case .null: NSNull()
        case .bool(let flag): flag
        case .number(let number): number.rounded() == number && abs(number) < 1e15 ? Int64(number) as Any : number
        case .string(let text): text
        case .array(let items): items.map(foundation)
        case .object(let fields): fields.mapValues(foundation)
        }
    }
}
