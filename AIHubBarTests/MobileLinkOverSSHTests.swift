import Foundation
import Testing
@testable import AIHubBar

/// One click for a computer added over SSH (SPEC-computers-relay decision 1; protocol README «Without the six digits»,
/// `ssh`): the app's side of the helper's `pair-code` requests, and the pairing made on such a code.
struct MobileLinkOverSSHTests {
    private let asking = "B0BA0000-0000-4000-8000-000000000002"
    private let thisComputer = "C0FFEE00-0000-4000-8000-000000000001"

    private func request(computer: String? = nil, name: String = "MacBook Air", gate: Bool = true,
                         ssh: String = "10.0.0.5 50000 10.0.0.9 22", created: Double = Date.now.timeIntervalSince1970)
        -> PairCodeFiles.Request {
        PairCodeFiles.Request(id: UUID().uuidString.lowercased(), computer: computer ?? asking, name: name, gate: gate,
                              ssh: ssh, created: created)
    }

    @Test func onlyAGatedRequestOfAnotherComputerGetsACode() {
        #expect(PairCodeFiles.refusal(request(), thisComputer: thisComputer) == nil)
        #expect(request().from == "10.0.0.5")
        let refused: [(PairCodeFiles.Request, String)] = [
            (request(gate: false), "gate only"),
            (request(ssh: ""), "gate only"),
            (request(computer: "nope"), "bad computer"),
            (request(computer: thisComputer.lowercased()), "bad computer"),
            (request(name: "  "), "bad name"),
            (request(name: String(repeating: "я", count: 65)), "bad name"),
            (request(name: "a\u{7}b"), "bad name"),
        ]
        for (item, why) in refused {
            #expect(PairCodeFiles.refusal(item, thisComputer: thisComputer) == why, "\(item)")
        }
    }

    @Test func onlyFreshRequestsAreRead() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pair-codes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date.now
        let fresh = request(created: now.timeIntervalSince1970 - 2)
        let old = request(created: now.timeIntervalSince1970 - 60)
        var badID = request()
        badID.id = "../x"
        for item in [fresh, old] {
            try JSONEncoder().encode(item).write(to: folder.appending(path: "\(item.id).request.json"))
        }
        try JSONEncoder().encode(badID).write(to: folder.appending(path: "bad.request.json"))
        try Data("{".utf8).write(to: folder.appending(path: "broken.request.json"))
        #expect(PairCodeFiles.requests(in: folder, now: now).map(\.id) == [fresh.id])

        PairCodeFiles.answer(fresh.id, .init(code: "aihubbar://pair?v=1"), in: folder)
        let answer = try JSONDecoder().decode(PairCodeFiles.Answer.self,
                                              from: Data(contentsOf: folder.appending(path: "\(fresh.id).answer.json")))
        #expect(answer.code == "aihubbar://pair?v=1")
        PairCodeFiles.answer("../evil", .init(error: "x"), in: folder)
        #expect(!FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appending(path: "evil.answer.json").path))
    }

    @Test func aCodeFetchedOverSSHPairsWithNoPressAndIsRecorded() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let url = try await hub.newApprovedCode(
            lan: [], for: Mobile.Approval(why: .ssh, computer: asking.lowercased(), name: "MacBook Air", from: "10.0.0.5"))
        let me = Mobile.ControllerInfo(device: "1111222233334444", name: "MacBook Air", app: "0.17", computer: asking)
        let out = try Mobile.controllerRequest(code: try Mobile.parsePairingURL(url), me: me, reverse: true, at: fixture.clock.now)
        let socket = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(out.text), from: socket)

        #expect(!fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } }, "no six digits, no press")
        let record = try #require(fixture.store.loadAll().records.first)
        #expect(record.consent == .init(why: "ssh", from: "10.0.0.5", at: fixture.clock.now))
        #expect(fixture.events.all.contains { if case .linkedBack(let paired) = $0 { paired.consent?.why == "ssh" } else { false } })
        #expect(fixture.journal.all.contains { $0.contains("no press (ssh from 10.0.0.5)") })
        // Nobody is there to untick «и наоборот»: the reverse is agreed (README «Without the six digits», `ssh`).
        var receiver = Mobile.FrameReceiver(keys: out.keys, window: Mobile.ReplayWindow()) { _ in }
        let accept = try socket.sent.compactMap { text -> Mobile.Message? in
            guard case .known(let message) = try Mobile.parseMessage(try receiver.receive(Mobile.utf8(text))) else { return nil }
            return message
        }.first { $0.t == .pairAccept }
        #expect(accept?.b["reverse"]?.bool == true)
    }

    @Test func aPairingMadeWithThePressHasNoConsentRecord() throws {
        let record = Mobile.PairingRecord(
            pairing: "p", phone: .init(device: "d", name: "n", platform: "ios", model: "m", app: "a"), phoneKey: "k",
            tx: "t", rx: "r", paired: 1, next: 0, window: Mobile.ReplayWindow())
        let data = try JSONEncoder().encode(record)
        #expect(!String(decoding: data, as: UTF8.self).contains("consent"))
        // A record written before this field reads as it did.
        #expect(try JSONDecoder().decode(Mobile.PairingRecord.self, from: data).consent == nil)
    }
}
