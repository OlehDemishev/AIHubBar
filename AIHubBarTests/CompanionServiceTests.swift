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
}
