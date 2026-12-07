import CryptoKit
import Foundation

/// Lumen's free voice on this Mac (SPEC-companion §5.2): Piper's Russian voices, spoken by the command-line tool of
/// sherpa-onnx (Apache-2.0). Both are downloaded once, on the person's click, from k2-fsa/sherpa-onnx's GitHub releases
/// and checked against the SHA-256 kept here. The tool runs as a separate program, never linked into the app: its
/// speech front end, espeak-ng, is GPL. Only voices whose recordings are free for any use: Денис and Дмитрий (CC0);
/// Ирина's licence is unknown and Руслан's is non-commercial. The same tool speaks Supertonic 3 (Supertone, its weights
/// under OpenRAIL-M, which allows commercial use): one download of ten voices, five women's and five men's, in 31
/// languages — every language of the app.
enum CompanionPiper {
    struct Download: Hashable, Sendable {
        let url: URL
        let sha256: String
        let size: Int64
        /// The folder the archive unpacks to.
        let folder: String
    }

    /// How the tool runs a voice: a Piper voice is a VITS model of its own; Supertonic's ten share one model.
    enum Kind: Equatable, Sendable {
        case vits(model: String)
        case supertonic(speaker: Int)
    }

    struct Voice: Equatable, Sendable, Identifiable {
        let id: String
        let download: Download
        let kind: Kind

        var title: String {
            switch kind {
            case let .supertonic(speaker):
                speaker < 5 ? String(localized: "Женский голос \(speaker + 1)") : String(localized: "Мужской голос \(speaker - 4)")
            case .vits:
                id == "dmitri" ? String(localized: "Дмитрий") : String(localized: "Денис")
            }
        }

        var isSupertonic: Bool { if case .supertonic = kind { true } else { false } }

        /// Piper's voices speak Russian only; Supertonic's every language of the app.
        func speaks(language: String) -> Bool {
            isSupertonic ? CompanionPiper.supertonicLanguage(language) != nil : CompanionPiper.speaks(language: language)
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
              kind: .vits(model: "ru_RU-denis-medium.onnx")),
        Voice(id: "dmitri",
              download: Download(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-ru_RU-dmitri-medium.tar.bz2")!,
                                 sha256: "c86d0803737de13d441923ff3b3f309482fab8d7af3ec85949942809eb9a3660", size: 67_188_551,
                                 folder: "vits-piper-ru_RU-dmitri-medium"),
              kind: .vits(model: "ru_RU-dmitri-medium.onnx")),
    ]

    static let defaultVoice = "denis"

    /// Supertonic 3 in sherpa-onnx's int8 build: ten voices in one download, women's first (by their pitch).
    static let supertonicDownload = Download(
        url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/sherpa-onnx-supertonic-3-tts-int8-2026-05-11.tar.bz2")!,
        sha256: "82fa96f91c4ef8abaae3a14a3f4153facf88bed821d1f7331cec2700f432c427", size: 128_774_318,
        folder: "sherpa-onnx-supertonic-3-tts-int8-2026-05-11")

    static let supertonicVoices = (0..<10).map { speaker in
        Voice(id: speaker < 5 ? "supertonic-f\(speaker + 1)" : "supertonic-m\(speaker - 4)", download: supertonicDownload,
              kind: .supertonic(speaker: speaker))
    }

    static let defaultSupertonicVoice = "supertonic-f1"

    /// Every voice the tool can speak, for the store and the fallback.
    static var all: [Voice] { voices + supertonicVoices }

    /// Supertonic's language code for the app's language; nil for one it does not speak.
    static func supertonicLanguage(_ language: String) -> String? {
        let code = language.lowercased().split(separator: "-").first.map(String.init) ?? ""
        let spoken: Set = ["en", "ko", "ja", "ar", "bg", "cs", "da", "de", "el", "es", "et", "fi", "fr", "hi", "hr", "hu", "id", "it",
                           "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi"]
        return spoken.contains(code) ? code : nil
    }

    /// Supertonic's voice by its id; an unknown one is the default.
    static func supertonicVoice(_ id: String) -> Voice {
        supertonicVoices.first { $0.id == id } ?? supertonicVoices[0]
    }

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
        return files(of: voice).allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    private static let supertonicFiles = ["duration_predictor.int8.onnx", "text_encoder.int8.onnx", "vector_estimator.int8.onnx",
                                          "vocoder.int8.onnx", "tts.json", "unicode_indexer.bin", "voice.bin"]

    static func files(of voice: Voice) -> [String] {
        switch voice.kind {
        case let .vits(model): ["tokens.txt", model, "espeak-ng-data"]
        case .supertonic: supertonicFiles
        }
    }

    /// The tool's arguments for one piece of text. The text goes last; a leading dash would read as an option, so it
    /// is dropped.
    /// Supertonic speaks in `language` (the app's), English when it does not speak that one.
    static func arguments(text: String, voice: Voice, root: URL, output: URL, language: String = "ru") -> [String] {
        let folder = folder(of: voice, in: root)
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("-") { text.removeFirst() }
        let model: [String]
        switch voice.kind {
        case let .vits(file):
            model = ["--vits-model=\(folder.appending(path: file).path)",
                     "--vits-tokens=\(folder.appending(path: "tokens.txt").path)",
                     "--vits-data-dir=\(folder.appending(path: "espeak-ng-data").path)"]
        case let .supertonic(speaker):
            let path = { (name: String) in folder.appending(path: name).path }
            model = ["--supertonic-duration-predictor=\(path("duration_predictor.int8.onnx"))",
                     "--supertonic-text-encoder=\(path("text_encoder.int8.onnx"))",
                     "--supertonic-vector-estimator=\(path("vector_estimator.int8.onnx"))",
                     "--supertonic-vocoder=\(path("vocoder.int8.onnx"))",
                     "--supertonic-tts-json=\(path("tts.json"))",
                     "--supertonic-unicode-indexer=\(path("unicode_indexer.bin"))",
                     "--supertonic-voice-style=\(path("voice.bin"))",
                     "--sid=\(speaker)",
                     "--lang=\(supertonicLanguage(language) ?? "en")",
                     // Eight steps of the flow: clearer than the tool's five, still about five times faster than speech.
                     "--num-steps=8"]
        }
        return model + ["--num-threads=2", "--output-filename=\(output.path)", text.trimmingCharacters(in: .whitespaces)]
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
