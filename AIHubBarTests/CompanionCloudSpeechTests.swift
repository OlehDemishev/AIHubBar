import Foundation
import Testing
@testable import AIHubBar

struct CompanionCloudSpeechTests {
    @Test func theRequestAsksForMP3InTheChosenVoice() throws {
        let request = try #require(CompanionCloudSpeech.request(text: "Привет.", voice: "cedar", baseURL: "https://api.openai.com/v1/", key: "sk-test-123456"))
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/speech")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-123456")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        #expect(body["model"] == "gpt-4o-mini-tts")
        #expect(body["voice"] == "cedar")
        #expect(body["input"] == "Привет.")
        #expect(body["response_format"] == "mp3")
        #expect(body["instructions"]?.isEmpty == false)
    }

    @Test func anUnknownVoiceIsTheDefaultAndPlainHTTPIsRefused() throws {
        let request = try #require(CompanionCloudSpeech.request(text: "Hi", voice: "dragon", baseURL: "https://api.openai.com/v1", key: "sk-test-123456"))
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        #expect(body["voice"] == CompanionCloudSpeech.defaultVoice)
        #expect(CompanionCloudSpeech.request(text: "Hi", voice: "marin", baseURL: "http://example.com/v1", key: "sk-test-123456") == nil,
                "the key never goes over plain HTTP")
    }

    @Test func theLogGetsOpenAIsMessageButNotTheBody() {
        let body = Data(#"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error"}}"#.utf8)
        #expect(CompanionCloudSpeech.failure(status: 401, body: body) == "HTTP 401: Incorrect API key provided")
        #expect(CompanionCloudSpeech.failure(status: 500, body: Data("oops".utf8)) == "HTTP 500")
    }

    @Test func macOSSpeaksUntilOpenAIIsPicked() throws {
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false}"#.utf8))
        #expect(old.voiceEngine == .system)
        #expect(old.openAIVoice == CompanionCloudSpeech.defaultVoice)
        let odd = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"voiceEngine":"robot","openAIVoice":"dragon"}"#.utf8))
        #expect(odd.voiceEngine == .system, "an engine from a newer version falls back to macOS")
        #expect(odd.openAIVoice == CompanionCloudSpeech.defaultVoice)
        var settings = CompanionSettings()
        settings.voiceEngine = .openai
        settings.openAIVoice = "coral"
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back.voiceEngine == .openai)
        #expect(back.openAIVoice == "coral")
    }

    // MARK: Gemini

    @Test func geminisRequestCarriesTheKeyInItsHeaderAndTheMannerApart() throws {
        let request = try #require(CompanionGeminiSpeech.request(text: "Привет.", voice: "Achird", key: "AIza-test-123456"))
        #expect(request.url?.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/models/\(CompanionGeminiSpeech.model):generateContent")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-test-123456")
        #expect(request.url?.query == nil, "the key never goes in the address")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        let part = try #require(((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])?.first)
        #expect(part["text"] as? String == "Привет.", "the words go as they are, the manner apart")
        #expect((part["speech_metadata"] as? [String: String])?["style"]?.isEmpty == false)
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["responseModalities"] as? [String] == ["AUDIO"])
        let voice = ((config["speechConfig"] as? [String: Any])?["voiceConfig"] as? [String: Any])?["prebuiltVoiceConfig"] as? [String: String]
        #expect(voice?["voiceName"] == "Achird")
        #expect(CompanionGeminiSpeech.voice("dragon") == CompanionGeminiSpeech.defaultVoice)
    }

    @Test func geminisWAVIsPlayedAsItCame() throws {
        let wav = CompanionGeminiSpeech.wav(pcm: Data([1, 0, 2, 0]), sampleRate: 24000)
        let body = try JSONSerialization.data(withJSONObject: [
            "candidates": [["content": ["parts": [["inlineData": ["mimeType": "audio/wav", "data": wav.base64EncodedString()]]]]]],
        ])
        #expect(CompanionGeminiSpeech.audio(from: body) == wav)
    }

    @Test func geminisBarePCMGetsAWAVHeaderAtItsRate() throws {
        let pcm = Data([1, 0, 2, 0, 3, 0])
        let body = try JSONSerialization.data(withJSONObject: [
            "candidates": [["content": ["parts": [
                ["text": "ignored"],
                ["inlineData": ["mimeType": "audio/L16;codec=pcm;rate=16000", "data": pcm.base64EncodedString()]],
            ]]]],
        ])
        let audio = try #require(CompanionGeminiSpeech.audio(from: body))
        #expect(audio.prefix(4) == Data("RIFF".utf8))
        #expect(audio.count == 44 + pcm.count)
        #expect(audio.suffix(pcm.count) == pcm)
        let rate = audio.subdata(in: 24..<28).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        #expect(rate == 16000)
        #expect(CompanionGeminiSpeech.sampleRate(nil) == 24000)
        #expect(CompanionGeminiSpeech.sampleRate("audio/L16;rate=abc") == 24000)
    }

    @Test func anAnswerWithoutAudioIsNoAudio() {
        #expect(CompanionGeminiSpeech.audio(from: Data(#"{"candidates":[{"content":{"parts":[{"text":"no"}]}}]}"#.utf8)) == nil)
        #expect(CompanionGeminiSpeech.audio(from: Data("oops".utf8)) == nil)
        let body = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)
        #expect(CompanionCloudSpeech.failure(status: 400, body: body) == "HTTP 400: API key not valid. Please pass a valid API key.")
    }

    @Test func geminisVoiceIsKept() throws {
        var settings = CompanionSettings()
        settings.voiceEngine = .gemini
        settings.geminiVoice = "Kore"
        let back = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(back.voiceEngine == .gemini)
        #expect(back.geminiVoice == "Kore")
        let odd = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"geminiVoice":"dragon"}"#.utf8))
        #expect(odd.geminiVoice == CompanionGeminiSpeech.defaultVoice)
    }

    @Test func aUsedUpDailyQuotaWaitsForMidnightInCalifornia() throws {
        let body = Data(#"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"41s"}]}}"#.utf8)
        // 01:46 in Berlin on 6 December is 16:46 on 5 December in California: the quota is back at its midnight, 09:00 here.
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-06T00:46:50Z"))
        let at = try #require(CompanionGeminiSpeech.retryAt(body: body, now: now))
        #expect(at == ISO8601DateFormatter().date(from: "2026-12-06T08:00:00Z"))
    }

    @Test func aShortRefusalWaitsAsLongAsGoogleAsks() throws {
        let body = Data(#"{"error":{"code":429,"details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"34s"}]}}"#.utf8)
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(CompanionGeminiSpeech.retryAt(body: body, now: now) == now + 34)
        #expect(CompanionGeminiSpeech.retryAt(body: Data("not json".utf8), now: now) == nil)
    }
}
