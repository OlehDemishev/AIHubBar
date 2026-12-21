import Foundation
import Testing
@testable import AIHubBar

/// How «Сессии и задачи» in the main window names a session's or a task's state (the 1.0 tokens).
struct MainSessionsTests {
    private func item(state: String, updated: Date, lastTool: Date? = nil) throws -> SessionStore.Item {
        var fields: [String: Any] = [
            "session_id": "s1", "cwd": "/Users/x/Projects/ClaudePult", "state": state,
            "updated_at": ISO8601DateFormatter().string(from: updated),
        ]
        if let lastTool { fields["last_tool_at"] = ISO8601DateFormatter().string(from: lastTool) }
        let data = try JSONSerialization.data(withJSONObject: fields)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(Session.self, from: data)
        return SessionStore.Item(session: session, state: session.state, context: nil)
    }

    @Test func sessionStates() throws {
        let now = Date(timeIntervalSince1970: 1_764_420_000)
        #expect(MainState.of(try item(state: "running", updated: now.addingTimeInterval(-30)), now: now) == .running)
        #expect(MainState.of(try item(state: "waiting", updated: now), now: now) == .waiting)
        #expect(MainState.of(try item(state: "done", updated: now), now: now) == .done)
        #expect(MainState.of(try item(state: "ended", updated: now), now: now) == .ended)
        #expect(MainState.of(try item(state: "error", updated: now), now: now) == .error)
    }

    /// «работает · 57 мин», not «57 мин назад» (read on the Air as if it had stopped then); one that stopped says when.
    @Test func theStateLineSaysHowLongOrWhen() {
        let now = Date(timeIntervalSince1970: 1_764_420_000)
        let started = now.addingTimeInterval(-57 * 60), stopped = now.addingTimeInterval(-6 * 60)
        #expect(MainState.time(.running, started: started, stopped: stopped, now: now) == String(localized: "\(57) мин"))
        #expect(MainState.time(.waiting, started: now.addingTimeInterval(-3 * 3600 - 5), stopped: nil, now: now) == String(localized: "\(3) ч"))
        #expect(MainState.time(.running, started: now.addingTimeInterval(-20), stopped: nil, now: now) == nil)
        #expect(MainState.time(.running, started: nil, stopped: stopped, now: now) == nil)
        #expect(MainState.time(.done, started: started, stopped: stopped, now: now) == RelativeTime.ago(stopped, now: now))
        #expect(MainState.time(.stuck, started: started, stopped: stopped, now: now) == RelativeTime.ago(stopped, now: now))
        #expect(MainState.time(.ended, started: started, stopped: nil, now: now) == RelativeTime.ago(started, now: now))
    }

    /// Working with no tool call for ten minutes looks stuck, as the panel says.
    @Test func quietSessionLooksStuck() throws {
        let now = Date(timeIntervalSince1970: 1_764_420_000)
        let quiet = try item(state: "running", updated: now, lastTool: now.addingTimeInterval(-MainState.quietAfter))
        #expect(MainState.of(quiet, now: now) == .stuck)
        let busy = try item(state: "running", updated: now, lastTool: now.addingTimeInterval(-60))
        #expect(MainState.of(busy, now: now) == .running)
    }

    @Test func everyStateHasItsWord() {
        let words = Design.State.allCases.map(MainState.title)
        #expect(Set(words).count == Design.State.allCases.count)
        #expect(words.allSatisfy { !$0.isEmpty })
    }
}
