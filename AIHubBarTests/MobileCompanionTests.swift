import Foundation
import Testing
@testable import AIHubBar

/// Lumen on the phone (protocol README «The companion»): the `hub` row, a question answered in pieces, its OpenAI
/// voice in parts — through `MobileAppState.stream` with a stand-in companion.
@MainActor
struct MobileCompanionTests {
    typealias Mac = MobileJournalTests.Mac

    /// What `stream` handed out before its last message.
    actor Parts {
        var all: [(Mobile.MessageType, Mobile.JSON)] = []
        func add(_ t: Mobile.MessageType, _ body: Mobile.JSONOut) throws {
            all.append((t, try Mobile.parseJSON(body.bytes)))
        }
    }

    /// A question held until the test lets it go, so a second one finds the first still answered.
    @MainActor
    final class Gate {
        var waiting: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { waiting = $0 } }
        func open() { waiting?.resume(); waiting = nil }
    }

    private func side(voice: String = "system", answers: Bool = true, gate: Gate? = nil,
                      outcome: Mobile.CompanionOutcome = .answered(text: "Две сессии идут, одна ждёт вас.", task: nil),
                      audio: Result<Data, CompanionTalk.Refusal> = .success(Data())) -> Mobile.CompanionSide {
        Mobile.CompanionSide(
            row: { Mobile.CompanionRow(name: "Нова", figure: "robot", answers: answers, voice: voice) },
            ask: { _, part in
                part("Две сессии")
                if let gate { await gate.wait() }
                return outcome
            },
            speech: { _ in audio })
    }

    private func stream(_ mac: Mac, _ command: Mobile.HubCommand, from record: Mobile.PairingRecord = Mac.phone,
                        parts: Parts = Parts()) async throws -> (Mobile.MessageType, Mobile.JSON) {
        let last = await mac.state.stream(command, from: record) { t, body in try? await parts.add(t, body) }
        return (last.0, try Mobile.parseJSON(last.1.bytes))
    }

    private static let question = Mobile.CompanionAsk(text: "Сколько осталось лимита?", history: [], detailed: false, voice: true)

    @Test func theHubRowCarriesTheCompanionOrNull() throws {
        let mac = Mac()
        defer { mac.cleanUp() }
        func companion() throws -> Mobile.JSON? {
            let hub = try #require(mac.state.collections()["hub"]?.first)
            return try Mobile.parseJSON(hub.value.bytes).object?["companion"]
        }
        #expect(try companion() == .null)
        mac.state.companion = side(voice: "openai")
        let row = try #require(try companion()?.object)
        #expect(row["name"] == .string("Нова") && row["figure"] == .string("robot"))
        #expect(row["answers"] == .bool(true) && row["voice"] == .string("openai"))
    }

    @Test func aQuestionIsAnsweredInPiecesAndWrittenWithoutItsText() async throws {
        let mac = Mac()
        defer { mac.cleanUp() }
        mac.state.companion = side(outcome: .answered(text: "Две сессии идут, одна ждёт вас.", task: "Проверь тесты"))
        let parts = Parts()
        let (t, body) = try await stream(mac, .companionAsk(Self.question), parts: parts)
        #expect(t == .companionAnswer)
        let last = try #require(body.object)
        #expect(last["done"] == .bool(true) && last["text"] == .string("Две сессии идут, одна ждёт вас."))
        #expect(last["task"]?.object?["text"] == .string("Проверь тесты"))
        // The piece goes out from its own task: give it a moment.
        for _ in 0..<50 where await parts.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let piece = try #require(await parts.all.first)
        #expect(piece.0 == .companionAnswer && piece.1.object?["done"] == .bool(false) && piece.1.object?["text"] == .string("Две сессии"))
        #expect(mac.lines == ["Mobile: the companion asked by voice from «iPhone Олега»"])
        #expect(!mac.lines.joined().contains("лимит"))
    }

    @Test func aSecondQuestionWhileOneIsAnsweredIsBusy() async throws {
        let mac = Mac()
        defer { mac.cleanUp() }
        let gate = Gate()
        mac.state.companion = side(gate: gate)
        let first = Task { try await stream(mac, .companionAsk(Self.question)) }
        while gate.waiting == nil { await Task.yield() }
        let (_, busy) = try await stream(mac, .companionAsk(Self.question))
        #expect(busy.object?["done"] == .bool(true) && busy.object?["error"]?.object?["code"] == .string("busy"))
        // Another device is not kept waiting by this one's question.
        mac.state.companion = side()
        let (_, other) = try await stream(mac, .companionAsk(Self.question), from: Mac.computer)
        #expect(other.object?["error"] == nil)
        gate.open()
        let (_, answered) = try await first.value
        #expect(answered.object?["done"] == .bool(true) && answered.object?["error"] == nil)
    }

    @Test func refusalsGoBackAsTheMacsCodes() async throws {
        let mac = Mac()
        defer { mac.cleanUp() }
        let (t, none) = try await stream(mac, .companionAsk(Self.question))
        #expect(t == .reply && none.object?["error"]?.object?["code"] == .string("not_allowed"))
        mac.state.companion = side(answers: false)
        #expect(try await stream(mac, .companionAsk(Self.question)).0 == .reply)
        mac.state.companion = side(outcome: .refused(code: "nobody"))
        let (_, nobody) = try await stream(mac, .companionAsk(Self.question))
        #expect(nobody.object?["error"]?.object?["code"] == .string("nobody") && nobody.object?["text"] == .string(""))
        mac.state.companion = side(outcome: .refused(code: "The operation couldn’t be completed."))
        let (_, words) = try await stream(mac, .companionAsk(Self.question))
        #expect(words.object?["error"]?.object?["code"] == .string("failed"))
    }

    @Test func theOpenAIVoiceComesInPartsOnlyWhenTheMacSpeaksWithIt() async throws {
        let mac = Mac()
        defer { mac.cleanUp() }
        mac.state.companion = side(voice: "system")
        #expect(try await stream(mac, .companionSpeech(text: "Привет")).0 == .reply)
        mac.state.companion = side(voice: "openai", audio: .success(Data(repeating: 7, count: 100_000)))
        let parts = Parts()
        let (t, last) = try await stream(mac, .companionSpeech(text: "Привет"), parts: parts)
        #expect(t == .companionAudio && last.object?["done"] == .bool(true) && last.object?["n"] == .number(2))
        let early = await parts.all
        #expect(early.map { $0.1.object?["n"] } == [.number(0), .number(1)])
        let decoded = try (early.map(\.1) + [last]).map { part -> Data in
            try #require(Data(base64Encoded: part.object?["data"]?.string ?? ""))
        }
        #expect(decoded.map(\.count) == [44_000, 44_000, 12_000])
        mac.state.companion = side(voice: "openai", audio: .failure(.init(code: "no_key")))
        let (_, refused) = try await stream(mac, .companionSpeech(text: "Привет"))
        #expect(refused.object?["done"] == .bool(true) && refused.object?["error"]?.object?["code"] == .string("no_key"))
    }

    @Test func anAnswerFitsAFrameCutAtASentence() {
        let sentence = "Это одно предложение ответа. "
        let long = String(repeating: sentence, count: 2000)
        let cut = Mobile.companionText(long)
        #expect(cut.utf8.count <= Mobile.companionAnswerBytes && cut.hasSuffix("."))
        #expect(Mobile.companionText("Коротко.") == "Коротко.")
        #expect(Mobile.companionAudioParts(Data()) == [""])
    }

    @Test func thePhonesConversationKeepsWhatTheMacRemembers() {
        let history = (0..<6).map { Mobile.CompanionAsk.Exchange(q: "q\($0)", a: "a\($0)") }
        let kept = Mobile.companionHistory(history)
        #expect(kept.map(\.question) == ["q0", "q1", "q2", "q3", "q4", "q5"])
        #expect(kept.allSatisfy { $0.task == nil })
    }

    @Test func messagesAreReadAsTheSchemaSays() throws {
        func command(_ t: String, _ b: String) throws -> Mobile.HubCommand {
            let json = #"{"v":1,"t":"\#(t)","id":"\#(String(repeating: "ab", count: 16))","re":null,"at":1764420000,"b":\#(b)}"#
            guard case .known(let message) = try Mobile.parseMessage(Array(json.utf8)) else { throw Mobile.Refusal.shape }
            return try Mobile.hubCommand(message)
        }
        guard case let .companionAsk(ask) = try command("companion.ask", #"{"text":"Что нового?","history":[{"q":"a","a":"b"}],"detailed":true}"#) else {
            Issue.record("not companion.ask")
            return
        }
        #expect(ask.text == "Что нового?" && ask.history == [.init(q: "a", a: "b")] && ask.detailed && !ask.voice)
        #expect(throws: Mobile.Refusal.shape) { try command("companion.ask", #"{"text":"?","history":[{"q":"a"}]}"#) }
        #expect(throws: Mobile.Refusal.shape) { try command("companion.speech", #"{"text":""}"#) }
        guard case .companionSpeech(let text) = try command("companion.speech", #"{"text":"Привет"}"#) else {
            Issue.record("not companion.speech")
            return
        }
        #expect(text == "Привет")
    }
}
