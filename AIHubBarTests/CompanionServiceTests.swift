import Foundation
import Testing
@testable import AIHubBar

/// «Компаньон», stage 3 part 3 (SPEC-companion §5.2–5.3): who answers, which model, «Характер», «Подробнее», the spend.
struct CompanionServiceTests {
    @Test func whoAnswers() {
        #expect(CompanionTalk.route(.auto, claudeCode: true, keys: [.anthropic]) == .claudeCode)
        #expect(CompanionTalk.route(.auto, claudeCode: false, keys: [.anthropic]) == .anthropic)
        #expect(CompanionTalk.route(.auto, claudeCode: false, keys: [.openai]) == nil, "automatic never picks another service")
        #expect(CompanionTalk.route(.claudeCode, claudeCode: false, keys: [.anthropic]) == nil, "a chosen service is not swapped")
        #expect(CompanionTalk.route(.api(.anthropic), claudeCode: true, keys: [.anthropic]) == .anthropic)
        #expect(CompanionTalk.route(.api(.openai), claudeCode: true, keys: []) == nil)
        #expect(CompanionTalk.route(.api(.openai), claudeCode: true, keys: [.openai]) == .other(.openai))
        #expect(CompanionTalk.route(.api(.compatible), claudeCode: false, keys: []) == .other(.compatible), "a local server needs no key")
    }

    @Test func theSettingsKeepTheirChoice() throws {
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false}"#.utf8))
        #expect(old.service == .auto && old.model == .quick && old.character.isEmpty && old.voiceRate == 1)
        var settings = CompanionSettings()
        settings.service = .api(.openai)
        settings.model = .deep
        settings.character = "на «ты»"
        settings.voiceRate = 1.3
        let data = try JSONEncoder().encode(settings)
        #expect(String(decoding: data, as: UTF8.self).contains(#""service":"openai""#))
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: data) == settings)
        let odd = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"service":"skynet","model":"huge","voiceRate":9}"#.utf8))
        #expect(odd.service == .auto && odd.model == .quick && odd.voiceRate == 1.6, "unknown values fall back, the speed is clamped")
        #expect(!CompanionTalk.Service.api(.openai).choosesClaudeModel && CompanionTalk.Service.auto.choosesClaudeModel)
    }

    @Test func characterShapesTheToneNotTheRules() {
        let plain = CompanionTalk.prompt(question: "привет", history: [], work: nil, name: "Люмен", language: "Russian", nonce: "n")
        #expect(!plain.system.contains("manner they want"))
        #expect(plain.maxTokens == 2000 && plain.effort == "low")
        let long = String(repeating: "шути ", count: 300)
        let shaped = CompanionTalk.prompt(question: "привет", history: [], work: nil, name: "Люмен", language: "Russian", nonce: "n",
                                          character: long)
        #expect(shaped.system.contains("the rules above still hold"))
        #expect(shaped.system.count < plain.system.count + CompanionTalk.longestCharacter + 200, "the person's text is cut")
        #expect(shaped.system.hasPrefix(plain.system), "it comes after the rules")
    }

    @Test func moreAsksABiggerModelForALongerAnswer() {
        let detailed = CompanionTalk.prompt(question: "почему?", history: [], work: nil, name: "Люмен", language: "Russian", nonce: "n",
                                            detailed: true)
        #expect(detailed.maxTokens > 2000 && detailed.effort == "medium" && detailed.system.contains("in detail"))
        #expect(CompanionTalk.Model.quick.bigger == .balanced && CompanionTalk.Model.deep.bigger == .deep)
        #expect(CompanionTalk.Model.quick.id == "claude-haiku-5-5")
    }

    @Test func otherServicesGetTheInstructionsApart() throws {
        let openai = try #require(APIClient.request(.openai, baseURL: "https://api.openai.com/v1", key: "k", model: "m", prompt: "q",
                                                    system: "rules", maxTokens: 2000))
        let body = try #require(JSONSerialization.jsonObject(with: openai.httpBody ?? Data()) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.first == ["role": "system", "content": "rules"] && messages.last == ["role": "user", "content": "q"])
        let anthropic = try #require(APIClient.request(.anthropic, baseURL: "https://api.anthropic.com/v1", key: "k", model: "m", prompt: "q",
                                                       system: "rules", maxTokens: 2000))
        let anthropicBody = try #require(JSONSerialization.jsonObject(with: anthropic.httpBody ?? Data()) as? [String: Any])
        #expect(anthropicBody["system"] as? String == "rules" && anthropicBody["max_tokens"] as? Int == 2000)
        #expect((anthropicBody["messages"] as? [[String: String]])?.count == 1)
    }

    @Test func theGlowIsOnUntilSwitchedOff() throws {
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false}"#.utf8))
        #expect(old.glows, "settings from before the switch keep the glow")
        var settings = CompanionSettings()
        settings.glows = false
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings)).glows == false)
    }

    @Test func theFigureIsTheGlyphUntilChosen() throws {
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"hidden":false}"#.utf8))
        #expect(old.figure == .glyph, "settings from before the choice keep the star")
        let unknown = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"figure":"dragon"}"#.utf8))
        #expect(unknown.figure == .glyph, "a figure from a newer version falls back to the star")
        var settings = CompanionSettings()
        settings.figure = .robot
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings)).figure == .robot)
        #expect(Set(CompanionFigure.allCases.map(\.title)).count == CompanionFigure.allCases.count)
    }

    @Test func theCompanionsSpendIsItsOwn() throws {
        let old = try JSONDecoder().decode(SpendRecord.self, from: Data(#"{"date":0,"provider":"anthropic","model":"m","inputTokens":1,"outputTokens":2}"#.utf8))
        #expect(old.source == nil)
        let record = SpendRecord(date: .now, provider: .openai, model: "m", inputTokens: 1, outputTokens: 2, source: SpendRecord.companion)
        #expect(try JSONDecoder().decode(SpendRecord.self, from: JSONEncoder().encode(record)) == record)
    }

    @Test func anotherServicesAnswerIsReadAsItIsWritten() throws {
        var tally = APIClient.StreamTally()
        let lines = [": keep-alive", "", #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#,
                     #"data: {"choices":[{"delta":{"content":"{\"answer\": \"При"}}]}"#,
                     #"data:{"choices":[{"delta":{"content":"вет\"}"}}]}"#,
                     #"data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":9}}"#, "data: [DONE]"]
        var grew: [Bool] = []
        for line in lines { grew.append(tally.read(line)) }
        #expect(grew == [false, false, false, true, true, false, false])
        #expect(tally.reply == APIClient.Reply(text: #"{"answer": "Привет"}"#, inputTokens: 120, outputTokens: 9))
        #expect(CompanionStream.answer(soFar: tally.text) == "Привет")
        var failed = APIClient.StreamTally()
        let none = failed.read(#"data: {"error":{"message":"overloaded"}}"#)
        #expect(!none && failed.error == "overloaded")
        // The request asks for a stream with the usage in its last piece; the rest of the body is untouched.
        let plain = try #require(APIClient.request(.openai, baseURL: "https://api.openai.com/v1", key: "k", model: "m", prompt: "p", system: "s"))
        let data = try #require(APIClient.streaming(plain).httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["stream"] as? Bool == true && (body["stream_options"] as? [String: Bool]) == ["include_usage": true])
        #expect(body["model"] as? String == "m" && (body["messages"] as? [[String: String]])?.count == 2)
    }

    @Test func requestsAndWaitsOnlyAtTheCompanion() throws {
        var settings = CompanionSettings()
        #expect(!settings.replaces(.request, islandOn: false, seen: true), "off until switched on")
        settings.replacesNotifications = true
        #expect(settings.replaces(.request, islandOn: false, seen: true) && settings.replaces(.waiting, islandOn: false, seen: true))
        #expect(!settings.replaces(.request, islandOn: false, seen: false), "hidden, locked or asleep: the notification comes")
        #expect(!settings.replaces(.done, islandOn: false, seen: true), "only requests and waits")
        settings.events = [.done]
        #expect(!settings.replaces(.request, islandOn: false, seen: true), "a kind it does not show is not kept back")
        let kept = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(settings))
        #expect(kept.replacesNotifications)
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: Data("{}".utf8)).replacesNotifications == false)
    }
}
