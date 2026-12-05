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
}
