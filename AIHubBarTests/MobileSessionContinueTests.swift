import Foundation
import Testing
@testable import AIHubBar

/// `session.continue` on the hub (SPEC-control-away, in the private repository AIHubBar-mobile): what it answers
/// before anything starts, and the command lines of a session going on.
@MainActor
struct MobileSessionContinueTests {
    private func session(_ id: String, state: String, cwd: String, agent: String = "claude") throws -> Session {
        let json = #"{"session_id": "\#(id)", "cwd": "\#(cwd)", "state": "\#(state)", "agent": "\#(agent)", "updated_at": "\#(Date.now.ISO8601Format())"}"#
        return try JSONDecoder().decode(Session.self, from: Data(json.utf8))
    }

    /// The reply's body as the controller reads it.
    private func reply(_ mac: MobileJournalTests.Mac, _ request: Mobile.SessionContinue) async throws -> [String: Mobile.JSON] {
        let message = Mobile.Message(t: .sessionContinue, id: "m1", re: nil, at: 0, b: [:])
        let answer = try #require(await mac.state.answer(.sessionContinue(request), to: message, from: MobileJournalTests.Mac.phone))
        return try #require(try Mobile.parseJSON(Mobile.utf8(answer.1.text)).object)
    }

    private func entries(_ mac: MobileJournalTests.Mac, _ list: [RemoteSnapshot.Entry]) async {
        mac.sessions.setLinked(entries: list, requests: [])
        for _ in 0..<100 where mac.sessions.items.count < list.count { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func ask(_ id: String, ifOpen: String = "ask") -> Mobile.SessionContinue {
        Mobile.SessionContinue(session: id, text: "Go on", whenLimit: "ask", ifOpen: ifOpen)
    }

    @Test func whatTheHubAnswersBeforeAnythingStarts() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        var worker = try session("worker", state: "done", cwd: "/srv/w")
        worker.machine = SessionMachine(id: "m", name: "Air", host: "air.local")
        await entries(mac, [
            RemoteSnapshot.Entry(session: try session("open", state: "running", cwd: "/nowhere/open"), alive: true),
            RemoteSnapshot.Entry(session: worker, alive: true),
            RemoteSnapshot.Entry(session: try session("other", state: "done", cwd: "/srv/o", agent: "gemini"), alive: true),
        ])
        #expect(mac.sessions.items.count == 3)

        var body = try await reply(mac, ask("nope"))
        #expect(body["error"]?.object?["code"]?.string == "not_found")

        body = try await reply(mac, ask("worker"))
        #expect(body["error"]?.object?["code"]?.string == "not_allowed")
        body = try await reply(mac, ask("other"))
        #expect(body["error"]?.object?["code"]?.string == "not_allowed")

        // Open: the controller is asked first, and nothing goes into the session as it runs.
        body = try await reply(mac, ask("open"))
        #expect(body["ok"]?.bool == false)
        #expect(body["question"]?.object?["kind"]?.string == "session_open")
        #expect(mac.lines.last?.contains("session_open") == true)
        // A copy of it: its folder is gone here, so nothing to start in.
        body = try await reply(mac, ask("open", ifOpen: "fork"))
        #expect(body["error"]?.object?["code"]?.string == "not_found")
        #expect(mac.runs.runs.isEmpty)
    }

    @Test func aSessionAlreadyGoingOnIsBusy() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        await entries(mac, [RemoteSnapshot.Entry(session: try session("s1", state: "done", cwd: "/srv/s1"), alive: false)])
        mac.addRun("run-1")
        mac.runs.runs[0].continues = "s1"
        let body = try await reply(mac, ask("s1"))
        #expect(body["error"]?.object?["code"]?.string == "busy")
    }

    @Test func claudeGoesOnInPlaceOrAsACopy() {
        let base = BackgroundPermissions.arguments(prompt: "Go on", sessionID: "run-1")
        let inPlace = BackgroundPermissions.resuming(base, session: "s1", fork: false)
        #expect(!inPlace.contains("--session-id"))
        #expect(inPlace.suffix(2) == ["--resume", "s1"])
        let copy = BackgroundPermissions.resuming(base, session: "s1", fork: true)
        #expect(copy.contains("--session-id") && copy[copy.firstIndex(of: "--session-id")! + 1] == "run-1")
        #expect(copy.suffix(3) == ["--resume", "s1", "--fork-session"])
        #expect(Array(copy.prefix(2)) == ["-p", "Go on"])
    }

    @Test func codexGoesOnWithExecResume() {
        let args = CodexExec.resumeArguments(session: "s1", prompt: "Go on")
        #expect(args.first == "exec")
        #expect(args.suffix(3) == ["resume", "s1", "Go on"])
        #expect(args.filter { $0 == "Go on" }.count == 1)
    }
}
