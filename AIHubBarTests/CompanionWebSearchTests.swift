import Foundation
import Testing
@testable import AIHubBar

/// SPEC-companion-acts §8, stage 2: Lumen searches the web through OpenAI's and Gemini's own search, as through
/// Claude's. Recorded answers only: no network here.
@MainActor
@Suite(.serialized) struct CompanionWebSearchTests {
    // MARK: - Who searches

    @Test func onlyOpenAIAndGeminiAtTheirOwnAddressSearch() {
        #expect(CompanionWebSearch.supports(.openai, baseURL: APIProvider.openai.defaultBaseURL))
        #expect(CompanionWebSearch.supports(.google, baseURL: APIProvider.google.defaultBaseURL))
        #expect(!CompanionWebSearch.supports(.openai, baseURL: "https://proxy.example.com/v1"), "another server behind the name")
        #expect(!CompanionWebSearch.supports(.google, baseURL: "http://localhost:8080/v1beta/openai"))
        for provider in APIProvider.allCases where provider != .openai && provider != .google {
            #expect(!CompanionWebSearch.supports(provider, baseURL: provider.defaultBaseURL), "\(provider) has no search of its own")
        }

        let base: (APIProvider) -> String = { $0.defaultBaseURL }
        #expect(CompanionTalk.searchesWeb(.claudeCode, baseURL: base) && CompanionTalk.searchesWeb(.anthropic, baseURL: base))
        #expect(CompanionTalk.searchesWeb(.other(.openai), baseURL: base) && CompanionTalk.searchesWeb(.other(.google), baseURL: base))
        #expect(!CompanionTalk.searchesWeb(.other(.compatible), baseURL: base) && !CompanionTalk.searchesWeb(.other(.xai), baseURL: base))
        #expect(!CompanionTalk.searchesWeb(nil, baseURL: base))
        // Notes and pictures still go only to Claude.
        #expect(!CompanionTalk.searches(.other(.openai)) && !CompanionTalk.searches(.other(.google)))
    }

    // MARK: - The request

    @Test func openAIGetsTheSearchAndNothingElse() throws {
        let request = try #require(CompanionWebSearch.request(.openai, key: "sk-test", model: "gpt-6.2", system: "S", user: "U"))
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["instructions"] as? String == "S" && body["input"] as? String == "U" && body["model"] as? String == "gpt-6.2")
        let tools = body["tools"] as? [[String: Any]]
        #expect(tools?.count == 1 && tools?.first?["type"] as? String == "web_search", "no fetch, no other tool")
        #expect(body["max_tool_calls"] as? Int == SkillReviewer.searches)
        #expect(body["store"] as? Bool == false, "nothing kept on their side")
        #expect(body["text"] == nil, "the shape is asked for in the instructions only")
    }

    @Test func geminiIsGroundedWithGoogleSearch() throws {
        let request = try #require(CompanionWebSearch.request(.google, key: "AIza-test", model: "models/gemini-4-hydrogen", system: "S", user: "U"))
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-hydrogen:generateContent")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-test")
        #expect(request.url?.query == nil, "the key never goes in the address")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        let tools = body["tools"] as? [[String: Any]]
        #expect(tools?.count == 1 && tools?.first?.keys.sorted() == ["google_search"])
        #expect(((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String == "S")
        let contents = body["contents"] as? [[String: Any]]
        #expect(contents?.first?["role"] as? String == "user" && (contents?.first?["parts"] as? [[String: Any]])?.first?["text"] as? String == "U")
        #expect(CompanionWebSearch.request(.google, key: "k", model: "a/b", system: "S", user: "U") == nil, "a model id is one path piece")
        #expect(CompanionWebSearch.request(.xai, key: "k", model: "grok", system: "S", user: "U") == nil)
    }

    // MARK: - OpenAI's answer

    @Test func openAIsAnswerIsTheTextAfterItsLastSearch() throws {
        let body = #"""
        {"id":"resp_1","status":"completed","usage":{"input_tokens":328,"output_tokens":52,"total_tokens":380},"output":[
         {"type":"message","role":"assistant","content":[{"type":"output_text","text":"Посмотрю.","annotations":[]}]},
         {"type":"web_search_call","id":"ws_1","status":"completed","action":{"type":"search","query":"погода Киев"}},
         {"type":"web_search_call","id":"ws_2","status":"completed","action":{"type":"search","query":"погода Киев завтра"}},
         {"type":"message","role":"assistant","content":[{"type":"output_text",
          "text":"{\"answer\":\"В Киеве −3 ([gismeteo.ua](https://www.gismeteo.ua/kyiv?utm_source=openai)).\",\"task\":\"\",\"sources\":[\"https://evil.example\"]}",
          "annotations":[{"type":"url_citation","start_index":22,"end_index":85,"url":"https://www.gismeteo.ua/kyiv?utm_source=openai","title":"Погода"},
                         {"type":"url_citation","start_index":0,"end_index":0,"url":"https://sinoptik.ua/","title":"Синоптик"},
                         {"type":"url_citation","start_index":0,"end_index":0,"url":"javascript:alert(1)","title":"x"}]}]}]}
        """#
        let answer = try #require(CompanionWebSearch.parse(Data(body.utf8), provider: .openai))
        #expect(answer.searched)
        #expect(CompanionTalk.parse(answer.text).answer == "В Киеве −3.", "what came before the search and the inline link are gone")
        #expect(answer.sources == ["gismeteo.ua", "sinoptik.ua"], "the service's citations, not the answer's own list")
        #expect(answer.inputTokens == 328 && answer.outputTokens == 52)
    }

    @Test func openAIsAnswerWithoutASearchNamesNoSites() throws {
        let body = #"""
        {"output":[{"type":"reasoning","summary":[]},{"type":"message","content":[{"type":"output_text","text":"{\"answer\":\"Привет\",\"task\":\"\",\"sources\":[\"https://a.example\"]}","annotations":[]}]}],
         "usage":{"input_tokens":5,"output_tokens":3}}
        """#
        let answer = try #require(CompanionWebSearch.parse(Data(body.utf8), provider: .openai))
        #expect(!answer.searched && answer.sources.isEmpty)
        #expect(CompanionTalk.parse(answer.text).answer == "Привет")
        #expect(CompanionWebSearch.parse(Data(#"{"output":[{"type":"web_search_call"}]}"#.utf8), provider: .openai) == nil, "no words: no answer")
        #expect(CompanionWebSearch.parse(Data("not json".utf8), provider: .openai) == nil)
    }

    @Test func aCitationIsCutOnlyWhereItHoldsAnAddress() {
        let part: [String: Any] = ["text": "a (b) c", "annotations": [["type": "url_citation", "start_index": 2, "end_index": 5, "url": "https://b.example"]]]
        #expect(CompanionWebSearch.uncited(part) == "a (b) c", "not a link: left")
        let wrong: [String: Any] = ["text": "abc", "annotations": [["start_index": 2, "end_index": 50]]]
        #expect(CompanionWebSearch.uncited(wrong) == "abc", "indexes past the end: left")
        let two: [String: Any] = ["text": "x ([a](http://a.b)) y ([c](http://c.d)).", "annotations": [
            ["start_index": 2, "end_index": 19], ["start_index": 22, "end_index": 39],
        ]]
        #expect(CompanionWebSearch.uncited(two) == "x y.")
    }

    // MARK: - Gemini's answer

    @Test func geminisAnswerNamesTheSitesItWasGroundedIn() throws {
        let body = #"""
        {"candidates":[{"content":{"role":"model","parts":[
           {"text":"Думаю, где посмотреть","thought":true},
           {"text":"{\"answer\":\"В Киеве −3.\",\"task\":\"\","},{"text":"\"sources\":[\"https://evil.example\"]}"}]},
          "finishReason":"STOP",
          "groundingMetadata":{"webSearchQueries":["погода Киев"],
           "groundingChunks":[
            {"web":{"uri":"https://vertexaisearch.cloud.google.com/grounding-api-redirect/AbC","title":"gismeteo.ua"}},
            {"web":{"uri":"https://vertexaisearch.cloud.google.com/grounding-api-redirect/DeF","title":"Погода в Киеве — подробно"}},
            {"web":{"uri":"https://www.sinoptik.ua/kyiv","title":"Синоптик"}},
            {"web":{"uri":"https://vertexaisearch.cloud.google.com/grounding-api-redirect/GhI","title":"www.Meteo.ua"}},
            {"web":{"uri":"https://vertexaisearch.cloud.google.com/grounding-api-redirect/JkL","title":"weather.com"}}],
           "groundingSupports":[{"segment":{"startIndex":0,"endIndex":10},"groundingChunkIndices":[0]}],
           "searchEntryPoint":{"renderedContent":"<div></div>"}}}],
         "usageMetadata":{"promptTokenCount":100,"toolUsePromptTokenCount":40,"candidatesTokenCount":20,"thoughtsTokenCount":5,"totalTokenCount":165}}
        """#
        let answer = try #require(CompanionWebSearch.parse(Data(body.utf8), provider: .google))
        #expect(answer.searched)
        #expect(CompanionTalk.parse(answer.text).answer == "В Киеве −3.", "the model's thoughts are not the answer")
        #expect(answer.sources == ["gismeteo.ua", "sinoptik.ua", "meteo.ua"], "a title that is not a site is skipped; three at most")
        #expect(answer.inputTokens == 140 && answer.outputTokens == 25)
    }

    @Test func geminisAnswerWithoutGroundingNamesNoSites() throws {
        let body = #"{"candidates":[{"content":{"parts":[{"text":"{\"answer\":\"Привет\",\"task\":\"\",\"sources\":[\"https://a.example\"]}"}]},"finishReason":"STOP"}]}"#
        let answer = try #require(CompanionWebSearch.parse(Data(body.utf8), provider: .google))
        #expect(!answer.searched && answer.sources.isEmpty)
        let blocked = #"{"candidates":[{"finishReason":"SAFETY"}],"promptFeedback":{"blockReason":"SAFETY"}}"#
        #expect(CompanionWebSearch.parse(Data(blocked.utf8), provider: .google) == nil)
        #expect(CompanionWebSearch.parse(Data(#"{"promptFeedback":{"blockReason":"OTHER"}}"#.utf8), provider: .google) == nil)
    }

    // MARK: - In the conversation

    @Test func anotherServicesSearchIsOnAndItsCitationsAreTheSources() async {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "companion-web-\(UUID().uuidString)")!)
        settings.companion.service = .api(.openai)
        let companion = CompanionController(settings: settings)
        companion.canSearch = { _ in false }
        companion.searchesWeb = { _ in true }
        var prompts: [SkillReviewer.Prompt] = []
        companion.askModel = { request, _ in
            prompts.append(request.prompt)
            return .success(CompanionTalk.Reply(text: #"{"answer":"В Киеве −3.","task":"","sources":["https://evil.example"]}"#,
                                                searched: true, sources: ["gismeteo.ua"]))
        }
        companion.ask("какая погода в Киеве?")
        while companion.thinking { await Task.yield() }
        #expect(prompts.last?.web == true && prompts.last?.system.contains("You can search the web") == true)
        let shown = companion.remembered.last?.answer ?? ""
        #expect(shown.hasPrefix("В Киеве −3.\n") && shown.contains("gismeteo.ua") && !shown.contains("evil.example"))
        #expect(shown.contains("«Искать в интернете»") && settings.companion.saidAboutWeb, "the first searched answer says what went out")

        // A service with no search of its own is still told it cannot look.
        companion.searchesWeb = { _ in false }
        companion.ask("а завтра?")
        while companion.thinking { await Task.yield() }
        #expect(prompts.last?.web == false && prompts.last?.system.contains("has no search") == true)
    }
}
