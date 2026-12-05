import Foundation
import Observation

/// Downloads, checks and removes Piper's tool and voices (SPEC-companion §5.2); nothing is fetched before the person
/// presses «Скачать голос».
@MainActor
@Observable
final class CompanionPiperStore {
    enum State: Equatable {
        case missing
        /// 0…1 over everything this voice still needs (the tool too, the first time).
        case downloading(Double)
        case ready
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored let root: URL

    init(root: URL = CompanionPiper.root) {
        self.root = root
        refresh()
    }

    func state(_ id: String) -> State { states[id] ?? .missing }

    /// What is on disk now; a download in progress or its failure stays as it is.
    func refresh() {
        for voice in CompanionPiper.voices {
            if case .downloading = state(voice.id) { continue }
            if case .failed = state(voice.id), !isReady(voice) { continue }
            states[voice.id] = isReady(voice) ? .ready : .missing
        }
    }

    func isReady(_ voice: CompanionPiper.Voice) -> Bool {
        CompanionPiper.hasTool(in: root) && CompanionPiper.has(voice, in: root)
    }

    /// Bytes still to download for this voice.
    func downloadSize(_ voice: CompanionPiper.Voice) -> Int64 {
        (CompanionPiper.hasTool(in: root) ? 0 : CompanionPiper.engine.size) + (CompanionPiper.has(voice, in: root) ? 0 : voice.download.size)
    }

    func install(_ voice: CompanionPiper.Voice) async {
        if case .downloading = state(voice.id) { return }
        var parts: [CompanionPiper.Download] = []
        if !CompanionPiper.hasTool(in: root) { parts.append(CompanionPiper.engine) }
        if !CompanionPiper.has(voice, in: root) { parts.append(voice.download) }
        let total = Double(parts.reduce(0) { $0 + $1.size })
        var done: Int64 = 0
        states[voice.id] = .downloading(0)
        AppLog.info("Piper: downloading \(voice.id) (\(parts.count) archives)")
        do {
            for part in parts {
                let before = done
                try await Self.fetch(part, into: root) { [weak self] written in
                    Task { @MainActor in
                        guard let self, case .downloading = self.state(voice.id) else { return }
                        self.states[voice.id] = .downloading(min(Double(before + written) / max(total, 1), 1))
                    }
                }
                done += part.size
            }
            states[voice.id] = isReady(voice) ? .ready : .failed(String(localized: "В архиве не нашлось нужных файлов"))
            AppLog.info("Piper: \(voice.id) \(isReady(voice) ? "ready" : "incomplete")")
        } catch let failure as Failure {
            states[voice.id] = .failed(failure.text)
            AppLog.error("Piper: \(voice.id) failed: \(failure)")
        } catch {
            states[voice.id] = .failed(Failure.network.text)
            AppLog.error("Piper: \(voice.id) failed: \(error.localizedDescription)")
        }
    }

    /// Removes the voice; with no voice left, the tool goes too.
    func remove(_ voice: CompanionPiper.Voice) {
        try? FileManager.default.removeItem(at: CompanionPiper.folder(of: voice, in: root))
        if !CompanionPiper.voices.contains(where: { CompanionPiper.has($0, in: root) }) {
            try? FileManager.default.removeItem(at: root.appending(path: CompanionPiper.engine.folder))
        }
        states[voice.id] = .missing
        AppLog.info("Piper: \(voice.id) removed")
        refresh()
    }

    enum Failure: Error {
        case network, damaged, unpacked

        var text: String {
            switch self {
            case .network: String(localized: "Не скачалось — проверьте интернет и попробуйте ещё раз")
            case .damaged: String(localized: "Скачанный файл не совпал с ожидаемым — ничего не установлено")
            case .unpacked: String(localized: "Архив не распаковался")
            }
        }
    }

    /// Downloads one archive, checks its SHA-256 and unpacks it into `root`, replacing an earlier copy.
    private nonisolated static func fetch(_ part: CompanionPiper.Download, into root: URL,
                                          progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory.appending(path: "aihubbar-piper-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        // The delegate moves the finished file here itself: what the session leaves may be gone after its callback.
        let archive = staging.appending(path: "archive.tar.bz2")
        let delegate = DownloadProgress(archive, progress)
        let (returned, response) = try await URLSession.shared.download(for: URLRequest(url: part.url, timeoutInterval: 60), delegate: delegate)
        let file = fileManager.fileExists(atPath: archive.path) ? archive : returned
        defer { try? fileManager.removeItem(at: returned) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.network }
        guard try CompanionPiper.sha256(of: file) == part.sha256 else { throw Failure.damaged }
        let result = try await ProcessRunner.run("/usr/bin/tar", ["-xjf", file.path, "-C", staging.path], timeout: .seconds(180))
        let unpacked = staging.appending(path: part.folder, directoryHint: .isDirectory)
        guard result.exitCode == 0, fileManager.fileExists(atPath: unpacked.path) else { throw Failure.unpacked }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appending(path: part.folder, directoryHint: .isDirectory)
        try? fileManager.removeItem(at: target)
        try fileManager.moveItem(at: unpacked, to: target)
    }
}

/// Says how many bytes of a download have arrived.
private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let progress: @Sendable (Int64) -> Void

    init(_ destination: URL, _ progress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        try? FileManager.default.moveItem(at: location, to: destination)
    }
}
