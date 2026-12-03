import CryptoKit
import Foundation

// The account on the relay (protocol README «Accounts», docs/specs/SPEC-accounts.md): a directory of the person's
// devices and a way to knock. It never holds keys or content; the pairing that follows a knock is the ordinary one,
// with the six digits and the press on the hub. This file is the wire: what is sent and how answers are read.

extension Mobile {
    enum SignInProvider: String, Sendable, Equatable {
        case apple, google, email
    }

    struct AccountDevice: Identifiable, Sendable, Equatable {
        /// The relay device id.
        let id: String
        let platform: String
        let name: String
        let added: Date
        let seen: Date
        let isSelf: Bool

        var isComputer: Bool { Platform(rawValue: platform)?.isComputer == true }
    }

    struct AccountSignIn: Sendable, Equatable {
        /// «apple», «google», «email»; kept as text, so a way added later still lists.
        let provider: String
        let email: String?
    }

    struct AccountView: Sendable, Equatable {
        var signIns: [AccountSignIn]
        var devices: [AccountDevice]
    }

    /// Another device of the account asking this one for a pairing code.
    struct Knock: Sendable, Equatable {
        let id: String
        let from: String
        let name: String
        let platform: String
        /// The knocker's fresh X25519 public key: the code is sealed to it.
        let key: [UInt8]
        /// When the relay took the knock, in milliseconds: the newest is the one the person is waiting on.
        var at: Int64 = 0
    }

    /// The knock to answer now: the newest not answered yet. The hub has one open code, so an older knock left
    /// behind (the person gave up on it, or pressed twice) must not take the code from the one they wait on.
    static func nextKnock(_ waiting: [Knock], answered: Set<String>) -> Knock? {
        waiting.filter { !answered.contains($0.id) }.max { $0.at < $1.at }
    }

    /// The nonce asked of Apple or Google: the identity token then names the device it was made for, so a token taken
    /// from one device signs in no other. Lower-case hex of SHA-256.
    static func signInNonce(device: String) -> String {
        hex(Array(SHA256.hash(data: Data(utf8("aihubbar:signin:" + device)))))
    }

    static func isAccountID(_ text: String) -> Bool {
        (22...64).contains(text.utf8.count) && text.utf8.allSatisfy(isIDByte)
    }

    static func isKnockID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    private static func isIDByte(_ c: UInt8) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 95
    }

    /// A device's name as the relay keeps it: one line, at most 128 UTF-8 bytes.
    static func accountName(_ text: String) -> String {
        var name = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while name.utf8.count > 128 { name.removeLast() }
        return name.isEmpty ? "Mac" : name
    }

    /// `{"account", "email"}` after a sign-in.
    static func parseSignIn(_ body: [UInt8]) -> (account: String, email: String?)? {
        guard let object = (try? parseJSON(body))?.object, let account = object["account"]?.string, isAccountID(account)
        else { return nil }
        return (account, object["email"]?.string.flatMap { $0.utf8.count <= 320 ? $0 : nil })
    }

    /// `GET /v1/accounts/<account>`. Anything out of shape is left out rather than shown.
    static func parseAccount(_ body: [UInt8]) -> AccountView? {
        guard let object = (try? parseJSON(body))?.object, let devices = object["devices"]?.array else { return nil }
        let signIns = (object["sign_ins"]?.array ?? []).prefix(16).compactMap { item -> AccountSignIn? in
            guard let provider = item.object?["provider"]?.string, provider.utf8.count <= 32 else { return nil }
            return AccountSignIn(provider: provider, email: item.object?["email"]?.string)
        }
        let list = devices.prefix(64).compactMap { item -> AccountDevice? in
            guard let fields = item.object, let id = fields["device"]?.string, isLowerHex(id, count: 16),
                  let name = fields["name"]?.string, name.utf8.count <= 128 else { return nil }
            func date(_ key: String) -> Date {
                Date(timeIntervalSince1970: TimeInterval(fields[key]?.safeInteger ?? 0) / 1000)
            }
            return AccountDevice(
                id: id, platform: fields["platform"]?.string ?? "", name: name, added: date("added"), seen: date("seen"),
                isSelf: fields["self"]?.bool == true)
        }
        return AccountView(signIns: Array(signIns), devices: list)
    }

    /// `GET …/knocks` → `{"knocks": […]}`.
    static func parseKnocks(_ body: [UInt8]) -> [Knock] {
        let list = (try? parseJSON(body))?.object?["knocks"]?.array ?? []
        return list.prefix(8).compactMap { item in
            guard let fields = item.object, let id = fields["id"]?.string, isKnockID(id),
                  let from = fields["from"]?.string, isLowerHex(from, count: 16),
                  let key = fields["key"]?.string.flatMap(Libsodium.fromBase64URL), key.count == Libsodium.keyBytes,
                  !Libsodium.isZero(key) else { return nil }
            let name = fields["name"]?.string ?? ""
            return Knock(id: id, from: from, name: name.utf8.count <= 128 ? name : "",
                         platform: fields["platform"]?.string ?? "", key: key,
                         at: Int64(fields["at"]?.safeInteger ?? 0))
        }
    }

    /// The pairing code for the knocker alone: `crypto_box_seal` of the code's URL, base64url.
    static func sealKnockAnswer(url: String, key: [UInt8]) -> String? {
        Libsodium.seal(utf8(url), publicKey: key).map(Libsodium.base64URL)
    }

    /// What the knocked computer left: its pairing code, or nil when it isn't one for this key.
    static func openKnockAnswer(sealed: String, publicKey: [UInt8], secretKey: [UInt8]) -> String? {
        guard sealed.utf8.count <= 2048, let bytes = Libsodium.fromBase64URL(sealed),
              let opened = Libsodium.sealOpen(bytes, publicKey: publicKey, secretKey: secretKey),
              let url = String(bytes: opened, encoding: .utf8), (try? parsePairingURL(url)) != nil else { return nil }
        return url
    }

    /// The account's notice on its socket: `{"account": "knock" | "answer" | "devices", "id"?}`. Unsigned: a hint to
    /// ask again, nothing more.
    static func accountNotice(_ text: [UInt8]) -> String? {
        guard text.count <= 256, let object = (try? parseJSON(text))?.object else { return nil }
        return object["account"]?.string
    }
}

extension Mobile.RelayHTTP {
    enum SignInResult: Sendable, Equatable {
        case signedIn(account: String, email: String?)
        /// 401: the provider's token was not accepted (or is for another device).
        case refused
        /// 503: this way of signing in is switched off on the relay.
        case off
        /// 429: the account has 32 devices.
        case full
        /// 401 for the device itself is told apart by the caller: it registers again and retries once.
        case unreachable
    }

    /// `POST /v1/account/apple|google {token, name}`.
    func signIn(_ auth: Mobile.RelayAuth, provider: Mobile.SignInProvider, token: String, name: String) async
        -> (status: Int, result: SignInResult) {
        let body = Mobile.JSONOut.object([("token", .string(token)), ("name", .string(name))])
        guard let answer = await call(request(auth.url, "/v1/account/\(provider.rawValue)", method: "POST", auth: auth, body: body))
        else { return (0, .unreachable) }
        switch answer.status {
        case 200:
            guard let made = Mobile.parseSignIn(Array(answer.body)) else { return (200, .unreachable) }
            return (200, .signedIn(account: made.account, email: made.email))
        case 401: return (401, .refused)
        case 429: return (429, .full)
        case 503: return (503, .off)
        default: return (answer.status, .unreachable)
        }
    }

    /// `GET /v1/accounts/<account>`: the status (404 when this device is not in the account any more) and the view.
    func account(_ auth: Mobile.RelayAuth, account: String) async -> (status: Int, view: Mobile.AccountView?) {
        guard let answer = await call(request(auth.url, "/v1/accounts/\(account)", auth: auth)) else { return (0, nil) }
        return (answer.status, answer.status == 200 ? Mobile.parseAccount(Array(answer.body)) : nil)
    }

    /// `DELETE …/devices/<device>`: this device signs out, or removes another.
    func removeAccountDevice(_ auth: Mobile.RelayAuth, account: String, device: String) async -> Int {
        await call(request(auth.url, "/v1/accounts/\(account)/devices/\(device)", method: "DELETE", auth: auth))?.status ?? 0
    }

    /// `DELETE /v1/accounts/<account>`: the account with its devices, sign-ins and knocks.
    func deleteAccount(_ auth: Mobile.RelayAuth, account: String) async -> Int {
        await call(request(auth.url, "/v1/accounts/\(account)", method: "DELETE", auth: auth))?.status ?? 0
    }

    /// `PUT …/devices/me {name}`.
    func renameAccountDevice(_ auth: Mobile.RelayAuth, account: String, name: String) async -> Int {
        let body = Mobile.JSONOut.object([("name", .string(name))])
        return await call(request(auth.url, "/v1/accounts/\(account)/devices/me", method: "PUT", auth: auth, body: body))?
            .status ?? 0
    }

    /// `POST …/knocks {to, key}` → 201 `{id}`.
    func knock(_ auth: Mobile.RelayAuth, account: String, to device: String, key: [UInt8]) async -> (status: Int, id: String?) {
        let body = Mobile.JSONOut.object([("to", .string(device)), ("key", .string(Libsodium.base64URL(key)))])
        guard let answer = await call(request(auth.url, "/v1/accounts/\(account)/knocks", method: "POST", auth: auth, body: body))
        else { return (0, nil) }
        let id = (try? Mobile.parseJSON(Array(answer.body)))?.object?["id"]?.string
        return (answer.status, answer.status == 201 ? id.flatMap { Mobile.isKnockID($0) ? $0 : nil } : nil)
    }

    /// `GET …/knocks`: the knocks waiting for this device.
    func knocks(_ auth: Mobile.RelayAuth, account: String) async -> (status: Int, knocks: [Mobile.Knock]) {
        guard let answer = await call(request(auth.url, "/v1/accounts/\(account)/knocks", auth: auth)) else { return (0, []) }
        return (answer.status, answer.status == 200 ? Mobile.parseKnocks(Array(answer.body)) : [])
    }

    /// `PUT …/knocks/<id> {sealed}`: 204, once.
    func answerKnock(_ auth: Mobile.RelayAuth, account: String, id: String, sealed: String) async -> Int {
        let body = Mobile.JSONOut.object([("sealed", .string(sealed))])
        return await call(request(auth.url, "/v1/accounts/\(account)/knocks/\(id)", method: "PUT", auth: auth, body: body))?
            .status ?? 0
    }

    /// `GET …/knocks/<id>`: 200 `{sealed}` once, 204 while there is none, 404 after.
    func knockAnswer(_ auth: Mobile.RelayAuth, account: String, id: String) async -> (status: Int, sealed: String?) {
        guard let answer = await call(request(auth.url, "/v1/accounts/\(account)/knocks/\(id)", auth: auth)) else { return (0, nil) }
        let sealed = answer.status == 200 ? (try? Mobile.parseJSON(Array(answer.body)))?.object?["sealed"]?.string : nil
        return (answer.status, sealed)
    }

    /// The account's socket: notices only (`Mobile.accountNotice`), auth as for a pairing's.
    func accountSocket(_ auth: Mobile.RelayAuth, account: String) -> URLSessionWebSocketTask? {
        let base = auth.url.hasPrefix("https://") ? "wss://" + auth.url.dropFirst(8) : "ws://" + auth.url.dropFirst(7)
        guard let url = URL(string: "\(base)/v1/accounts/\(account)/socket") else { return nil }
        let task = session.webSocketTask(with: url, protocols: ["aihb.v1", "aihb.auth.\(auth.device).\(auth.token)"])
        task.maximumMessageSize = 4096
        return task
    }
}
