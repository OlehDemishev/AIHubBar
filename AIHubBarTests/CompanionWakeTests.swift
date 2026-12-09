import AVFoundation
import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон», stage 4 (SPEC-companion §5.1): calling Lumen by its name — the phrase after it, «стоп», the name's checks.
struct CompanionWakeTests {
    @Test func thePhraseAfterTheName() {
        #expect(CompanionWake.phrase(after: "Люмен", in: "Люмен, сколько осталось лимита?") == "сколько осталось лимита")
        #expect(CompanionWake.phrase(after: "Люмен", in: "ну вот люмен что нового на Air") == "что нового на Air")
        #expect(CompanionWake.phrase(after: "Lumen", in: "Hey Lumen, what's the limit?") == "what's the limit")
        #expect(CompanionWake.phrase(after: "Люмен", in: "Привет, Люмен") == "", "the name alone: awake, nothing yet")
        #expect(CompanionWake.phrase(after: "Люмен", in: "сколько осталось лимита") == nil)
    }

    @Test func aRecognizerMaySpellTheNameALittleDifferently() {
        #expect(CompanionWake.phrase(after: "Люмен", in: "Лумен, который час") == "который час")
        #expect(CompanionWake.phrase(after: "Люмен", in: "Люмин который час") == "который час")
        #expect(CompanionWake.phrase(after: "Люмён", in: "люмен стоп") == "стоп", "ё and case do not matter")
        #expect(CompanionWake.phrase(after: "Люмен", in: "люди который час") == nil, "two letters off is another word")
        #expect(CompanionWake.phrase(after: "Бо", in: "бы ты знал") == nil, "a short name must match exactly")
    }

    @Test func namesOfTwoWordsAndWithoutSpaces() {
        #expect(CompanionWake.phrase(after: "Мистер Икс", in: "мистер икс, привет") == "привет")
        #expect(CompanionWake.phrase(after: "Мистер Икс", in: "мистер, привет") == nil)
        #expect(CompanionWake.phrase(after: "ルーメン", in: "ルーメン、今何時") == "今何時")
    }

    @Test func stopIsTheStopWordAlone() {
        #expect(CompanionWake.isStop("стоп"))
        #expect(CompanionWake.isStop("Stop."))
        #expect(!CompanionWake.isStop("стоп машина"))
        #expect(!CompanionWake.isStop(""))
    }

    /// The conversation ends by «спасибо», «хватит», «всё» (and «все», as a recognizer may spell it) alone, in English too.
    @Test func endWordsEndTheConversation() {
        for phrase in ["Спасибо!", "хватит", "Всё.", "все", "thank you", "Thanks", "that's all"] {
            #expect(CompanionWake.isStop(phrase), "\(phrase)")
        }
        for phrase in ["всё понятно, а что дальше?", "спасибо, а сколько лимита", "хватит ли лимита"] {
            #expect(!CompanionWake.isStop(phrase), "\(phrase)")
        }
    }

    /// A follow-up is taken as it was heard, without the punctuation around it.
    @Test func aFollowUpIsTrimmed() {
        #expect(CompanionWake.trimmed("  а сколько осталось? ") == "а сколько осталось")
        #expect(CompanionWake.trimmed("...") == "")
    }

    /// A name of the person's own shows where it calls itself: the tile, «Спрятать…», the hint; «Люмен» keeps its case.
    @Test func theOwnNameWhereItCallsItself() {
        #expect(CompanionWake.hideTitle(nil, hidden: false) == "Спрятать Люмена")
        #expect(CompanionWake.hideTitle("  ", hidden: true) == "Показать Люмена")
        #expect(CompanionWake.hideTitle("Джарвис", hidden: false) == "Спрятать компаньона «Джарвис»")
        #expect(CompanionWake.hideTitle("Джарвис", hidden: true) == "Показать компаньона «Джарвис»")
        #expect(QuickToggle.companion.shortTitle(companion: "Джарвис") == "Джарвис")
        #expect(QuickToggle.companion.title(companion: "Джарвис") == "Джарвис на рабочем столе")
        #expect(QuickToggle.companion.hint(isOn: nil) == "Люмен на рабочем столе")
        #expect(QuickToggle.darkMode.shortTitle(companion: "Джарвис") == QuickToggle.darkMode.shortTitle)
    }

    /// `SpeechAnalyzer`'s results: final parts kept, the latest guess after them, a newer guess replacing the older.
    @Test func theTextOfARoundIsTheKeptPartsAndTheLatestGuess() {
        var transcript = CompanionWake.Transcript()
        #expect(transcript.take("Люм", final: false) == "Люм")
        #expect(transcript.take("Люмен", final: false) == "Люмен")
        #expect(transcript.take("Люмен,", final: true) == "Люмен,")
        #expect(transcript.take(" сколько", final: false) == "Люмен, сколько")
        #expect(transcript.take(" сколько осталось", final: false) == "Люмен, сколько осталось")
        #expect(CompanionWake.phrase(after: "Люмен", in: transcript.take("сколько осталось лимита", final: true)) == "сколько осталось лимита")
        #expect(transcript.take("", final: false) == "Люмен, сколько осталось лимита")
    }

    /// The microphone's 48 kHz float frames become the recognizer's 16 kHz 16-bit mono, a third as many in the stream.
    @Test func microphoneBuffersAreConvertedForTheRecognizer() throws {
        let input = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let wanted = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        for channel in 0..<2 {
            for frame in 0..<4_800 { buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) / 48_000 * 2 * .pi * 440)) * 0.5 }
        }
        let converter = try #require(AVAudioConverter(from: input, to: wanted))
        let out = try #require(WakeAudio.convert(buffer, with: converter))
        // The resampler holds back a few frames at the start (its priming); from then on a third of each buffer.
        let next = try #require(WakeAudio.convert(buffer, with: converter))
        #expect(out.format == wanted)
        #expect((1_200...1_600).contains(out.frameLength), "\(out.frameLength)")
        #expect((1_580...1_620).contains(next.frameLength), "\(next.frameLength)")
        let samples = UnsafeBufferPointer(start: out.int16ChannelData![0], count: Int(out.frameLength))
        #expect(samples.contains { abs(Int($0)) > 8_000 }, "the tone is still there")
        #expect(WakeAudio.convert(buffer, with: try #require(AVAudioConverter(from: input, to: input))) === buffer)
    }

    /// A Mac with no microphone reports 0 Hz or no channels: the tap is not installed (it would raise an Objective-C
    /// exception, and the app crashed seconds later).
    @Test func noMicrophoneMeansNoTap() throws {
        #expect(WakeAudio.usable(sampleRate: 48_000, channels: 1))
        #expect(!WakeAudio.usable(sampleRate: 0, channels: 1))
        #expect(!WakeAudio.usable(sampleRate: 48_000, channels: 0))
        #expect(!WakeAudio.usable(sampleRate: .nan, channels: 2))
        #expect(WakeAudio.usable(try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))))
    }

    @Test func aNameOfTwoOrThreeSyllables() {
        #expect(CompanionWake.warning(for: "Люмен") == nil)
        #expect(CompanionWake.warning(for: "Lumen") == nil)
        #expect(CompanionWake.warning(for: "ルーメン") == nil)
        #expect(CompanionWake.warning(for: "루멘") == nil)
        #expect(CompanionWake.warning(for: "Бо") != nil, "one syllable wakes up from conversation")
        #expect(CompanionWake.warning(for: "Аристотелиан") != nil)
        #expect(CompanionWake.warning(for: "لومن") == nil, "a script it cannot count: no warning")
        #expect(CompanionWake.syllables("Люмен") == 2)
    }

    @Test func theNameAndItsSwitchDefaults() throws {
        #expect(CompanionWake.name(nil) == CompanionWake.name("   "))
        #expect(CompanionWake.name(" Джарвис ") == "Джарвис")
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false}"#.utf8))
        #expect(old.name == nil && !old.answersToName)
        var settings = CompanionSettings()
        settings.name = "Джарвис"
        settings.answersToName = true
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back == settings && back.displayName == "Джарвис")
    }
}
