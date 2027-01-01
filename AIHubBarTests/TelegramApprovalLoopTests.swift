import Foundation
import Testing
@testable import AIHubBar

/// The approvals bot's rounds when Telegram says no: a refused token isn't asked with again every 2 s (seen 2026-12-31,
/// 135 lines of HTTP 401 per pending request in the log), and the person is told once. Telegram is a fake here.
@MainActor
struct TelegramApprovalLoopTests {
    @MainActor
    final class Fake {
        let settings: AppSettings
        let sessions: SessionStore
        let approvals: TelegramApprovals
        var methods: [String] = []
        var codes: [String: Int] = [:]
        var told = 0

        init() {
            let name = "telegram-approvals-\(UUID().uuidString)"
            settings = AppSettings(defaults: UserDefaults(suiteName: name)!)
            settings.telegramApprovals = true
            settings.telegramChatID = "42"
            let folder = FileManager.default.temporaryDirectory.appending(path: name)
            sessions = SessionStore(directory: folder.appending(path: "sessions"), approvalsDirectory: folder.appending(path: "approvals"))
            approvals = TelegramApprovals(settings: settings, sessions: sessions)
            approvals.token = "not-a-token"
            approvals.tellRefused = { [self] in told += 1 }
            approvals.transport = { [self] method, _ in
                methods.append(method)
                let code = codes[method] ?? 200
                guard code == 200 else { return (code, nil) }
                let result = switch method {
                case "getUpdates": "[]"
                case "getMe": #"{"username":"test_bot"}"#
                default: #"{"message_id":7}"#
                }
                return (200, Data(#"{"ok":true,"result":\#(result)}"#.utf8))
            }
            add("req1")
        }

        func add(_ id: String) {
            sessions.approvals[id] = ApprovalRequest(id: id, sessionID: id, project: "Ambo", tool: "Bash", summary: "ls",
                                                     created: Date.now.timeIntervalSince1970, pid: nil)
        }

        func count(_ method: String) -> Int { methods.filter { $0 == method }.count }
    }

    @Test(arguments: [401, 404]) func aRefusedTokenIsNotAskedWithAgain(code: Int) async {
        let fake = Fake()
        fake.codes["sendMessage"] = code
        fake.add("req2")
        for second in 0..<60 { _ = await fake.approvals.tick(now: .now.addingTimeInterval(Double(second * 2))) }
        #expect(fake.methods == ["sendMessage"])
        #expect(fake.approvals.isRefused)
        #expect(fake.approvals.status == String(localized: "Telegram не принял токен"))
        #expect(fake.told == 1)
        // Much later it looks once more, and doesn't tell again.
        _ = await fake.approvals.tick(now: .now.addingTimeInterval(TelegramApprovals.refusedPause + 60))
        #expect(fake.count("sendMessage") == 2)
        #expect(fake.told == 1)
    }

    @Test func aPassedCheckStartsTheRequestsAgain() async {
        let fake = Fake()
        fake.codes["sendMessage"] = 401
        _ = await fake.approvals.tick()
        fake.codes = [:]
        await fake.approvals.check()
        #expect(!fake.approvals.isRefused)
        let before = fake.count("sendMessage")
        _ = await fake.approvals.tick()
        #expect(fake.count("sendMessage") == before + 1)
    }

    @Test func aMessageThatFailedWaitsBeforeTheNextTry() async {
        let fake = Fake()
        fake.codes["sendMessage"] = 400
        for second in 0..<10 { _ = await fake.approvals.tick(now: .now.addingTimeInterval(Double(second * 2))) }
        #expect(fake.count("sendMessage") == 1)
        #expect(!fake.approvals.isRefused)
        #expect(fake.told == 0)
        fake.codes = [:]
        _ = await fake.approvals.tick(now: .now.addingTimeInterval(TelegramApprovals.retryPause + 20))
        #expect(fake.count("sendMessage") == 2)
    }

    @Test func updatesThatCannotBeReadAreNotAskedForInALoop() async {
        let fake = Fake()
        fake.codes["getUpdates"] = 409
        for _ in 0..<10 { #expect(await fake.approvals.tick() >= 2) }
        #expect(fake.count("sendMessage") == 1)
        #expect(fake.count("getUpdates") == 1)
    }

    @Test func aWorkingBotReadsOn() async {
        let fake = Fake()
        #expect(await fake.approvals.tick() == 0.2)
        #expect(await fake.approvals.tick() == 0.2)
        #expect(fake.methods == ["sendMessage", "getUpdates", "getUpdates"])
    }
}
