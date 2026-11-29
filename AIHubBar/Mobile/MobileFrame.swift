import Foundation

// Frames (protocol README «Frames»): padding, sealing, opening and the replay window.

extension Mobile {
    /// Padded plaintext sizes; a message is padded to the smallest that is bigger than it.
    static let buckets = [256, 1024, 4096, 16_384, 65_520]
    static let maxMessageBytes = 65_519
    static let maxCiphertext = 65_536
    static let maxFrameJSON = 96 * 1024

    struct Frame: Sendable, Equatable {
        let p: String
        let d: Direction
        let q: Int64
        let n: String
        let c: String

        /// The frame on the wire, fields in the protocol's order.
        var json: String {
            JSONOut.object([
                ("p", .string(p)), ("d", .integer(Int64(d.rawValue))), ("q", .integer(q)), ("n", .string(n)),
                ("c", .string(c)),
            ]).text
        }
    }

    static func additionalData(pairing: String, direction: Direction, counter: Int64) -> [UInt8] {
        utf8("aihb1") + (unhex(pairing) ?? []) + [direction.rawValue] + u64be(counter)
    }

    /// ISO/IEC 7816-4 padding (`sodium_pad`) to the bucket the message fits; `size` over 65 519 bytes.
    static func pad(_ message: [UInt8]) throws(Refusal) -> [UInt8] {
        guard let bucket = buckets.first(where: { message.count < $0 }),
              let padded = Libsodium.pad(message, blockSize: bucket) else { throw .size }
        return padded
    }

    static func unpad(_ padded: [UInt8]) throws(Refusal) -> [UInt8] {
        guard buckets.contains(padded.count), let message = Libsodium.unpad(padded, blockSize: padded.count) else {
            throw .shape
        }
        return message
    }

    /// Seals one message — its bytes exactly as given, never re-encoded — as frame `counter` of this side's direction.
    /// The caller keeps the next counter on disk before sending. `nonce` only for the vectors.
    static func sealFrame(keys: SessionKeys, counter: Int64, message: [UInt8], nonce: [UInt8]? = nil)
        throws(Refusal) -> Frame {
        guard (0...maxSafeInteger).contains(counter) else { throw .shape }
        let n = nonce ?? Libsodium.random(Libsodium.nonceBytes)
        guard n.count == Libsodium.nonceBytes else { throw .shape }
        let c = Libsodium.aeadEncrypt(
            try pad(message), ad: additionalData(pairing: keys.pairing, direction: keys.sends, counter: counter),
            nonce: n, key: keys.tx)
        return Frame(p: keys.pairing, d: keys.sends, q: counter, n: Libsodium.base64URL(n), c: Libsodium.base64URL(c))
    }

    /// A frame's shape from its JSON text, not opened: `size`, `shape`.
    static func parseFrame(_ json: [UInt8]) throws(Refusal) -> Frame {
        guard json.count <= maxFrameJSON else { throw .size }
        guard let value = try parseJSON(json).object, Set(value.keys) == ["p", "d", "q", "n", "c"],
              let p = value["p"]?.string, isLowerHex(p, count: 32),
              let d = value["d"]?.safeInteger, let direction = Direction(rawValue: UInt8(clamping: d)), d == 0 || d == 1,
              let q = value["q"]?.safeInteger, q >= 0,
              let n = value["n"]?.string, let c = value["c"]?.string else { throw .shape }
        return Frame(p: p, d: direction, q: q, n: n, c: c)
    }

    /// Opens a frame the other side sent: `pairing`, `direction`, `shape`, `size`, `open`. Replay is `FrameReceiver`'s,
    /// which is what a side should use. Returns the message's UTF-8 bytes.
    static func openFrame(keys: SessionKeys, frame: Frame) throws(Refusal) -> [UInt8] {
        guard frame.p == keys.pairing else { throw .pairing }
        guard frame.d != keys.sends else { throw .direction }
        guard let n = Libsodium.fromBase64URL(frame.n), let c = Libsodium.fromBase64URL(frame.c) else { throw .shape }
        guard n.count == Libsodium.nonceBytes else { throw .shape }
        guard c.count <= maxCiphertext else { throw .size }
        guard let opened = Libsodium.aeadDecrypt(
            c, ad: additionalData(pairing: frame.p, direction: frame.d, counter: frame.q), nonce: n, key: keys.rx)
        else { throw .open }
        let message = try unpad(opened)
        guard String(bytes: message, encoding: .utf8) != nil else { throw .shape }
        return message
    }

    // MARK: Replay

    /// Which counters of one direction were accepted: the highest, and which of the 255 below it.
    struct ReplayWindow: Sendable, Equatable, Codable {
        static let size = 256

        private(set) var highest: Int64 = -1
        /// Bit `i` (word `i / 64`, bit `i % 64`): counter `highest - i` accepted.
        private(set) var seen: [UInt64] = [0, 0, 0, 0]

        init() {}

        /// Whether `counter` would be accepted now.
        func fresh(_ counter: Int64) -> Bool {
            if counter > highest { return true }
            let back = highest - counter
            guard back < Int64(Self.size) else { return false }
            return !bit(Int(back))
        }

        /// Records a counter whose frame opened.
        mutating func accept(_ counter: Int64) throws(Refusal) {
            guard fresh(counter) else { throw .replay }
            if counter > highest {
                let shift = highest < 0 ? Int64(Self.size) : counter - highest
                seen = shift >= Int64(Self.size) ? [1, 0, 0, 0] : Self.shifted(seen, by: Int(shift))
                seen[0] |= 1
                highest = counter
            } else {
                let back = Int(highest - counter)
                seen[back / 64] |= 1 << UInt64(back % 64)
            }
        }

        private func bit(_ index: Int) -> Bool {
            seen[index / 64] >> UInt64(index % 64) & 1 == 1
        }

        /// Moves every bit `by` places up (older); what passes 255 falls off.
        private static func shifted(_ words: [UInt64], by count: Int) -> [UInt64] {
            let whole = count / 64, bits = count % 64
            return (0..<4).map { index in
                let source = index - whole
                guard source >= 0 else { return 0 }
                var value = words[source] << UInt64(bits)
                if bits > 0, source > 0 { value |= words[source - 1] >> UInt64(64 - bits) }
                return value
            }
        }

        // A window read from disk is checked like anything else that comes in.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let highest = try container.decode(Int64.self, forKey: .highest)
            let seen = try container.decode([UInt64].self, forKey: .seen)
            guard (-1...Mobile.maxSafeInteger).contains(highest), seen.count == 4, highest >= 0 || seen == [0, 0, 0, 0]
            else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad replay window")) }
            self.highest = highest
            self.seen = seen
        }
    }

    /// One side's receiving end of a pairing: parse, refuse a replay, open, then record the counter and **write the
    /// window to disk before the message is handed on** (README «Replay»). A frame that fails in any way, or a window
    /// that could not be written, leaves the window as it was and hands nothing on.
    struct FrameReceiver {
        let keys: SessionKeys
        private(set) var window: ReplayWindow
        private let persist: (ReplayWindow) throws -> Void

        init(keys: SessionKeys, window: ReplayWindow, persist: @escaping (ReplayWindow) throws -> Void) {
            self.keys = keys
            self.window = window
            self.persist = persist
        }

        /// The opened message's UTF-8 bytes. Throws `Refusal`, or whatever `persist` threw.
        mutating func receive(_ json: [UInt8]) throws -> [UInt8] {
            let frame = try Mobile.parseFrame(json)
            guard frame.p == keys.pairing else { throw Refusal.pairing }
            guard frame.d != keys.sends else { throw Refusal.direction }
            guard window.fresh(frame.q) else { throw Refusal.replay }
            let message = try Mobile.openFrame(keys: keys, frame: frame)
            var next = window
            try next.accept(frame.q)
            try persist(next)
            window = next
            return message
        }
    }
}
