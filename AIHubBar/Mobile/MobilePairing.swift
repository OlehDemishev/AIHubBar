import Foundation

// Pairing (protocol README «Pairing»): the QR code, the values both sides derive from it, opening `pair.request`, the
// one-request-per-code rule and the session keys.

extension Mobile {
    static let secretBytes = 32
    /// A pairing code is valid this long after the hub shows it.
    static let codeLifetime: Int64 = 300
    /// `{rv, sealed}`: the sealed `pair.request` at most this many bytes.
    static let maxSealedRequest = 4096

    struct KeyPair: Sendable {
        let publicKey: [UInt8]
        let secretKey: [UInt8]

        /// The hub's long-term key (README «Keys»); the phone makes a fresh one for every pairing.
        static func generate() -> KeyPair {
            let pair = Libsodium.kxKeyPair()
            return KeyPair(publicKey: pair.publicKey, secretKey: pair.secretKey)
        }

        static func fromSeed(_ seed: [UInt8]) -> KeyPair? {
            Libsodium.kxKeyPair(seed: seed).map { KeyPair(publicKey: $0.publicKey, secretKey: $0.secretKey) }
        }
    }

    /// What the QR code says.
    struct PairingCode: Sendable, Equatable {
        /// The hub's device id on the relay, 16 lowercase hex.
        var hub: String
        var hubKey: [UInt8]
        var secret: [UInt8]
        /// Seconds since 1970.
        var expires: Int64
        var name: String
        /// The relay's `https://` base URL.
        var relay: String
        /// `host:port`, IPv6 in brackets; at most 4, may be empty.
        var lan: [String]
    }

    // MARK: The QR code

    static let pairingURLPrefix = "aihubbar://pair?"

    /// RFC 3986 percent-encoding: every UTF-8 byte but `A–Z a–z 0–9 - . _ ~` as `%XX`, upper-case hex.
    static func percentEncode(_ text: String) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out = [UInt8]()
        for byte in text.utf8 {
            if isAlphanumeric(byte) || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E {
                out.append(byte)
            } else {
                out += [0x25, digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func pairingURL(_ code: PairingCode) throws(Refusal) -> String {
        try check(code)
        let parts = [
            "v=1", "h=\(code.hub)", "k=\(Libsodium.base64URL(code.hubKey))", "s=\(Libsodium.base64URL(code.secret))",
            "e=\(code.expires)", "n=\(percentEncode(code.name))", "r=\(percentEncode(code.relay))",
        ] + code.lan.map { "l=\(percentEncode($0))" }
        return pairingURLPrefix + parts.joined(separator: "&")
    }

    /// Reads a pairing code (the phone's side; the hub uses it to check what it shows). Does not look at the expiry.
    static func parsePairingURL(_ url: String) throws(Refusal) -> PairingCode {
        guard url.hasPrefix(pairingURLPrefix) else { throw .shape }
        var params: [String: [String]] = [:]
        for part in url.dropFirst(pairingURLPrefix.count).split(separator: "&", omittingEmptySubsequences: false) {
            guard let equals = part.firstIndex(of: "="), equals > part.startIndex else { throw .shape }
            guard let value = String(part[part.index(after: equals)...]).removingPercentEncoding else { throw .shape }
            params[String(part[..<equals]), default: []].append(value)
        }
        func one(_ key: String) throws(Refusal) -> String {
            guard let values = params[key], values.count == 1 else { throw .shape }
            return values[0]
        }
        guard try one("v") == "1" else { throw .version }
        let expires = try one("e")
        guard isSeconds(expires), let seconds = Int64(expires) else { throw .shape }
        guard let hubKey = Libsodium.fromBase64URL(try one("k")),
              let secret = Libsodium.fromBase64URL(try one("s")) else { throw .shape }
        let code = PairingCode(
            hub: try one("h"), hubKey: hubKey, secret: secret, expires: seconds, name: try one("n"),
            relay: try one("r"), lan: params["l"] ?? [])
        try check(code)
        return code
    }

    /// `e`: digits only, no leading zero (`[1-9][0-9]{0,15}`).
    private static func isSeconds(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (1...16).contains(bytes.count) && bytes.allSatisfy(isDigit) && bytes[0] != 0x30
    }

    private static func check(_ code: PairingCode) throws(Refusal) {
        guard isLowerHex(code.hub, count: 16),
              code.hubKey.count == Libsodium.keyBytes,
              code.secret.count == secretBytes,
              code.expires > 0, code.expires <= maxSafeInteger,
              textFits(code.name),
              isRelayURL(code.relay),
              code.lan.count <= 4, code.lan.allSatisfy(isLANAddress) else { throw .shape }
    }

    /// `^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$`; in a Debug build also a relay run on this Mac
    /// (`wrangler dev`): `http://localhost:<port>` or `http://127.0.0.1:<port>` (README «The QR code»). Never plain http
    /// to anything else, and never in a release.
    static func isRelayURL(_ text: String) -> Bool {
        text.wholeMatch(of: #/https://[A-Za-z0-9.\-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/\-]*)?/#) != nil
            || (allowsLocalRelay && isLocalRelayURL(text))
    }

    /// `http://localhost` / `http://127.0.0.1` with an optional port.
    static func isLocalRelayURL(_ text: String) -> Bool {
        text.wholeMatch(of: #/http://(localhost|127\.0\.0\.1)(:[0-9]{1,5})?/#) != nil
    }

    /// Development only: a Debug build may use a relay on this Mac.
    static var allowsLocalRelay: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// `host:port`, IPv6 in brackets.
    static func isLANAddress(_ text: String) -> Bool {
        text.wholeMatch(of: #/(\[[0-9A-Fa-f:.]{2,45}\]|[A-Za-z0-9.\-]{1,253}):[0-9]{1,5}/#) != nil
    }

    // MARK: Derived values

    private static func h(_ length: Int, _ parts: [UInt8]...) -> [UInt8] {
        Libsodium.hash(length, parts.flatMap { $0 })
    }

    /// Where the phone drops `pair.request` on the relay.
    static func rendezvous(secret: [UInt8]) -> String {
        hex(h(16, utf8("aihb-rv"), secret))
    }

    static func proof(secret: [UInt8], phoneKey: [UInt8]) -> [UInt8] {
        Libsodium.hash(32, phoneKey, key: secret)
    }

    /// The six digits both screens show.
    static func sas(hubKey: [UInt8], phoneKey: [UInt8], secret: [UInt8]) -> String {
        let digest = h(32, utf8("aihb-sas"), hubKey, phoneKey, secret)
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let digits = String(value % 1_000_000)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    static func pairingID(hubKey: [UInt8], phoneKey: [UInt8], secret: [UInt8]) -> String {
        hex(h(16, utf8("aihb-pair"), hubKey, phoneKey, secret))
    }

    /// The pairing's address on the relay (README «Relay»): it needs the code's secret, so only the hub and the phone
    /// know it, unlike the pairing id every frame shows.
    static func relayID(hubKey: [UInt8], phoneKey: [UInt8], secret: [UInt8]) -> String {
        hex(h(16, utf8("aihb-relay"), secret, hubKey, phoneKey))
    }

    /// What `pair.accept` names to say which request it answers.
    static func requestHash(sealed: [UInt8]) -> String {
        hex(h(16, utf8("aihb-req"), sealed))
    }

    // MARK: pair.request

    enum Platform: String, Sendable {
        case ios, android
        /// A computer running AI Hub Bar playing the phone's side: a controller (README «Computers as controllers»).
        case macos, windows, linux

        var isComputer: Bool {
            switch self {
            case .macos, .windows, .linux: true
            case .ios, .android: false
            }
        }
    }

    /// The random UUID AI Hub Bar keeps per computer, as `hello.computer` and the helper report it.
    static func isComputerID(_ text: String) -> Bool {
        text.wholeMatch(of: /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/) != nil
    }

    /// Computer ids are compared ignoring case (README «Computers as controllers»).
    static func sameComputer(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.lowercased() == b.lowercased()
    }

    /// An opened, checked `pair.request`.
    struct PairRequest: Sendable, Equatable {
        let phoneKey: [UInt8]
        let device: String
        let name: String
        let platform: Platform
        let model: String
        let app: String
        let at: Int64
        /// `hex(H16("aihb-req" ‖ sealed))`, which `pair.accept` names.
        let hash: String
        /// A computer only (and always): its computer id.
        var computer: String? = nil
        /// A computer only: it will offer the reverse pairing after `pair.accept` (README «Both ways in one step»).
        var reverse: Bool? = nil
    }

    /// Opens and checks a request for one of the hub's open codes (`now` in seconds): `expired`, `shape`, `size`,
    /// `open`, `version`, `proof`, `key`. A second valid request for the same code is `OpenCode`'s `conflict`.
    static func openPairRequest(sealed: String, hub: KeyPair, secret: [UInt8], expires: Int64, now: Int64)
        throws(Refusal) -> PairRequest {
        guard now <= expires else { throw .expired }
        guard let bytes = Libsodium.fromBase64URL(sealed) else { throw .shape }
        guard bytes.count <= maxSealedRequest else { throw .size }
        guard let opened = Libsodium.sealOpen(bytes, publicKey: hub.publicKey, secretKey: hub.secretKey) else {
            throw .open
        }
        guard let request = try parseJSON(opened).object else { throw .shape }
        guard request["v"]?.safeInteger == 1 else { throw .version }
        guard request["t"]?.string == "pair.request" else { throw .shape }
        guard let device = request["device"]?.string, isLowerHex(device, count: 16),
              let platform = request["platform"]?.string.flatMap(Platform.init(rawValue:)),
              let name = request["name"]?.string, textFits(name),
              let model = request["model"]?.string, textFits(model),
              let app = request["app"]?.string, textFits(app),
              let at = request["at"]?.safeInteger,
              let phoneKey = request["phone_key"]?.string.flatMap(Libsodium.fromBase64URL),
              phoneKey.count == Libsodium.keyBytes,
              let given = request["proof"]?.string.flatMap(Libsodium.fromBase64URL) else { throw .shape }
        // A computer names itself; a phone has no computer id and offers no reverse pairing.
        let computer = request["computer"]
        if platform.isComputer {
            guard let id = computer?.string, isComputerID(id) else { throw .shape }
        } else if computer != nil {
            throw .shape
        }
        let reverse = request["reverse"]
        if let reverse, reverse.bool == nil || !platform.isComputer { throw .shape }
        guard Libsodium.equal(given, proof(secret: secret, phoneKey: phoneKey)) else { throw .proof }
        _ = try hubSessionKeys(hub: hub, phoneKey: phoneKey, secret: secret) // a low-order key now, not after the press
        return PairRequest(
            phoneKey: phoneKey, device: device, name: name, platform: platform, model: model, app: app, at: at,
            hash: requestHash(sealed: bytes), computer: computer?.string, reverse: reverse?.bool)
    }

    /// Why a code needs no press, and the one computer it is for (README «Without the six digits»): `ssh` — fetched by
    /// AI Hub Bar's restricted SSH key through the gate (the device unknown then); `offer` — sent sealed inside an
    /// already confirmed pairing as `link.offer`, for that pairing's hub (its computer id and device id from that
    /// pairing's `pair.accept`).
    struct Approval: Sendable, Equatable {
        enum Why: String, Sendable { case ssh, offer }
        let why: Why
        let computer: String
        var device: String? = nil
        /// `ssh`: the name the helper passed and the SSH client's address, kept with the pairing and in «Журнал».
        var name: String? = nil
        var from: String? = nil

        /// Whether a request is the one computer (and device, when named) this code was made for.
        func admits(_ request: PairRequest) -> Bool {
            request.platform.isComputer && Mobile.sameComputer(request.computer, computer)
                && (device == nil || request.device == device)
        }
    }

    /// A pairing code the hub shows, until the person presses «Привязать» (README «The six digits»): the first valid
    /// request uses it up, the same request again (a resend) is the same request, and a different valid one is
    /// `conflict`, after which the code is dead for both. An approved code takes only a request of the computer it was
    /// made for, with no press (else `proof`, and the code is dead).
    struct OpenCode: Sendable {
        let hub: KeyPair
        let secret: [UInt8]
        let expires: Int64
        /// A code the person consented to beforehand, for one computer only (README «Without the six digits»).
        let approved: Approval?
        private(set) var first: PairRequest?
        private(set) var dead = false

        init(hub: KeyPair, secret: [UInt8], expires: Int64, approved: Approval? = nil) {
            self.hub = hub
            self.secret = secret
            self.expires = expires
            self.approved = approved
        }

        /// Whether the hub shows the six digits and waits for «Привязать»: always, except on an approved code.
        var needsPress: Bool { approved == nil }

        /// A new code with a fresh secret, valid for `codeLifetime` from `now`, and what its QR code says.
        static func make(hubID: String, hub: KeyPair, name: String, relay: String, lan: [String], now: Int64,
                         approved: Approval? = nil) throws(Refusal) -> (code: OpenCode, url: String) {
            let open = OpenCode(hub: hub, secret: Libsodium.random(Mobile.secretBytes), expires: now + codeLifetime,
                                approved: approved)
            let url = try Mobile.pairingURL(PairingCode(
                hub: hubID, hubKey: hub.publicKey, secret: open.secret, expires: open.expires, name: name,
                relay: relay, lan: lan))
            return (open, url)
        }

        mutating func offer(_ sealed: String, now: Int64) throws(Refusal) -> PairRequest {
            guard !dead else { throw .conflict }
            let request = try Mobile.openPairRequest(
                sealed: sealed, hub: hub, secret: secret, expires: expires, now: now)
            if let approved, !approved.admits(request) {
                dead = true
                throw .proof
            }
            if let first, first.hash != request.hash {
                dead = true
                throw .conflict
            }
            first = request
            return request
        }

        /// After the press: the six digits shown, then the pairing's keys. `s` is not needed after this.
        func sas(for request: PairRequest) -> String {
            Mobile.sas(hubKey: hub.publicKey, phoneKey: request.phoneKey, secret: secret)
        }

        func sessionKeys(for request: PairRequest) throws(Refusal) -> SessionKeys {
            try Mobile.hubSessionKeys(hub: hub, phoneKey: request.phoneKey, secret: secret)
        }

        func relayID(for request: PairRequest) -> String {
            Mobile.relayID(hubKey: hub.publicKey, phoneKey: request.phoneKey, secret: secret)
        }

        /// Where a phone off the LAN drops its request on the relay.
        var rendezvous: String {
            Mobile.rendezvous(secret: secret)
        }
    }

    /// The hub side of «both ways» (README «Both ways in one step»): a `link.offer` code must be the offering
    /// controller's own hub — the same device id (`h`) as its `pair.request`'s `device` (else `proof`) — and still
    /// valid at `now` (else `expired`).
    static func checkOfferedCode(_ url: String, controllerDevice: String, now: Int64) throws(Refusal) -> PairingCode {
        let code = try parsePairingURL(url)
        guard code.hub == controllerDevice else { throw .proof }
        guard now <= code.expires else { throw .expired }
        return code
    }

    // MARK: Session keys

    /// Frames' direction: 0 hub → phone, 1 phone → hub.
    enum Direction: UInt8, Sendable, Codable {
        case hubToPhone = 0
        case phoneToHub = 1
    }

    struct SessionKeys: Sendable, Equatable {
        /// 32 lowercase hex.
        let pairing: String
        /// Seals what this side sends.
        let tx: [UInt8]
        /// Opens what the other side sends.
        let rx: [UInt8]
        /// The direction this side sends in.
        let sends: Direction
    }

    private static func mix(_ kxKey: [UInt8], secret: [UInt8]) -> [UInt8] {
        Libsodium.hash(32, utf8("aihb-key") + secret, key: kxKey)
    }

    /// The hub is the `crypto_kx` server. Every X25519 result is checked (README «Keys»): `key` when it is all zero.
    static func hubSessionKeys(hub: KeyPair, phoneKey: [UInt8], secret: [UInt8]) throws(Refusal) -> SessionKeys {
        guard Libsodium.scalarMult(secretKey: hub.secretKey, publicKey: phoneKey) != nil,
              let keys = Libsodium.kxSessionKeys(
                  server: true, publicKey: hub.publicKey, secretKey: hub.secretKey, other: phoneKey),
              !Libsodium.isZero(keys.rx), !Libsodium.isZero(keys.tx) else { throw .key }
        return SessionKeys(
            pairing: pairingID(hubKey: hub.publicKey, phoneKey: phoneKey, secret: secret),
            tx: mix(keys.tx, secret: secret), rx: mix(keys.rx, secret: secret), sends: .hubToPhone)
    }

    /// The phone's side (the `crypto_kx` client): for the vectors and tests.
    static func phoneSessionKeys(phone: KeyPair, hubKey: [UInt8], secret: [UInt8]) throws(Refusal) -> SessionKeys {
        guard Libsodium.scalarMult(secretKey: phone.secretKey, publicKey: hubKey) != nil,
              let keys = Libsodium.kxSessionKeys(
                  server: false, publicKey: phone.publicKey, secretKey: phone.secretKey, other: hubKey),
              !Libsodium.isZero(keys.rx), !Libsodium.isZero(keys.tx) else { throw .key }
        return SessionKeys(
            pairing: pairingID(hubKey: hubKey, phoneKey: phone.publicKey, secret: secret),
            tx: mix(keys.tx, secret: secret), rx: mix(keys.rx, secret: secret), sends: .phoneToHub)
    }
}
