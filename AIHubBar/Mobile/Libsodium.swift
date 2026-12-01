import Clibsodium
import Foundation

/// The part of libsodium the mobile protocol uses (swift-sodium's `Clibsodium`), called directly so every byte is what
/// the phone and `protocol/vectors/v1.json` expect (DECISIONS.md «Mobile protocol on the Mac»).
enum Libsodium {
    static let keyBytes = 32
    static let sealBytes = 48 // crypto_box_SEALBYTES: the ephemeral key and the MAC
    static let nonceBytes = 24 // crypto_aead_xchacha20poly1305_ietf_NPUBBYTES
    static let tagBytes = 16 // crypto_aead_xchacha20poly1305_ietf_ABYTES

    private static let ready: Bool = sodium_init() >= 0

    private static func start() {
        precondition(ready, "libsodium failed to start")
    }

    static func random(_ count: Int) -> [UInt8] {
        start()
        var out = [UInt8](repeating: 0, count: count)
        if count > 0 { randombytes_buf(&out, count) }
        return out
    }

    /// BLAKE2b (`crypto_generichash`) with a 16…64-byte output, keyed when `key` is given.
    static func hash(_ length: Int, _ message: [UInt8], key: [UInt8]? = nil) -> [UInt8] {
        start()
        var out = [UInt8](repeating: 0, count: length)
        let result: Int32
        if let key, !key.isEmpty {
            result = crypto_generichash(&out, length, message, UInt64(message.count), key, key.count)
        } else {
            result = crypto_generichash(&out, length, message, UInt64(message.count), nil, 0)
        }
        precondition(result == 0, "crypto_generichash: bad lengths")
        return out
    }

    static func kxKeyPair() -> (publicKey: [UInt8], secretKey: [UInt8]) {
        start()
        var pk = [UInt8](repeating: 0, count: keyBytes), sk = [UInt8](repeating: 0, count: keyBytes)
        precondition(crypto_kx_keypair(&pk, &sk) == 0)
        return (pk, sk)
    }

    static func kxKeyPair(seed: [UInt8]) -> (publicKey: [UInt8], secretKey: [UInt8])? {
        start()
        guard seed.count == keyBytes else { return nil }
        var pk = [UInt8](repeating: 0, count: keyBytes), sk = [UInt8](repeating: 0, count: keyBytes)
        guard crypto_kx_seed_keypair(&pk, &sk, seed) == 0 else { return nil }
        return (pk, sk)
    }

    /// The X25519 public key of a secret key (`crypto_scalarmult_base`).
    static func publicKey(secretKey: [UInt8]) -> [UInt8]? {
        start()
        guard secretKey.count == keyBytes else { return nil }
        var out = [UInt8](repeating: 0, count: keyBytes)
        guard crypto_scalarmult_base(&out, secretKey) == 0 else { return nil }
        return out
    }

    /// X25519. `nil` when a key has the wrong length or the result is all zero (a low-order point).
    static func scalarMult(secretKey: [UInt8], publicKey: [UInt8]) -> [UInt8]? {
        start()
        guard secretKey.count == keyBytes, publicKey.count == keyBytes else { return nil }
        var shared = [UInt8](repeating: 0, count: keyBytes)
        guard crypto_scalarmult(&shared, secretKey, publicKey) == 0, !isZero(shared) else { return nil }
        return shared
    }

    /// `crypto_kx_server_session_keys` / `crypto_kx_client_session_keys`; `nil` when libsodium refuses the other key.
    static func kxSessionKeys(server: Bool, publicKey: [UInt8], secretKey: [UInt8], other: [UInt8])
        -> (rx: [UInt8], tx: [UInt8])? {
        start()
        guard publicKey.count == keyBytes, secretKey.count == keyBytes, other.count == keyBytes else { return nil }
        var rx = [UInt8](repeating: 0, count: keyBytes), tx = [UInt8](repeating: 0, count: keyBytes)
        let result = server
            ? crypto_kx_server_session_keys(&rx, &tx, publicKey, secretKey, other)
            : crypto_kx_client_session_keys(&rx, &tx, publicKey, secretKey, other)
        guard result == 0 else { return nil }
        return (rx, tx)
    }

    static func sealOpen(_ sealed: [UInt8], publicKey: [UInt8], secretKey: [UInt8]) -> [UInt8]? {
        start()
        guard sealed.count >= sealBytes, publicKey.count == keyBytes, secretKey.count == keyBytes else { return nil }
        var out = [UInt8](repeating: 0, count: sealed.count - sealBytes)
        guard crypto_box_seal_open(&out, sealed, UInt64(sealed.count), publicKey, secretKey) == 0 else { return nil }
        return out
    }

    /// `crypto_box_seal`: what the phone does with `pair.request`; here for the tests.
    static func seal(_ message: [UInt8], publicKey: [UInt8]) -> [UInt8]? {
        start()
        guard publicKey.count == keyBytes else { return nil }
        var out = [UInt8](repeating: 0, count: message.count + sealBytes)
        guard crypto_box_seal(&out, message, UInt64(message.count), publicKey) == 0 else { return nil }
        return out
    }

    static func aeadEncrypt(_ message: [UInt8], ad: [UInt8], nonce: [UInt8], key: [UInt8]) -> [UInt8] {
        start()
        precondition(nonce.count == nonceBytes && key.count == keyBytes)
        var out = [UInt8](repeating: 0, count: message.count + tagBytes)
        var length: UInt64 = 0
        let result = crypto_aead_xchacha20poly1305_ietf_encrypt(
            &out, &length, message, UInt64(message.count), ad, UInt64(ad.count), nil, nonce, key)
        precondition(result == 0 && length == UInt64(out.count))
        return out
    }

    static func aeadDecrypt(_ ciphertext: [UInt8], ad: [UInt8], nonce: [UInt8], key: [UInt8]) -> [UInt8]? {
        start()
        guard ciphertext.count >= tagBytes, nonce.count == nonceBytes, key.count == keyBytes else { return nil }
        var out = [UInt8](repeating: 0, count: ciphertext.count - tagBytes)
        var length: UInt64 = 0
        let result = crypto_aead_xchacha20poly1305_ietf_decrypt(
            &out, &length, nil, ciphertext, UInt64(ciphertext.count), ad, UInt64(ad.count), nonce, key)
        guard result == 0 else { return nil }
        return Array(out.prefix(Int(length)))
    }

    /// `sodium_pad`: ISO/IEC 7816-4 to a multiple of `blockSize`.
    static func pad(_ message: [UInt8], blockSize: Int) -> [UInt8]? {
        start()
        let capacity = message.count + blockSize
        var buffer = message + [UInt8](repeating: 0, count: blockSize)
        var length = 0
        guard sodium_pad(&length, &buffer, message.count, blockSize, capacity) == 0 else { return nil }
        return Array(buffer.prefix(length))
    }

    /// `sodium_unpad`; `nil` on bad padding.
    static func unpad(_ padded: [UInt8], blockSize: Int) -> [UInt8]? {
        start()
        guard !padded.isEmpty else { return nil }
        var length = 0
        guard sodium_unpad(&length, padded, padded.count, blockSize) == 0 else { return nil }
        return Array(padded.prefix(length))
    }

    /// Constant time for equal lengths (`sodium_memcmp`); different lengths are simply unequal.
    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        start()
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }
        return sodium_memcmp(a, b, a.count) == 0
    }

    static func isZero(_ bytes: [UInt8]) -> Bool {
        bytes.reduce(0) { $0 | $1 } == 0
    }

    // MARK: base64url without padding (README «Encoding»), as libsodium makes and reads it

    static func base64URL(_ bytes: [UInt8]) -> String {
        start()
        let variant = sodium_base64_VARIANT_URLSAFE_NO_PADDING
        let size = sodium_base64_encoded_len(bytes.count, variant)
        var out = [CChar](repeating: 0, count: size)
        _ = sodium_bin2base64(&out, size, bytes, bytes.count, variant)
        return String(decoding: out.prefix(size - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `nil` on anything that is not base64url without padding, including leftover bits that are not zero.
    static func fromBase64URL(_ text: String) -> [UInt8]? {
        start()
        let chars = Array(text.utf8)
        guard chars.allSatisfy({ isBase64URL($0) }) else { return nil }
        if chars.isEmpty { return [] }
        var out = [UInt8](repeating: 0, count: chars.count * 3 / 4 + 1)
        var length = 0
        let cchars = chars.map { CChar(bitPattern: $0) }
        let result = sodium_base642bin(
            &out, out.count, cchars, cchars.count, nil, &length, nil, sodium_base64_VARIANT_URLSAFE_NO_PADDING)
        guard result == 0 else { return nil }
        return Array(out.prefix(length))
    }

    private static func isBase64URL(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x5F
    }
}
