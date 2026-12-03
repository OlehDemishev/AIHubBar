import Foundation
import Testing
@testable import AIHubBar

struct ActionJournalTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)")
    }

    @Test func aRecordIsKeptAndReadBack() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let written = ActionJournal.record(.taskStarted, keys: ["s:1", "s:1"], project: "site", computer: "Air", title: "Fix\nthe build",
                                           origin: .phone("iPhone\u{202E} Олега"), in: dir, now: at)
        #expect(written.keys == ["s:1"])
        #expect(written.title == "Fix the build")
        #expect(written.origin == JournalEvent.Origin(place: .phone, name: "iPhone Олега"))
        ActionJournal.record(.taskFinished, keys: ["s:1"], result: .succeeded, origin: .app, in: dir, now: at.addingTimeInterval(60))
        let read = ActionJournal.load(in: dir)
        #expect(read.map(\.kind) == [.taskStarted, .taskFinished])
        #expect(read.first == written)
        #expect(ActionJournal.stamp(in: dir) != nil)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appending(path: ActionJournal.fileName).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        ActionJournal.clear(in: dir)
        #expect(ActionJournal.load(in: dir).isEmpty)
    }

    @Test func aLongOrManyLinedTextIsCutToOneLine() {
        #expect(ActionJournal.line("  a\r\nb\u{200B}c\tend ") == "a bcend")
        let long = ActionJournal.line(String(repeating: "x", count: 500), limit: 10)
        #expect(long == String(repeating: "x", count: 10) + " […]")
        let event = ActionJournal.record(.permissionAsked, title: "", detail: String(repeating: "y", count: 400), in: folder())
        #expect(event.title == nil)
        #expect(event.detail?.count == 160 + 4)
    }

    @Test func whoAndWhichStoryComeFromTheWorkUnderWay() {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ActionJournal.record(.taskStarted, in: dir).origin == .mac)
        let event = ActionJournal.$origin.withValue(.telegram) {
            ActionJournal.$thread.withValue(["agent:7"]) { ActionJournal.record(.taskStarted, keys: ["s:2"], in: dir) }
        }
        #expect(event.origin == .telegram)
        #expect(event.keys == ["s:2", "agent:7"])
        #expect(ActionJournal.record(.taskFinished, origin: .app, in: dir).origin == .app)
    }

    @Test func aLineThisVersionCannotReadIsSkippedAndARequestCountsOnce() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        ActionJournal.record(.permissionAsked, keys: ["ask:1", "s:1"], title: "Bash", in: dir, now: Date(timeIntervalSince1970: 100))
        ActionJournal.record(.permissionAsked, keys: ["ask:1", "s:1"], title: "Bash", in: dir, now: Date(timeIntervalSince1970: 100))
        let file = dir.appending(path: ActionJournal.fileName)
        let handle = try FileHandle(forWritingTo: file)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"kind\":\"somethingNewer\",\"id\":\"x\"}\nnot json\n".utf8))
        try handle.close()
        ActionJournal.record(.permissionAnswered, keys: ["ask:1", "s:1"], result: .allowed, in: dir, now: Date(timeIntervalSince1970: 200))
        #expect(ActionJournal.load(in: dir).map(\.kind) == [.permissionAsked, .permissionAnswered])
    }

    @Test func aFullFileBecomesTheOlderOneAndBothAreRead() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        ActionJournal.record(.phonePaired, title: "old", in: dir, now: Date(timeIntervalSince1970: 1))
        let file = dir.appending(path: ActionJournal.fileName)
        let handle = try FileHandle(forWritingTo: file)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0x20, count: ActionJournal.maxFileSize))
        try handle.close()
        ActionJournal.record(.phonePaired, title: "new", in: dir, now: Date(timeIntervalSince1970: 2))
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: ActionJournal.olderName).path))
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int
        #expect((size ?? .max) < 1000)
        #expect(ActionJournal.load(in: dir).map(\.title) == ["old", "new"])
    }

    @Test func aThreadIsEverythingTiedByKeysAndDecisionsStandBesideTheirStep() {
        let events = ActionJournal.sample(now: Date(timeIntervalSince1970: 1_800_000_000))
        let finished = events.first { $0.kind == .taskFinished }!
        let thread = ActionJournal.thread(of: finished, in: events)
        // The agent's request shares no key with the result: the started task ties them.
        #expect(thread.map(\.kind) == [.agentAsked, .agentDecided, .taskStarted, .permissionAsked, .permissionAnswered, .taskFinished])
        let steps = ActionJournal.steps(thread)
        #expect(steps.map(\.event.kind) == [.agentAsked, .taskStarted, .permissionAsked, .taskFinished])
        #expect(steps.map { $0.decisions.map(\.kind) } == [[.agentDecided], [], [.permissionAnswered], []])

        let paired = events.first { $0.kind == .phonePaired }!
        #expect(ActionJournal.thread(of: paired, in: events) == [paired])
        // A decision whose step is no longer kept stands by itself.
        let answer = events.first { $0.kind == .permissionAnswered }!
        #expect(ActionJournal.steps([answer]).map(\.event.id) == [answer.id])
    }

    @Test func aSessionIsToldOnceAndNotBesideItsOwnTask() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        func item(_ id: String, _ state: Session.State) throws -> SessionStore.Item {
            let json = #"{"session_id":"\#(id)","cwd":"/tmp/site","state":"\#(state.rawValue)","updated_at":"2026-12-02T10:00:00Z"}"#
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return SessionStore.Item(session: try decoder.decode(Session.self, from: Data(json.utf8)), state: state)
        }
        let at = Date(timeIntervalSince1970: 1_800_000_100)
        SessionStore.journal(from: [], to: [try item("a", .running), try item("old", .ended), try item("run", .running)], in: dir, now: at)
        // After a restart the same open sessions are seen again.
        SessionStore.journal(from: [], to: [try item("a", .waiting), try item("run", .running)], in: dir, now: at.addingTimeInterval(10))
        SessionStore.journal(from: [try item("a", .waiting), try item("run", .running)], to: [try item("a", .ended), try item("run", .ended)],
                             in: dir, now: at.addingTimeInterval(20))
        ActionJournal.record(.taskStarted, keys: ["s:run"], in: dir, now: at.addingTimeInterval(1))
        ActionJournal.record(.other, detail: "Profile switched to «Code»", in: dir, now: at.addingTimeInterval(30))
        let read = ActionJournal.load(in: dir)
        #expect(read.map(\.kind) == [.sessionStarted, .taskStarted, .sessionEnded, .other])
        #expect(read.first?.project == "site" && read.first?.keys == ["s:a"])
        #expect(JournalText.title(read[3]) == "Profile switched to «Code»")
    }

    @Test func anAgentsRequestFindsTheSessionItCameFrom() throws {
        func session(_ id: String, pid: Int32?, cwd: String, state: String = "running", updated: Int = 1) throws -> Session {
            let pidPart = pid.map { #","claude_pid":\#($0)"# } ?? ""
            let json = #"{"session_id":"\#(id)","cwd":"\#(cwd)","state":"\#(state)","updated_at":"2026-12-02T10:00:\#(String(format: "%02d", updated))Z"\#(pidPart)}"#
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(Session.self, from: Data(json.utf8))
        }
        let all = [try session("a", pid: 500, cwd: "/p/one"), try session("b", pid: 600, cwd: "/p/two", updated: 5),
                   try session("c", pid: nil, cwd: "/p/two", updated: 9), try session("d", pid: 700, cwd: "/p/two", state: "ended", updated: 99)]
        #expect(ActionJournal.agentSession(parent: 600, folder: "/p/one", among: all)?.id == "b")
        #expect(ActionJournal.agentSession(parent: 42, folder: "/p/two", among: all)?.id == "c")
        #expect(ActionJournal.agentSession(parent: 700, folder: "/p/none", among: all) == nil)
        #expect(ActionJournal.agentSession(parent: 1, folder: "/p/none", among: all) == nil)
    }

    @Test func everyRecordHasItsWords() {
        for kind in JournalEvent.Kind.allCases {
            for result in [nil, JournalEvent.Result.allowed, .denied, .succeeded, .failed, .stopped, .timedOut, .notCancelled, .on, .off] {
                let event = JournalEvent(id: "1", at: .now, kind: kind, origin: .mac, keys: [], title: "x", result: result)
                #expect(!JournalText.title(event).isEmpty)
                #expect(!JournalText.symbol(kind).isEmpty && !JournalText.link(kind).isEmpty)
                #expect(JournalText.Filter.allCases.filter { $0 != .all && $0.takes(kind) }.count == 1)
            }
        }
        let event = ActionJournal.sample().first { $0.kind == .permissionAsked }!
        #expect(JournalText.matches("git push", event) && JournalText.matches("website", event) && !JournalText.matches("zzz", event))
        #expect(JournalText.place(event) == "website · MacBook Air")
    }
}
