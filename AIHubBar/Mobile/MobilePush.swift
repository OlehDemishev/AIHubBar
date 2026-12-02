import Foundation

// Pushes (protocol README «Push»): when a phone is neither on the LAN nor on the relay, the hub seals a `push` message
// with its sending key and the relay hands the sealed part to Apple or Google under a neutral text. Nobody between the
// two sees what it says.

extension Mobile {
    /// A push message fits the two smallest buckets, so the sealed part stays well under Apple's and Google's 4 KiB.
    static let pushBuckets = [256, 1024]
    static let pushMaxMessageBytes = 1023

    /// `{p, n, c}`: what goes to the relay as `sealed`.
    struct SealedPush: Sendable, Equatable {
        let p: String
        let n: String
        let c: String

        var json: JSONOut {
            .object([("p", .string(p)), ("n", .string(n)), ("c", .string(c))])
        }
    }

    /// A pairing's `push.prefs` (SPEC-mobile «Phone → hub»: as the Telegram bot's events and quiet hours). A kind the
    /// phone did not name is pushed. Quiet hours (`from` up to `to`, the Mac's local hours, across midnight when `from`
    /// is later) hold back everything but `approval`: a request lives five minutes and waits for an answer, as Telegram's
    /// requests still come in its quiet hours. Held back means dropped, not sent in the morning.
    struct PushPrefs: Codable, Sendable, Equatable {
        var events: [String: Bool]
        var quiet: Quiet?

        func allows(_ kind: PushBody.Kind, at date: Date, calendar: Calendar = .current) -> Bool {
            guard events[kind.rawValue] ?? true else { return false }
            guard kind != .approval, let quiet else { return true }
            let hour = Int64(calendar.component(.hour, from: date))
            let inside = quiet.from <= quiet.to
                ? (quiet.from..<quiet.to).contains(hour)
                : hour >= quiet.from || hour < quiet.to
            return !inside
        }
    }

    /// The body of a `push` message (schema `body:push`).
    struct PushBody: Sendable, Equatable {
        enum Kind: String, Sendable, CaseIterable {
            case approval, waiting, run, limit, stuck
        }

        var kind: Kind
        var title: String
        var text: String
        /// The computer it is about (`computer.id` in the state).
        var computer: String
        /// A permission request's id: the notification gets «Разрешить / Отклонить». Random (a UUID), never reused.
        var request: String?
        var session: String?
        var run: String?

        /// What the push stands for, for `collapse`: a newer push about the same thing replaces the older one.
        var subject: String {
            request ?? run ?? session ?? computer
        }
    }

    /// `"aihb1-push" ‖ pairing id`: its own label, so a push can never be taken for a frame or a frame for a push.
    static func pushAdditionalData(pairing: String) -> [UInt8] {
        utf8("aihb1-push") + (unhex(pairing) ?? [])
    }

    /// The `push` message's bytes, `title` and `text` cut until it fits 1023 bytes. Nil when it can't be made valid.
    static func pushMessage(_ body: PushBody, id: String = newMessageID(), at: Int64) -> [UInt8]? {
        guard isID(body.computer), body.request.map(isRequestID) ?? true, body.session.map(isID) ?? true,
              body.run.map(isID) ?? true else { return nil }
        let title = oneLine(body.title, bytes: textMaxBytes)
        var text = String(oneLine(body.text, bytes: 800).prefix(200))
        guard textFits(title) else { return nil }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { text = "…" }
        while true {
            var fields: [(String, JSONOut)] = [
                ("kind", .string(body.kind.rawValue)), ("title", .string(title)), ("text", .string(text)),
                ("computer", .string(body.computer)),
            ]
            if let request = body.request { fields.append(("request", .string(request))) }
            if let session = body.session { fields.append(("session", .string(session))) }
            if let run = body.run { fields.append(("run", .string(run))) }
            let bytes = message(MessageType.push.rawValue, body: .object(fields), id: id, at: at)
            if bytes.count <= pushMaxMessageBytes { return bytes }
            guard text.count > 1 else { return nil }
            text = String(text.prefix(max(1, text.count - 20)))
        }
    }

    /// The hub seals one push message (its bytes as given) with its sending key. `nonce` only for the vectors.
    static func sealPush(keys: SessionKeys, message: [UInt8], nonce: [UInt8]? = nil) throws(Refusal) -> SealedPush {
        guard keys.sends == .hubToPhone else { throw .direction }
        guard message.count <= pushMaxMessageBytes else { throw .size }
        let n = nonce ?? Libsodium.random(Libsodium.nonceBytes)
        guard n.count == Libsodium.nonceBytes,
              let size = pushBuckets.first(where: { message.count < $0 }),
              let padded = Libsodium.pad(message, blockSize: size), padded.count == size else { throw .shape }
        let c = Libsodium.aeadEncrypt(padded, ad: pushAdditionalData(pairing: keys.pairing), nonce: n, key: keys.tx)
        return SealedPush(p: keys.pairing, n: Libsodium.base64URL(n), c: Libsodium.base64URL(c))
    }

    /// `collapse` (README «Push»): Apple and Google see it, so it is a keyed hash of what the push is about — opaque to
    /// them, the same for the same thing in this pairing — never a request id, a project or a name.
    static func pushCollapse(keys: SessionKeys, kind: PushBody.Kind, subject: String) -> String {
        // A key of its own, derived from hub_tx, so the sealing key itself never keys anything else.
        let key = Libsodium.hash(32, utf8("aihb-collapse-key"), key: keys.tx)
        return hex(Libsodium.hash(16, utf8(kind.rawValue) + [0] + utf8(subject), key: key))
    }

    /// `^[A-Za-z0-9-]{1,64}$` (schema `body:push`.request).
    static func isRequestID(_ text: String) -> Bool {
        ascii(text, 1...64) { isAlphanumeric($0) || $0 == 0x2D }
    }

    /// One line of at most `bytes` UTF-8 bytes, cut on a character boundary.
    static func oneLine(_ text: String, bytes: Int) -> String {
        var line = text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.map(String.init).joined()
        while line.utf8.count > bytes { line.removeLast() }
        return line.trimmingCharacters(in: .whitespaces)
    }
}

extension Mobile {
    /// A `stuck` push's key: the alert's moment is in it, so the next quiet stretch of the same session pushes again.
    static func stuckPushKey(session: String, at: Date) -> String {
        "stuck|\(session)|\(Int64(at.timeIntervalSince1970))"
    }

    /// What is worth a push now, keyed by what it is about (`approval|<request>`, `waiting|<session>`, `run|<run>`,
    /// `limit|<window>|<reset>|<threshold>`, `stuck|<session>|<when>`); a key that wasn't there on the last look is a push. The first look only
    /// learns what is there, so starting the app pushes nothing old.
    struct PushWatch: Sendable {
        private var known: Set<String>?

        mutating func changes(_ now: [(key: String, body: PushBody)]) -> [PushBody] {
            let keys = Set(now.map(\.key))
            defer { known = keys }
            guard let known else { return [] }
            return now.filter { !known.contains($0.key) }.map(\.body)
        }
    }
}
