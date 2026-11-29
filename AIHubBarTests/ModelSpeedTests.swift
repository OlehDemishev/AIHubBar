import Foundation
import Testing
import os
@testable import AIHubBar

/// «Время задачи» (`ModelSpeeds`): OpenRouter's lists read, the models matched, the time worked out, the store.
struct ModelSpeedTests {
    private func price(_ provider: APIProvider, _ model: String) -> ModelPrice {
        ModelPrice(provider: provider.rawValue, model: model, name: model, input: 1, output: 5, released: "2026-11-01")
    }

    @Test func modelsAreMatchedAcrossTheTwoLists() {
        let catalog = #"{"data": [{"id": "anthropic/claude-fable-5.2"}, {"id": "anthropic/claude-fable-5.2:batch"}, {"id": "minimax/minimax-m2.7"}, {"id": "x-ai/grok-4.6"}, {"id": "broken"}]}"#
        let models = [price(.anthropic, "claude-fable-5-2"), price(.anthropic, "claude-fable-5-2-20261109"), price(.minimax, "MiniMax-M2.7"),
                      price(.xai, "grok-4.6"), price(.openai, "gpt-9"), price(.compatible, "grok-4.6")]
        let slugs = ModelSpeedParser.slugs(for: models, openRouterModels: Data(catalog.utf8))
        #expect(slugs == ["anthropic/claude-fable-5-2": "anthropic/claude-fable-5.2", "anthropic/claude-fable-5-2-20261109": "anthropic/claude-fable-5.2",
                          "minimax/MiniMax-M2.7": "minimax/minimax-m2.7", "xai/grok-4.6": "x-ai/grok-4.6"])
        // Another author's model sold by the provider: found when that name has one author only.
        let resold = #"{"data": [{"id": "moonshotai/kimi-k3.1-pro"}, {"id": "z-ai/glm-5.3"}, {"id": "other/glm-5.3"}]}"#
        let found = ModelSpeedParser.slugs(for: [price(.qwen, "kimi-k3.1-pro"), price(.mistral, "zai-glm-5-3"), price(.qwen, "glm-5.3")], openRouterModels: Data(resold.utf8))
        #expect(found == ["qwen/kimi-k3.1-pro": "moonshotai/kimi-k3.1-pro"], "glm-5.3 has two authors: left out")
        var alias = price(.mistral, "ministral-3b-latest"); alias.name = "Ministral 3 3B (latest)"
        var dated = price(.mistral, "ministral-3b-2512"); dated.name = "Ministral 3 3B"
        let speed = ModelSpeed(tokensPerSecond: 90, latency: 0.3, ownProvider: true)
        #expect(ModelSpeedParser.withAliases(["mistral/ministral-3b-2512": speed], models: [alias, dated])["mistral/ministral-3b-latest"] == speed)
        #expect(ModelSpeedParser.normalized("Claude-Sonnet-4.5:batch") == "claude-sonnet-4-5")
        #expect(ModelSpeedParser.normalized("gpt-4o-2024-08-06") == "gpt-4o")
    }

    @Test func theOwnProvidersMediansElseTheOthers() throws {
        let endpoints = #"""
        {"data": {"endpoints": [
          {"provider_name": "Amazon Bedrock", "throughput_last_30m": {"p50": 47}, "latency_last_30m": {"p50": 983}},
          {"provider_name": "Anthropic", "throughput_last_30m": {"p50": 39, "p90": 28}, "latency_last_30m": {"p50": 837}},
          {"provider_name": "Azure", "throughput_last_30m": null, "latency_last_30m": null},
          {"provider_name": "Google", "throughput_last_30m": {"p50": 34}, "latency_last_30m": {"p50": 1303}}
        ]}}
        """#
        let own = try #require(ModelSpeedParser.speed(endpoints: Data(endpoints.utf8), host: "Anthropic"))
        #expect(own == ModelSpeed(tokensPerSecond: 39, latency: 0.837, ownProvider: true))
        let others = try #require(ModelSpeedParser.speed(endpoints: Data(endpoints.utf8), host: "DeepSeek"))
        #expect(others == ModelSpeed(tokensPerSecond: 39, latency: 0.983, ownProvider: false), "the median of the three hosts with figures")
        #expect(ModelSpeedParser.speed(endpoints: Data(#"{"data": {"endpoints": [{"provider_name": "A", "throughput_last_30m": null}]}}"#.utf8), host: "A") == nil)
        #expect(ModelSpeedParser.speed(endpoints: Data("{}".utf8), host: "A") == nil)
    }

    @Test func theTimeOfATask() {
        let speed = ModelSpeed(tokensPerSecond: 40, latency: 1, ownProvider: true)
        #expect(speed.seconds(output: 12_000, steps: 20) == 320)
        #expect(TaskSize.question.steps == 1 && TaskSize.task.steps == 20 && TaskSize.large.steps == 120)
        let rows = ModelPriceRow.rows([price(.anthropic, "a"), price(.openai, "b")], task: TaskSize.task.tokens, month: TaskTokens(), provider: nil, search: "",
                                      speeds: ["anthropic/a": speed], steps: TaskSize.task.steps)
        #expect(rows[0].taskSeconds == 320)
        #expect(rows[1].taskSeconds == .infinity && rows[1].speed == nil)
        #expect(ModelPriceRow.durationText(.infinity) == "—")
        #expect(ModelPriceRow.durationText(20.4).hasPrefix("≈ "))
    }

    @MainActor @Test func theStoreAsksOnlyWithAKeyAndSendsItOnlyToOpenRouter() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "speeds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let prices = #"{"anthropic": {"models": {"claude-x-1": {"name": "X", "tool_call": true, "cost": {"input": 3, "output": 15}, "modalities": {"output": ["text"]}, "release_date": "2026-11-01"}}}}"#
        let asked = OSAllocatedUnfairLock<[(String, String?)]>(initialState: [])
        let get: @Sendable (URL, String?) async throws -> Data = { url, key in
            asked.withLock { $0.append((url.absoluteString, key)) }
            if url == ModelSpeedParser.modelsURL { return Data(#"{"data": [{"id": "anthropic/claude-x-1"}]}"#.utf8) }
            return Data(#"{"data": {"endpoints": [{"provider_name": "Anthropic", "throughput_last_30m": {"p50": 50}, "latency_last_30m": {"p50": 500}}]}}"#.utf8)
        }
        let without = ModelPriceStore(fileURL: dir.appending(path: "p1.json"), fetch: { Data(prices.utf8) }, speedFileURL: dir.appending(path: "s1.json"),
                                      speedKey: { nil }, get: get)
        await without.refreshIfStale()
        #expect(without.list?.models.count == 1, "\(String(describing: without.failure))")
        #expect(without.hasSpeedKey == false)
        #expect(without.speeds == nil)
        #expect(asked.withLock { $0.isEmpty })

        let with = ModelPriceStore(fileURL: dir.appending(path: "p2.json"), fetch: { Data(prices.utf8) }, speedFileURL: dir.appending(path: "s2.json"),
                                   speedKey: { "sk-or-test" }, get: get)
        await with.refreshIfStale()
        #expect(with.speeds?.speeds["anthropic/claude-x-1"] == ModelSpeed(tokensPerSecond: 50, latency: 0.5, ownProvider: true))
        #expect(asked.withLock { $0.map(\.0) } == [ModelSpeedParser.modelsURL.absoluteString, "https://openrouter.ai/api/v1/models/anthropic/claude-x-1/endpoints"])
        #expect(asked.withLock { $0.map(\.1) } == [nil, "sk-or-test"], "the public list goes without the key")
        // Kept on disk for the next launch.
        let again = ModelPriceStore(fileURL: dir.appending(path: "p2.json"), speedFileURL: dir.appending(path: "s2.json"), speedKey: { nil }, get: get)
        #expect(again.speeds?.speeds == with.speeds?.speeds, "the date is kept to the second")
    }
}
