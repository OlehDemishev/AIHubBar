import Foundation
import Testing
@testable import AIHubBar

struct CompanionPiperTests {
    private let root = URL(fileURLWithPath: "/tmp/piper-root", isDirectory: true)

    @Test func theToolGetsTheVoicesFilesAndTheTextLast() {
        let voice = CompanionPiper.voice("dmitri")
        let output = URL(fileURLWithPath: "/tmp/out.wav")
        let arguments = CompanionPiper.arguments(text: "  Привет, Олег.  ", voice: voice, root: root, output: output)
        #expect(arguments.contains("--vits-model=/tmp/piper-root/vits-piper-ru_RU-dmitri-medium/ru_RU-dmitri-medium.onnx"))
        #expect(arguments.contains("--vits-tokens=/tmp/piper-root/vits-piper-ru_RU-dmitri-medium/tokens.txt"))
        #expect(arguments.contains("--vits-data-dir=/tmp/piper-root/vits-piper-ru_RU-dmitri-medium/espeak-ng-data"))
        #expect(arguments.contains("--output-filename=/tmp/out.wav"))
        #expect(arguments.last == "Привет, Олег.")
    }

    @Test func aLeadingDashIsNeverReadAsAnOption() {
        let arguments = CompanionPiper.arguments(text: "--help me", voice: CompanionPiper.voice("denis"), root: root,
                                                 output: URL(fileURLWithPath: "/tmp/out.wav"))
        #expect(arguments.last == "help me")
    }

    @Test func onlyTheFreeVoicesAndAnUnknownOneIsDenis() {
        #expect(CompanionPiper.voices.map(\.id) == ["denis", "dmitri"])
        #expect(CompanionPiper.voice("ruslan").id == "denis")
        #expect(CompanionPiper.voices.allSatisfy { $0.download.url.host() == "github.com" && $0.download.sha256.count == 64 })
        #expect(CompanionPiper.engine.url.absoluteString.hasPrefix("https://github.com/k2-fsa/sherpa-onnx/releases/download/"))
        #expect(CompanionPiper.speaks(language: "ru"))
        #expect(!CompanionPiper.speaks(language: "en"))
    }

    @Test func theChecksumIsSHA256() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "piper-sha-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try CompanionPiper.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @MainActor @Test func aVoiceIsReadyOnlyWithTheToolAndItsFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "piper-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let voice = CompanionPiper.voice("denis")
        let store = CompanionPiperStore(root: root)
        #expect(store.state("denis") == .missing)
        #expect(store.downloadSize(voice) == CompanionPiper.engine.size + voice.download.size)
        let folder = CompanionPiper.folder(of: voice, in: root)
        try FileManager.default.createDirectory(at: folder.appending(path: "espeak-ng-data"), withIntermediateDirectories: true)
        for name in CompanionPiper.files(of: voice) where name != "espeak-ng-data" { try Data().write(to: folder.appending(path: name)) }
        store.refresh()
        #expect(store.state("denis") == .missing, "the voice without the tool can't speak")
        #expect(store.downloadSize(voice) == CompanionPiper.engine.size)
        let tool = CompanionPiper.tool(in: root)
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        store.refresh()
        #expect(store.state("denis") == .ready)
        #expect(store.state("dmitri") == .missing)
        store.remove(voice)
        #expect(store.state("denis") == .missing)
        #expect(!FileManager.default.fileExists(atPath: tool.path), "with no voice left the tool goes too")
    }

    @Test func supertonicGetsItsModelTheSpeakerAndTheAppsLanguage() {
        let voice = CompanionPiper.supertonicVoice("supertonic-m2")
        let arguments = CompanionPiper.arguments(text: "Hallo.", voice: voice, root: root, output: URL(fileURLWithPath: "/tmp/out.wav"),
                                                 language: "de")
        let folder = "/tmp/piper-root/sherpa-onnx-supertonic-3-tts-int8-2026-05-11"
        #expect(arguments.contains("--supertonic-voice-style=\(folder)/voice.bin"))
        #expect(arguments.contains("--supertonic-vocoder=\(folder)/vocoder.int8.onnx"))
        #expect(arguments.contains("--sid=6"))
        #expect(arguments.contains("--lang=de"))
        #expect(!arguments.contains { $0.hasPrefix("--vits") })
        #expect(arguments.last == "Hallo.")
        #expect(CompanionPiper.arguments(text: "Olá.", voice: voice, root: root, output: URL(fileURLWithPath: "/tmp/o.wav"),
                                         language: "pt-BR").contains("--lang=pt"))
    }

    @Test func supertonicHasTenVoicesInOneDownloadAndSpeaksTheAppsLanguages() {
        #expect(CompanionPiper.supertonicVoices.count == 10)
        #expect(Set(CompanionPiper.supertonicVoices.map(\.download)).count == 1)
        #expect(CompanionPiper.supertonicDownload.sha256.count == 64)
        #expect(CompanionPiper.supertonicVoice("dragon").id == CompanionPiper.defaultSupertonicVoice)
        for language in ["ru", "en", "uk", "de", "fr", "es", "it", "pt-BR", "pl", "ja", "ko", "ar", "id"] {
            #expect(CompanionPiper.supertonicVoices[0].speaks(language: language), "\(language)")
        }
        #expect(!CompanionPiper.voices[0].speaks(language: "de"))
        #expect(CompanionPiper.supertonicLanguage("zh") == nil)
    }

    @Test func piperIsChosenAndRemembered() throws {
        var settings = CompanionSettings()
        #expect(settings.piperVoice == "denis")
        settings.voiceEngine = .piper
        settings.piperVoice = "dmitri"
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back.voiceEngine == .piper)
        #expect(back.piperVoice == "dmitri")
        let odd = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"piperVoice":"ruslan"}"#.utf8))
        #expect(odd.piperVoice == "denis")
    }
}
