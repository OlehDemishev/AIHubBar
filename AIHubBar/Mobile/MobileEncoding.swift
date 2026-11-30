import Foundation

/// The hub's side of the AI Hub Bar mobile protocol, version 1. The wire is defined in the private repository
/// AIHubBar-mobile (`protocol/README.md`); `AIHubBarTests/Fixtures/mobile-protocol-v1.json` is its test vectors and
/// `MobileProtocolTests` runs every case. Not wired to a server yet: the LAN server, Bonjour and the relay client come
/// next (docs/STATUS.md).
enum Mobile {
    /// Why something was refused (README «Refusals»); the vectors name the code each case must fail with.
    enum Refusal: String, Error, Sendable, CaseIterable {
        case shape, version, expired, proof, key, conflict, open, pairing, direction, replay, size
    }

    /// The largest integer every side reads exactly (2⁵³ − 1): counters, times.
    static let maxSafeInteger: Int64 = 9_007_199_254_740_991
}

// MARK: Bytes and text (README «Encoding»)

extension Mobile {
    static func utf8(_ text: String) -> [UInt8] {
        Array(text.utf8)
    }

    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Lowercase hex only; `nil` otherwise.
    static func unhex(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else { return nil }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: c - 0x30
        case 0x61...0x66: c - 0x61 + 10
        default: nil
        }
    }

    static func isLowerHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && unhex(text) != nil
    }

    static func u64be(_ value: Int64) -> [UInt8] {
        let raw = UInt64(value)
        return (0..<8).map { UInt8(truncatingIfNeeded: raw >> (56 - 8 * $0)) }
    }

    /// Names, models, app versions (README «Encoding»): not empty after trimming, at most 128 UTF-8 bytes, no control
    /// characters.
    static let textMaxBytes = 128

    static func textFits(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf8.count <= textMaxBytes
            && !text.unicodeScalars.contains { $0.value <= 0x1F || $0.value == 0x7F }
    }

    /// Every character of `text` is ASCII and passes `allowed`, and the count is in `lengths`.
    static func ascii(_ text: String, _ lengths: ClosedRange<Int>, _ allowed: (UInt8) -> Bool) -> Bool {
        let bytes = text.utf8
        return lengths.contains(bytes.count) && bytes.allSatisfy { $0 < 0x80 && allowed($0) }
    }

    static func isAlphanumeric(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || isDigit(c)
    }

    static func isDigit(_ c: UInt8) -> Bool {
        c >= 0x30 && c <= 0x39
    }
}

// MARK: JSON in

extension Mobile {
    /// A JSON value as received. Numbers are doubles, as the phone's JavaScript reads them.
    enum JSON: Sendable, Equatable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([JSON])
        case object([String: JSON])

        var string: String? {
            if case .string(let value) = self { value } else { nil }
        }

        var bool: Bool? {
            if case .bool(let value) = self { value } else { nil }
        }

        var object: [String: JSON]? {
            if case .object(let value) = self { value } else { nil }
        }

        var array: [JSON]? {
            if case .array(let value) = self { value } else { nil }
        }

        /// A whole number within ±(2⁵³ − 1) (JavaScript's `Number.isSafeInteger`).
        var safeInteger: Int64? {
            guard case .number(let value) = self, value.rounded(.towardZero) == value,
                  abs(value) <= Double(Mobile.maxSafeInteger) else { return nil }
            return Int64(value)
        }

        var isNull: Bool {
            self == .null
        }
    }

    /// Parses UTF-8 JSON text; `shape` on anything else. A NUL byte is never valid JSON text, and refusing it keeps
    /// Foundation from reading the bytes as UTF-16 or UTF-32.
    static func parseJSON(_ bytes: [UInt8]) throws(Refusal) -> JSON {
        guard !bytes.contains(0), String(bytes: bytes, encoding: .utf8) != nil,
              let value = try? JSONSerialization.jsonObject(with: Data(bytes)),
              let json = JSON(foundation: value) else { throw .shape }
        return json
    }
}

private extension Mobile.JSON {
    init?(foundation value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            var items = [Mobile.JSON]()
            for item in array {
                guard let json = Mobile.JSON(foundation: item) else { return nil }
                items.append(json)
            }
            self = .array(items)
        case let object as [String: Any]:
            var fields = [String: Mobile.JSON]()
            for (key, item) in object {
                guard let json = Mobile.JSON(foundation: item) else { return nil }
                fields[key] = json
            }
            self = .object(fields)
        default:
            return nil
        }
    }
}

// MARK: JSON out

extension Mobile {
    /// JSON the hub writes, fields in the order given, text as JavaScript's `JSON.stringify` writes it. What is sealed
    /// is exactly these bytes (README «Encoding»).
    indirect enum JSONOut: Sendable {
        case null
        case bool(Bool)
        case integer(Int64)
        /// A whole number is written without a fraction, as JavaScript writes it.
        case number(Double)
        case string(String)
        case array([JSONOut])
        case object([(String, JSONOut)])

        var text: String {
            var out = ""
            write(to: &out)
            return out
        }

        var bytes: [UInt8] {
            Mobile.utf8(text)
        }

        private func write(to out: inout String) {
            switch self {
            case .null: out += "null"
            case .bool(let value): out += value ? "true" : "false"
            case .integer(let value): out += String(value)
            case .number(let value):
                if value.isFinite, value.rounded() == value, abs(value) <= Double(Mobile.maxSafeInteger) {
                    out += String(Int64(value))
                } else {
                    out += value.isFinite ? String(value) : "null"
                }
            case .string(let value): Self.quote(value, to: &out)
            case .array(let items):
                out += "["
                for (index, item) in items.enumerated() {
                    if index > 0 { out += "," }
                    item.write(to: &out)
                }
                out += "]"
            case .object(let fields):
                out += "{"
                for (index, (key, value)) in fields.enumerated() {
                    if index > 0 { out += "," }
                    Self.quote(key, to: &out)
                    out += ":"
                    value.write(to: &out)
                }
                out += "}"
            }
        }

        private static func quote(_ text: String, to out: inout String) {
            out += "\""
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\u{08}": out += "\\b"
                case "\u{0C}": out += "\\f"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                case _ where scalar.value < 0x20:
                    let digits = Array("0123456789abcdef")
                    out += "\\u00" + String(digits[Int(scalar.value >> 4)]) + String(digits[Int(scalar.value & 0xF)])
                default: out.unicodeScalars.append(scalar)
                }
            }
            out += "\""
        }
    }
}
