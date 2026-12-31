import Foundation
import Testing
@testable import AIHubBar

/// Managing a session (SPEC-remote-sessions stage 3): the person's title, hiding until it works again, deleting an
/// ended one's conversation; the hub's `session.rename` / `end` / `hide` and a linked computer's `title`.
@MainActor
struct SessionManageTests {
    // MARK: The marks

    @Test func aTitleIsOneTrimmedLineAndEmptyTakesItAway() {
        #expect(SessionMarks.title("  Починить\nвход  ") == "Починить вход")
        #expect(SessionMarks.title(" \n ") == nil)
        #expect(SessionMarks.title(String(repeating: "я", count: 300))?.count == SessionMarks.titleLimit)
    }

    private func session(_ fields: [String: Any]) throws -> Session {
        var file: [String: Any] = ["session_id": "s1", "cwd": "/nowhere", "state": "ended", "updated_at": Date().ISO8601Format()]
        file.merge(fields) { _, new in new }
        return try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: file))
    }

    @Test func aHiddenSessionComesBackWhenItWorksOrAsks() throws {
        let hiddenAt = Date(timeIntervalSinceNow: -60)
        let old = Date(timeIntervalSinceNow: -600).ISO8601Format()
        let quiet = try session(["prompt_at": old, "updated_at": old])
        #expect(SessionMarks.staysHidden(quiet, state: .ended, hiddenAt: hiddenAt, asks: false))
        #expect(!SessionMarks.staysHidden(quiet, state: .ended, hiddenAt: hiddenAt, asks: true))
        let prompted = try session(["prompt_at": Date().ISO8601Format()])
        #expect(!SessionMarks.staysHidden(prompted, state: .running, hiddenAt: hiddenAt, asks: false))
        let waiting = try session(["prompt_at": old, "state": "waiting"])
        #expect(!SessionMarks.staysHidden(waiting, state: .waiting, hiddenAt: hiddenAt, asks: false))
    }

    @Test func marksOfGoneSessionsAreDroppedPastTheLimit() {
        var marks = SessionMarks()
        for index in 0...SessionMarks.keep { marks.titles["s\(index)"] = "t" }
        marks.hidden["kept"] = .now
        marks.keepOnly(["s1", "kept"])
        #expect(marks.titles == ["s1": "t"] && marks.hidden.keys.sorted() == ["kept"])
    }

    // MARK: The store

    /// A sessions folder with rows as the hook writes them.
    @MainActor
    final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "session-manage-\(UUID().uuidString)")
        var sessions: URL { url.appending(path: "sessions") }
        var marks: URL { url.appending(path: "marks.json") }

        init() {
            try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        }

        func write(_ id: String, state: String = "ended", prompt: Date = Date(timeIntervalSinceNow: -600)) throws {
            let row: [String: Any] = [
                "session_id": id, "cwd": "/nowhere", "project": "Ambo", "state": state, "updated_at": prompt.ISO8601Format(),
                "prompt_at": prompt.ISO8601Format(), "first_prompt": "Починить вход",
            ]
            try JSONSerialization.data(withJSONObject: row).write(to: sessions.appending(path: "\(id).json"))
        }

        func store() -> SessionStore {
            SessionStore(directory: sessions, approvalsDirectory: url.appending(path: "approvals"), marksURL: marks)
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    /// Waits until the store's background load has shown what `done` looks for.
    private func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aTitleIsShownKeptAndTakenAway() async throws {
        let folder = Folder()
        try folder.write("s1")
        let store = folder.store()
        store.reload()
        await until { !store.items.isEmpty }
        #expect(store.items.first?.session.task == "Починить вход")
        #expect(store.rename("s1", to: "Вход по Apple"))
        await until { store.items.first?.session.title != nil }
        #expect(store.items.first?.session.task == "Вход по Apple")
        #expect(store.items.first?.session.promptTask == "Починить вход")
        #expect(!store.rename("elsewhere", to: "x"))

        let again = folder.store()
        again.reload()
        await until { !again.items.isEmpty }
        #expect(again.items.first?.session.title == "Вход по Apple")
        #expect(again.rename("s1", to: "  "))
        await until { again.items.first?.session.title == nil }
        #expect(again.items.first?.session.task == "Починить вход")
    }

    @Test func aHiddenSessionLeavesTheListsAndComesBack() async throws {
        let folder = Folder()
        try folder.write("s1")
        try folder.write("s2")
        let store = folder.store()
        store.reload()
        await until { store.items.count == 2 }
        #expect(store.hide("s1"))
        await until { store.hiddenItems.count == 1 }
        #expect(store.items.map(\.id) == ["s2"] && store.hiddenItems.map(\.id) == ["s1"])

        // Shown by hand.
        store.showHidden()
        await until { store.items.count == 2 }
        #expect(store.hiddenItems.isEmpty)

        // Back by itself on a new message.
        #expect(store.hide("s1"))
        await until { store.hiddenItems.count == 1 }
        try folder.write("s1", state: "running", prompt: Date(timeIntervalSinceNow: 5))
        store.reload()
        await until { store.items.count == 2 }
        #expect(store.hiddenItems.isEmpty && store.marks.hidden.isEmpty)
    }

    @Test func onlyAnEndedSessionsConversationIsDeleted() async throws {
        let folder = Folder()
        try folder.write("ended")
        try folder.write("going", state: "running", prompt: .now)
        let store = folder.store()
        store.reload()
        await until { store.items.count == 2 }
        #expect(throws: SessionStore.DeleteRefusal.running) { try store.deleteConversation("going") }
        #expect(throws: SessionStore.DeleteRefusal.notHere) { try store.deleteConversation("elsewhere") }
        #expect(store.rename("ended", to: "Старое"))
        try store.deleteConversation("ended")
        #expect(!FileManager.default.fileExists(atPath: folder.sessions.appending(path: "ended.json").path))
        #expect(store.marks.titles["ended"] == nil)
        await until { store.items.count == 1 }
        #expect(store.items.map(\.id) == ["going"])
    }

    // MARK: The hub

    private func addSession(_ id: String, to mac: MobileJournalTests.Mac) async throws {
        let row: [String: Any] = [
            "session_id": id, "cwd": "/nowhere", "project": "Ambo", "state": "ended", "updated_at": Date().ISO8601Format(),
        ]
        let folder = mac.folder.appending(path: "sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: row).write(to: folder.appending(path: "\(id).json"))
        mac.sessions.reload()
        await until { mac.sessions.items.contains { $0.id == id } }
    }

    @Test func thePhoneRenamesAndHidesThisMacsSessions() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        try await addSession("s1", to: mac)
        #expect(await mac.send(.sessionRename(session: "s1", title: "секретное название")) == true)
        #expect(mac.sessions.marks.titles["s1"] == "секретное название")
        #expect(await mac.send(.sessionHide(session: "s1")) == true)
        #expect(mac.sessions.marks.hidden["s1"] != nil)
        #expect(mac.lines == [
            "Mobile: session s1 (Ambo) renamed from «iPhone Олега»",
            "Mobile: session s1 (Ambo) hidden from «iPhone Олега»",
        ])
        #expect(!mac.lines.joined().contains("секретное"))
        #expect(mac.noted.map(\.session) == ["s1", "s1"] && Set(mac.noted.map(\.words)).count == 2)
        #expect(!mac.noted.map(\.words).joined().contains("секретное"))
    }

    @Test func marksFromBeforePinningKeepTheirTitles() throws {
        let marks = try JSONDecoder().decode(SessionMarks.self, from: Data(#"{"titles":{"s1":"Вход"},"hidden":{}}"#.utf8))
        #expect(marks.titles == ["s1": "Вход"] && marks.pinned.isEmpty)
    }

    @Test func pinnedOnesStandUnderWhatWaitsAndAboveTheRest() {
        let rows = [("new", false, false), ("waits", true, false), ("pinned", false, true), ("old", false, false)]
        #expect(SessionRules.pinnedFirst(rows, waits: \.1, pinned: \.2).map(\.0) == ["waits", "pinned", "new", "old"])
    }

    @Test func aPinIsShownAndGoesWithTheArchive() async throws {
        let folder = Folder()
        try folder.write("old", prompt: Date(timeIntervalSinceNow: -700))
        try folder.write("new")
        let store = folder.store()
        store.reload()
        await until { store.items.count == 2 }
        #expect(store.items.map(\.id) == ["new", "old"])
        #expect(store.pin("old", true))
        await until { store.items.first?.id == "old" }
        #expect(store.items.map(\.id) == ["old", "new"] && store.items.first?.session.pinned == true)
        #expect(store.hide("old"))
        #expect(store.marks.pinned.isEmpty)
        await until { store.hiddenItems.count == 1 }
        #expect(store.restore("old"))
        await until { store.items.count == 2 }
        #expect(store.items.map(\.id) == ["new", "old"])
        #expect(!store.pin("elsewhere", true) && !store.restore("elsewhere"))
    }

    @Test func thePhonePinsArchivesRestoresAndDeletes() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        try await addSession("s1", to: mac)
        #expect(await mac.send(.sessionPin(session: "s1", pinned: true)) == true)
        #expect(mac.sessions.marks.pinned == ["s1"])
        #expect(await mac.send(.sessionHide(session: "s1")) == true)
        await until { mac.sessions.hiddenItems.count == 1 }
        #expect(await mac.send(.sessionRestore(session: "s1")) == true)
        await until { mac.sessions.items.contains { $0.id == "s1" } }
        #expect(await mac.send(.sessionDelete(session: "s1")) == true)
        #expect(!FileManager.default.fileExists(atPath: mac.folder.appending(path: "sessions/s1.json").path))
        #expect(mac.lines.map { $0.contains("deleted") } == [false, false, false, true])
        #expect(await mac.send(.sessionDelete(session: "s1")) == false)
        #expect(mac.lines.count == 4)
    }

    @Test func aSessionStillGoingIsNotDeletedFromThePhone() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        let row: [String: Any] = ["session_id": "s2", "cwd": "/nowhere", "project": "Ambo", "state": "done", "updated_at": Date().ISO8601Format()]
        let folder = mac.folder.appending(path: "sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: row).write(to: folder.appending(path: "s2.json"))
        mac.sessions.reload()
        await until { !mac.sessions.items.isEmpty }
        #expect(await mac.send(.sessionDelete(session: "s2")) == false)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "s2.json").path) && mac.lines.isEmpty)
    }

    @Test func aTerminalSessionIsNotEndedAndAnUnknownOneIsNotFound() async throws {
        let mac = MobileJournalTests.Mac()
        defer { mac.cleanUp() }
        try await addSession("s1", to: mac)
        #expect(await mac.send(.sessionEnd(session: "s1")) == false)
        #expect(await mac.send(.sessionRename(session: "nobody", title: "x")) == false)
        #expect(await mac.send(.sessionHide(session: "nobody")) == false)
        #expect(await mac.send(.sessionEnd(session: "nobody")) == false)
        #expect(mac.lines.isEmpty)
    }

    // MARK: A linked computer

    @Test func aLinkedSessionCarriesItsTitle() throws {
        let machine = SessionMachine(id: "link:p1", name: "Mac mini", host: "")
        let item: [String: Mobile.JSON] = [
            "id": .string("s1"), "updated_at": .number(1_764_420_000), "state": .string("ended"), "task": .string("Починить вход"),
            "title": .string("Вход по Apple"),
        ]
        let entry = try #require(Mobile.linkedEntry(item, machine: machine))
        #expect(entry.session.title == "Вход по Apple" && entry.session.promptTask == "Починить вход")
        var untitled = item
        untitled["title"] = .string("")
        #expect(Mobile.linkedEntry(untitled, machine: machine)?.session.title == nil)
    }

    @Test func aHubsRefusalOfManagingReadsInWords() {
        func reply(_ code: String?) -> Mobile.Message {
            let body: [String: Mobile.JSON] = code.map { ["ok": .bool(false), "error": .object(["code": .string($0)])] } ?? ["ok": .bool(true)]
            return Mobile.Message(t: .reply, id: "m1", re: "m0", at: 0, b: body)
        }
        #expect(MobileLinks.manageRefusal(reply(nil)) == nil)
        #expect(MobileLinks.manageRefusal(nil) != nil)
        #expect(MobileLinks.manageRefusal(reply("not_allowed")) != MobileLinks.manageRefusal(reply("not_found")))
        #expect(MobileLinks.manageRefusal(reply("unknown")) != nil)
    }
}
