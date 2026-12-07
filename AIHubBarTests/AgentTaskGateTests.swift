import Foundation
import Testing
@testable import AIHubBar

/// A task an agent starts through MCP is shown to the person first (Oleh, 2026-12-02).
struct AgentTaskGateTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-tasks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `answered`: somebody answers, so the window is long — on a busy Mac the answer must not lose a race with a
    /// short window's end (this failed once that way, 2026-12-06). With nobody to answer the window stays short.
    private func pass(_ check: AgentTaskCheck, in dir: URL, task: String = "Run the tests", answered: Bool = false) async -> AgentTaskFiles.Outcome {
        let window: TimeInterval = answered ? 20 : 0.6
        return await AgentTaskFiles.pass(computer: "Air", project: "ClaudePult", task: task, check: check, in: dir,
                                         cancelSeconds: window, askSeconds: window, poll: .milliseconds(20))
    }

    /// Answers the first request that appears, as the app does on a button.
    private func answer(_ allow: Bool, in dir: URL) -> Task<AgentTaskRequest?, Never> {
        Task {
            for _ in 0..<1500 {
                if let request = AgentTaskFiles.requests(in: dir).first {
                    AgentTaskFiles.decide(request.id, allow: allow, in: dir)
                    return request
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return nil
        }
    }

    @Test func withoutACheckOrWithTheAppClosed() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        AgentTaskFiles.touchAlive(in: dir)
        #expect(await pass(.none, in: dir) == .go)
        // The app closed (an old `alive`): nobody to show the task to.
        AgentTaskFiles.touchAlive(in: dir, now: .now.addingTimeInterval(-60))
        #expect(!AgentTaskFiles.isAppAlive(in: dir))
        #expect(await pass(.cancelWindow, in: dir) == .go)
        guard case .refused = await pass(.ask, in: dir) else {
            Issue.record("«спрашивать» with nobody to ask must refuse")
            return
        }
        #expect(AgentTaskFiles.requests(in: dir).isEmpty)
    }

    @Test func theCancelWindowStartsByItselfUnlessCancelled() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        AgentTaskFiles.touchAlive(in: dir)
        #expect(await pass(.cancelWindow, in: dir) == .go, "nobody answered: it starts")

        let cancel = answer(false, in: dir)
        #expect(await pass(.cancelWindow, in: dir, task: "line one\nline two " + String(repeating: "x", count: 400), answered: true) == .cancelled)
        let request = try #require(await cancel.value)
        #expect(request.computer == "Air" && request.project == "ClaudePult" && !request.asks)
        #expect(request.task.hasPrefix("line one line two") && request.task.hasSuffix(" […]"), "one line, the cut marked")
        #expect(AgentTaskFiles.requests(in: dir).isEmpty, "nothing left behind")
        #expect(AgentTaskFiles.decision(request.id, in: dir) == nil)
    }

    @Test func askedTasksStartOnlyOnYes() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        AgentTaskFiles.touchAlive(in: dir)
        guard case .refused = await pass(.ask, in: dir) else {
            Issue.record("no answer is a refusal")
            return
        }
        let yes = answer(true, in: dir)
        #expect(await pass(.ask, in: dir, answered: true) == .go)
        #expect(await yes.value?.asks == true)
        let no = answer(false, in: dir)
        #expect(await pass(.ask, in: dir, answered: true) == .cancelled)
        _ = await no.value
    }

    @Test func onlyTheButtonsDecide() {
        let ask = NotificationTarget.agentTask(id: "a1b2", asks: true)
        #expect(NotificationTarget(userInfo: ask.userInfo) == ask)
        #expect(ask.category == NotificationAction.agentTaskAskCategory)
        #expect(NotificationAction.resolve(ask, action: NotificationAction.start) == .decideAgentTask(id: "a1b2", allow: true))
        #expect(NotificationAction.resolve(ask, action: NotificationAction.deny) == .decideAgentTask(id: "a1b2", allow: false))
        let window = NotificationTarget.agentTask(id: "a1b2", asks: false)
        #expect(window.category == NotificationAction.agentTaskCancelCategory)
        #expect(NotificationAction.resolve(window, action: NotificationAction.cancel) == .decideAgentTask(id: "a1b2", allow: false))
        #expect(NotificationAction.resolve(window, action: "com.apple.UNNotificationDefaultActionIdentifier") == .nothing, "a click on the banner is not an answer")
        #expect(NotificationTarget(userInfo: ["target": "agent-task", "id": "../x", "asks": "1"]) == .none)
        #expect(AgentTaskCheck.saved(in: UserDefaults(suiteName: "agent-task-\(UUID().uuidString)")!) == .cancelWindow, "the default")
        #expect(NotificationKind(id: AgentTaskWatch.notificationID("a1b2")) == nil, "never throttled or muted")
    }
}
