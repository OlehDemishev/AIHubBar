import CryptoKit
import Foundation

/// Lumen's free voice on this Mac (SPEC-companion §5.2): Piper's Russian voices, spoken by the command-line tool of
/// sherpa-onnx (Apache-2.0). Both are downloaded once, on the person's click, from k2-fsa/sherpa-onnx's GitHub releases
/// and checked against the SHA-256 kept here. The tool runs as a separate program, never linked into the app: its
/// speech front end, espeak-ng, is GPL. Only voices whose recordings are free for any use: Денис and Дмитрий (CC0);
/// Ирина's licence is unknown and Руслан's is non-commercial.
enum CompanionPiper {
    struct Download: Equatable, Sendable {
        let url: URL
        let sha256: String
        let size: Int64
        /// The folder the archive unpacks to.
        let folder: String
    }

    struct Voice: Equatable, Sendable, Identifiable {
        let id: String
        let download: Download
        /// The model file inside the voice's folder.
        let model: String

        var title: String {
            switch id {
            case "dmitri": String(localized: "Дмитрий")
            default: String(localized: "Денис")
            }
        }
    }

    /// The tool for Apple silicon and, for an Intel Mac, the universal one. 1.x on purpose: 2.0 dropped the built-in
    /// espeak-ng and turns Russian text into nothing without an outside phonemizer (seen 2026-12-05 with v2.0.3).
    static var engine: Download {
        #if arch(arm64)
        Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.8/sherpa-onnx-v1.13.8-osx-arm64-shared.tar.bz2")!,
                 sha256: "b10e5c7e2c30ea03de9c442655d14860d9edc475c6251d58a8f5f06e913a1d56", size: 20_314_448,
                 folder: "sherpa-onnx-v1.13.8-osx-arm64-shared")
        #else
        Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.8/sherpa-onnx-v1.13.8-osx-universal2-shared.tar.bz2")!,
                 sha256: "2249f97f10df7d828af1b0d10e3d1eeaa2198b60b9a999a7ed853c150181ccfd", size: 43_567_145,
                 folder: "sherpa-onnx-v1.13.8-osx-universal2-shared")
        #endif
    }

    static let voices = [
        Voice(id: "denis",
              download: Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-ru_RU-denis-medium.tar.bz2")!,
                                 sha256: "efa4c18e0b5e32b81d1b6df36b9d312831e5d545200e27848ef926a4cd930300", size: 67_190_991,
                                 folder: "vits-piper-ru_RU-denis-medium"),
              model: "ru_RU-denis-medium.onnx"),
        Voice(id: "dmitri",
              download: Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-ru_RU-dmitri-medium.tar.bz2")!,
                                 sha256: "c86d0803737de13d441923ff3b3f309482fab8d7af3ec85949942809eb9a3660", size: 67_188_551,
                                 folder: "vits-piper-ru_RU-dmitri-medium"),
              model: "ru_RU-dmitri-medium.onnx"),
    ]

    static let defaultVoice = "denis"

    /// The voices are Russian: in another language the voice of macOS speaks.
    static func speaks(language: String) -> Bool { language.lowercased().hasPrefix("ru") }

    /// The voice by its id; an unknown one (a newer version's) is the default.
    static func voice(_ id: String) -> Voice { voices.first { $0.id == id } ?? voices[0] }

    /// `~/Library/Application Support/AI Hub Bar/Piper`: the tool and the voices, shared by every copy of the app.
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "AI Hub Bar/Piper", directoryHint: .isDirectory)
    }

    static func tool(in root: URL) -> URL {
        root.appending(path: engine.folder).appending(path: "bin/sherpa-onnx-offline-tts")
    }

    static func folder(of voice: Voice, in root: URL) -> URL {
        root.appending(path: voice.download.folder, directoryHint: .isDirectory)
    }

    static func hasTool(in root: URL) -> Bool { FileManager.default.isExecutableFile(atPath: tool(in: root).path) }

    static func has(_ voice: Voice, in root: URL) -> Bool {
        let folder = folder(of: voice, in: root)
        return ["tokens.txt", voice.model, "espeak-ng-data"].allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    /// The tool's arguments for one piece of text. The text goes last; a leading dash would read as an option, so it
    /// is dropped.
    static func arguments(text: String, voice: Voice, root: URL, output: URL) -> [String] {
        let folder = folder(of: voice, in: root)
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("-") { text.removeFirst() }
        return ["--vits-model=\(folder.appending(path: voice.model).path)",
                "--vits-tokens=\(folder.appending(path: "tokens.txt").path)",
                "--vits-data-dir=\(folder.appending(path: "espeak-ng-data").path)",
                "--num-threads=2",
                "--output-filename=\(output.path)",
                text.trimmingCharacters(in: .whitespaces)]
    }

    /// The file's SHA-256 in lowercase hex, read in pieces.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
