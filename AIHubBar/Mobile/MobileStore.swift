import Foundation
import IOKit

extension Mobile {
    /// What the hub keeps of one pairing: the phone, the session keys, the next counter to send and the replay window
    /// of what the phone sent. One file, so the keys, the counter and the window are always written together.
    struct PairingRecord: Codable, Sendable, Equatable {
        struct Phone: Codable, Sendable, Equatable {
            var device: String
            var name: String
            var platform: String
            var model: String
            var app: String
            /// A computer playing the phone's side (a controller): its computer id; nil for a phone.
            var computer: String? = nil
        }

        var pairing: String
        var phone: Phone
        /// base64url, as on the wire.
        var phoneKey: String
        var tx: String
        var rx: String
        /// Seconds since 1970.
        var paired: Int64
        /// The next `q` the hub sends; on disk before a frame with it goes out (README «Frames»).
        var next: Int64
        var window: ReplayWindow
        /// The pairing's address on the relay (`Mobile.relayID`), kept from the press on since the code's secret is
        /// forgotten; nil for a pairing made before the relay client (LAN only, pair again for the relay).
        var relay: String?
        /// What the phone asked to be pushed (`push.prefs`); nil until it asks — then everything is pushed.
        var push: PushPrefs?
        /// Paired with no press, on a code the person approved beforehand (README «Without the six digits»): why, and
        /// for `ssh` the SSH client's address; nil after the six digits and «Привязать».
        var consent: Consent? = nil

        struct Consent: Codable, Sendable, Equatable {
            /// `ssh` or `offer`.
            var why: String
            var from: String?
            var at: Int64
        }

        var keys: SessionKeys? {
            guard let tx = Libsodium.fromBase64URL(tx), let rx = Libsodium.fromBase64URL(rx),
                  tx.count == Libsodium.keyBytes, rx.count == Libsodium.keyBytes else { return nil }
            return SessionKeys(pairing: pairing, tx: tx, rx: rx, sends: .hubToPhone)
        }

        /// Another computer's AI Hub Bar seeing this one (README «Computers as controllers»): no pushes, no
        /// `push.prefs`, listed as a computer.
        var isComputer: Bool {
            Platform(rawValue: phone.platform)?.isComputer ?? false
        }
    }

    /// What a pairing file holds: the hub's `PairingRecord`, or a controller's `LinkRecord`.
    protocol StoredPairing: Codable, Sendable {
        var pairing: String { get }
        /// Its keys read back whole.
        var isUsable: Bool { get }
    }

    /// Where the hub's pairings live (README «Replay»): out of backups and off other Macs. The app is signed ad hoc, so
    /// Keychain items with `…ThisDeviceOnly` (the data protection keychain) are not available to it. Instead each
    /// pairing is a file in a folder excluded from Time Machine, 0600, written with a full flush before anything acts
    /// on it, holding this Mac's hardware UUID, so a copy on another Mac (Migration Assistant) reads as lost
    /// (DECISIONS.md «Mobile protocol on the Mac»). A lost pairing is dropped: the phone pairs again.
    typealias PairingStore = RecordStore<PairingRecord>

    /// One pairing per file (see `PairingStore`): the hub's pairings with phones and computers, and this computer's own
    /// links to other hubs (`LinkStore`), each in its own folder.
    struct RecordStore<Record: StoredPairing>: Sendable {
        enum Failure: Error, Equatable {
            case write(Int32)
        }

        let folder: URL
        let machine: String

        /// Whether any pairing file is there, without reading one.
        var isEmpty: Bool {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return !names.contains { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
        }

        private struct File: Codable {
            var machine: String
            var record: Record
        }

        private func file(_ pairing: String) -> URL? {
            guard isLowerHex(pairing, count: 32) else { return nil }
            return folder.appending(path: "\(pairing).json", directoryHint: .notDirectory)
        }

        /// Every pairing kept here. Files that can't be trusted — unreadable, from another Mac, misnamed — are
        /// removed and their ids returned as `lost`.
        func loadAll() -> (records: [Record], lost: [String]) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var records: [Record] = [], lost: [String] = []
            for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
                let pairing = String(name.dropLast(5))
                let url = folder.appending(path: name, directoryHint: .notDirectory)
                if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(File.self, from: data),
                   saved.machine == machine, saved.record.pairing == pairing, saved.record.isUsable {
                    records.append(saved.record)
                } else {
                    try? FileManager.default.removeItem(at: url)
                    lost.append(pairing)
                }
            }
            return (records, lost)
        }

        /// Writes the record and flushes it to the disk before returning.
        func save(_ record: Record) throws(Failure) {
            guard let url = file(record.pairing),
                  let data = try? JSONEncoder().encode(File(machine: machine, record: record)) else { throw .write(0) }
            try prepareFolder()
            let temporary = folder.appending(path: ".\(url.lastPathComponent).tmp", directoryHint: .notDirectory)
            let fd = open(temporary.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { throw .write(errno) }
            let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            let flushed = fcntl(fd, F_FULLFSYNC) != -1 || fsync(fd) == 0
            close(fd)
            guard written == data.count, flushed else {
                unlink(temporary.path)
                throw .write(errno)
            }
            guard rename(temporary.path, url.path) == 0 else { throw .write(errno) }
            let folderFD = open(folder.path, O_RDONLY)
            if folderFD >= 0 {
                _ = fsync(folderFD)
                close(folderFD)
            }
        }

        func remove(_ pairing: String) {
            if let url = file(pairing) { try? FileManager.default.removeItem(at: url) }
        }

        private func prepareFolder() throws(Failure) {
            var url = folder
            do {
                try FileManager.default.createDirectory(
                    at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            } catch {
                throw .write(0)
            }
        }

        /// IOPlatformUUID: the same for every user of this Mac, different on another one.
        static var hardwareUUID: String? {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            return IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
        }
    }

}

extension Mobile.PairingRecord: Mobile.StoredPairing {
    var isUsable: Bool { keys != nil }
}

extension Mobile.RecordStore where Record == Mobile.PairingRecord {
    static var standard: Mobile.PairingStore {
        Mobile.PairingStore(
            folder: Mobile.folder.appending(path: "Pairings", directoryHint: .isDirectory),
            machine: hardwareUUID ?? "unknown")
    }
}

extension Mobile {
    /// A pairing kept with its keys, the next counter to send and the replay window of what the other side sent.
    protocol FramedRecord: StoredPairing {
        var next: Int64 { get set }
        var window: ReplayWindow { get set }
        var keys: SessionKeys? { get }
    }

    typealias PairingSession = FrameSession<PairingRecord>

    /// One pairing after the handshake: seals with the counter on disk first, opens through the replay window on disk
    /// first. The transport only moves the frames' text. The hub's side (`PairingSession`) and a controller's
    /// (`LinkSession`) are the same but for the direction their keys send in.
    struct FrameSession<Record: FramedRecord>: Sendable {
        private(set) var record: Record
        let keys: SessionKeys
        let store: RecordStore<Record>?

        /// `store` nil: nothing kept (a `pair.reject` sealed for a phone that is not paired).
        init?(record: Record, store: RecordStore<Record>?) {
            guard let keys = record.keys else { return nil }
            self.record = record
            self.keys = keys
            self.store = store
        }

        /// The frame's JSON text for one message's bytes; the next counter is on disk before the frame exists.
        mutating func seal(_ message: [UInt8]) throws -> String {
            var next = record
            next.next += 1
            try store?.save(next)
            let frame = try Mobile.sealFrame(keys: keys, counter: record.next, message: message)
            record = next
            return frame.json
        }

        /// Opens a frame (throws `Refusal`, or the store's failure: then nothing is handed on).
        mutating func open(_ json: [UInt8]) throws -> Envelope {
            let current = record, store = store
            var receiver = FrameReceiver(keys: keys, window: record.window) { window in
                var next = current
                next.window = window
                try store?.save(next)
            }
            let message = try receiver.receive(json)
            record.window = receiver.window
            return try Mobile.parseMessage(message)
        }
    }
}

extension Mobile.PairingRecord: Mobile.FramedRecord {}

extension Mobile.FrameSession where Record == Mobile.PairingRecord {
    /// The phone's `push.prefs`, on disk before it counts.
    mutating func setPush(_ prefs: Mobile.PushPrefs) throws {
        var next = record
        next.push = prefs
        try store?.save(next)
        record = next
    }
}
