import Foundation
import IOKit

extension Mobile {
    /// Where a pairing's replay windows live (README «Replay»): written before a message acts, kept out of backups and
    /// off other Macs. The app is signed ad hoc, so Keychain items with `…ThisDeviceOnly` (the data protection keychain)
    /// are not available to it: a file in a folder excluded from Time Machine, written with a full flush, holding this
    /// Mac's hardware UUID, so a copy on another Mac (Migration Assistant) reads as lost (DECISIONS.md «Mobile protocol
    /// on the Mac»). A window that was lost — the file gone for a known pairing, or from another Mac — means unpair.
    struct ReplayStore: Sendable {
        enum Failure: Error, Equatable {
            /// The window can't be trusted: the caller unpairs.
            case lost
            case write(Int32)
        }

        let folder: URL
        let machine: String

        static var standard: ReplayStore {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return ReplayStore(
                folder: base.appending(path: "ClaudePult/Mobile/Replay", directoryHint: .isDirectory),
                machine: hardwareUUID ?? "unknown")
        }

        private struct Record: Codable {
            var machine: String
            var window: ReplayWindow
        }

        private func file(pairing: String, direction: Direction) -> URL? {
            guard isLowerHex(pairing, count: 32) else { return nil }
            return folder.appending(path: "\(pairing)-\(direction.rawValue).json", directoryHint: .notDirectory)
        }

        /// `nil` when nothing was ever saved for this pairing and direction (a new pairing); `lost` when what is there
        /// can't be trusted.
        func load(pairing: String, direction: Direction) throws(Failure) -> ReplayWindow? {
            guard let url = file(pairing: pairing, direction: direction) else { throw .lost }
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.machine == machine else { throw .lost }
            return record.window
        }

        /// Writes the window and flushes it to the disk before returning.
        func save(_ window: ReplayWindow, pairing: String, direction: Direction) throws(Failure) {
            guard let url = file(pairing: pairing, direction: direction),
                  let data = try? JSONEncoder().encode(Record(machine: machine, window: window)) else { throw .write(0) }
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

        func remove(pairing: String) {
            for direction in [Direction.hubToPhone, .phoneToHub] {
                if let url = file(pairing: pairing, direction: direction) { try? FileManager.default.removeItem(at: url) }
            }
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
