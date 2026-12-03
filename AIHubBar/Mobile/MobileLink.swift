import Foundation

// This computer playing the phone's side of a pairing with another computer's hub — a controller (protocol README
// «Computers as controllers», SPEC-computers-relay.md): its `pair.request`, the check of `pair.accept`, and what it
// keeps of each link.

extension Mobile {
    /// What this computer says of itself in a `pair.request` and a `hello` as a controller.
    struct ControllerInfo: Sendable, Equatable {
        /// Its one relay device id (the hub's `h` in its own codes).
        var device: String
        var name: String
        var app: String
        /// The computer id (`HubIdentity.computer`).
        var computer: String
        var platform: Platform = .macos
        var model: String = "Mac"
    }

    /// A controller's request for one code, before it is sent.
    struct OutgoingRequest: Sendable {
        /// `{"rv", "sealed"}`, the first text message on the hub's LAN socket.
        let text: String
        let rendezvous: String
        /// base64url of the sealed bytes, for the relay's mailbox.
        let sealed: String
        /// What `pair.accept` must name.
        let hash: String
        /// This side's keys: it sends in direction 1.
        let keys: SessionKeys
        let relayID: String
        /// The six digits the person compares with the hub's.
        let digits: String
    }

    /// Seals this computer's `pair.request` for a code with a fresh key pair (README «Keys»: never reused).
    static func controllerRequest(
        code: PairingCode, me: ControllerInfo, reverse: Bool?, at: Int64, phone: KeyPair = .generate()
    ) throws(Refusal) -> OutgoingRequest {
        var fields: [(String, JSONOut)] = [
            ("v", .integer(1)), ("t", .string("pair.request")), ("phone_key", .string(Libsodium.base64URL(phone.publicKey))),
            ("device", .string(me.device)), ("name", .string(cutToBytes(me.name))), ("platform", .string(me.platform.rawValue)),
            ("model", .string(cutToBytes(me.model))), ("app", .string(cutToBytes(me.app))),
            ("proof", .string(Libsodium.base64URL(proof(secret: code.secret, phoneKey: phone.publicKey)))),
            ("at", .integer(at)), ("computer", .string(me.computer)),
        ]
        if let reverse { fields.append(("reverse", .bool(reverse))) }
        guard let sealed = Libsodium.seal(JSONOut.object(fields).bytes, publicKey: code.hubKey),
              sealed.count <= maxSealedRequest else { throw .size }
        let keys = try phoneSessionKeys(phone: phone, hubKey: code.hubKey, secret: code.secret)
        let rv = rendezvous(secret: code.secret)
        let text = JSONOut.object([("rv", .string(rv)), ("sealed", .string(Libsodium.base64URL(sealed)))]).text
        return OutgoingRequest(
            text: text, rendezvous: rv, sealed: Libsodium.base64URL(sealed), hash: requestHash(sealed: sealed),
            keys: keys, relayID: relayID(hubKey: code.hubKey, phoneKey: phone.publicKey, secret: code.secret),
            digits: sas(hubKey: code.hubKey, phoneKey: phone.publicKey, secret: code.secret))
    }

    /// At most `bytes` UTF-8 bytes, whole characters, not empty, no control characters (README «Text lengths»).
    static func cutToBytes(_ text: String, _ bytes: Int = 128) -> String {
        var out = ""
        for character in text.trimmingCharacters(in: .whitespaces) where !character.unicodeScalars.contains(where: {
            $0.value < 0x20 || $0.value == 0x7F
        }) {
            guard out.utf8.count + String(character).utf8.count <= bytes else { break }
            out.append(character)
        }
        return out.isEmpty ? "?" : out
    }

    /// What `pair.accept` tells the controller.
    struct PairAccept: Sendable, Equatable {
        let hub: String
        let hubName: String
        let computer: String
        let relay: String
        let reverse: Bool?
    }

    /// `pair.accept` for this controller's own request (`proof` when it names another), or `pair.reject`'s reason.
    enum PairAnswer: Sendable, Equatable {
        case accepted(PairAccept)
        case rejected(String)
    }

    static func pairAnswer(_ message: Message, requestHash: String) throws(Refusal) -> PairAnswer? {
        switch message.t {
        case .pairReject:
            return .rejected(message.b["reason"]?.string ?? "")
        case .pairAccept:
            let b = message.b
            guard let hub = b["hub"]?.string, isLowerHex(hub, count: 16),
                  let name = b["hub_name"]?.string, textFits(name),
                  let computer = b["computer"]?.string, isComputerID(computer),
                  let relay = b["relay"]?.string, relay.count <= 200,
                  let request = b["request"]?.string else { throw .shape }
            guard request == requestHash else { throw .proof }
            let reverse = b["reverse"]
            if let reverse, reverse.bool == nil { throw .shape }
            return .accepted(PairAccept(hub: hub, hubName: name, computer: computer, relay: relay, reverse: reverse?.bool))
        default:
            return nil
        }
    }

    // MARK: What a link keeps

    /// One link: this computer as the controller of another computer's hub.
    struct LinkRecord: FramedRecord, Equatable {
        struct Hub: Codable, Sendable, Equatable {
            var device: String
            var name: String
            var computer: String
        }

        var pairing: String
        /// Its address on the relay; only the two computers know it.
        var relayID: String
        var hub: Hub
        /// The hub's LAN addresses from its code, tried before the relay.
        var lan: [String]
        /// The relay's base URL the hub named in `pair.accept`.
        var relay: String
        var tx: String
        var rx: String
        var paired: Int64
        var next: Int64
        var window: ReplayWindow

        var keys: SessionKeys? {
            guard let tx = Libsodium.fromBase64URL(tx), let rx = Libsodium.fromBase64URL(rx),
                  tx.count == Libsodium.keyBytes, rx.count == Libsodium.keyBytes else { return nil }
            return SessionKeys(pairing: pairing, tx: tx, rx: rx, sends: .phoneToHub)
        }

        var isUsable: Bool { keys != nil && isLowerHex(relayID, count: 32) }
    }

    typealias LinkStore = RecordStore<LinkRecord>
    typealias LinkSession = FrameSession<LinkRecord>
}

extension Mobile.RecordStore where Record == Mobile.LinkRecord {
    /// Beside the hub's pairings, kept the same way: out of backups, off other Macs.
    static var standard: Mobile.LinkStore {
        Mobile.LinkStore(
            folder: Mobile.folder.appending(path: "Links", directoryHint: .isDirectory),
            machine: hardwareUUID ?? "unknown")
    }
}
