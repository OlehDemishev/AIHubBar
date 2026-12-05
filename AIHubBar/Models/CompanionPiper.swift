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

    /// The tool for Apple silicon and, for an Intel Mac, the universal one.
    static var engine: Download {
        #if arch(arm64)
        Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-arm64-shared.tar.bz2")!,
                 sha256: "14afb4ed15dc4f376c69be5a795039824e47f5ffcfc2488556f796ecaf420d07", size: 21_914_267,
                 folder: "sherpa-onnx-v2.0.3-osx-arm64-shared")
        #else
        Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-universal2-shared.tar.bz2")!,
                 sha256: "563e084981190996f3f5620000b1c62447182ff01ff39dea1158df9dc4fd229c", size: 46_933_788,
                 folder: "sherpa-onnx-v2.0.3-osx-universal2-shared")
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
