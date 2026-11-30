import Foundation

extension Mobile {
    /// A Debug build keeps its own pairings, ids and key, so trying it never touches the installed app's phones.
    static var variant: String {
        Bundle.main.bundleIdentifier?.hasSuffix(".debug") == true ? "-debug" : ""
    }

    /// `~/Library/Application Support/ClaudePult/Mobile` (or `Mobile-debug`).
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "ClaudePult/Mobile\(variant)", directoryHint: .isDirectory)
    }

    /// The relay's base URL for the QR code. The relay doesn't exist yet: the phone uses the LAN address until it does.
    static let relayURL = "https://aihubbar-relay.workers.dev"

    /// The hub's long-term key and ids (README «Keys»): the secret key in the login Keychain (through
    /// `/usr/bin/security`, like every secret of the app), the device and computer ids in `hub.json`.
    enum IdentityStore {
        enum Failure: Error, Equatable {
            /// A key is in the Keychain but can't be read: never replaced by a new one, that would break every pairing.
            case keyUnreadable
            case write
        }

        private struct Ids: Codable {
            var device: String
            var computer: String
        }

        static var account: String { "mobile-hub\(variant)" }

        static func load() async throws(Failure) -> HubIdentity {
            let keys: KeyPair
            if let text = await APIKeyStore.read(account: account) {
                guard let secret = Libsodium.fromBase64URL(text), let pair = KeyPair(secretKey: secret) else {
                    throw .keyUnreadable
                }
                keys = pair
            } else {
                guard !(await APIKeyStore.exists(account: account)) else { throw .keyUnreadable }
                keys = KeyPair.generate()
                do {
                    try await APIKeyStore.save(
                        Libsodium.base64URL(keys.secretKey), account: account, label: "ключ для телефонов")
                } catch {
                    throw .write
                }
            }
            let made = try ids()
            return HubIdentity(device: made.device, computer: made.computer, keys: keys)
        }

        /// Made once; read back afterwards.
        private static func ids() throws(Failure) -> Ids {
            let url = folder.appending(path: "hub.json", directoryHint: .notDirectory)
            if let data = try? Data(contentsOf: url), let ids = try? JSONDecoder().decode(Ids.self, from: data),
               isLowerHex(ids.device, count: 16), isID(ids.computer) {
                return ids
            }
            let ids = Ids(device: hex(Libsodium.random(8)), computer: UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(ids).write(to: url, options: .atomic)
            } catch {
                throw .write
            }
            return ids
        }
    }
}

extension Mobile.KeyPair {
    /// The pair of a stored X25519 secret key.
    init?(secretKey: [UInt8]) {
        guard let publicKey = Libsodium.publicKey(secretKey: secretKey) else { return nil }
        self.init(publicKey: publicKey, secretKey: secretKey)
    }
}
