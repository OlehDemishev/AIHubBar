import Foundation
import Testing
@testable import AIHubBar

/// «И наоборот» (protocol README «Both ways in one step», «Without the six digits»; SPEC-computers-relay decision 2):
/// codes approved for one computer, `pair.accept {reverse}`, `link.offer` on the hub that agreed to see the controller
/// back, and the controller's side of it.
struct MobileBothWaysTests {
    typealias JSON = Mobile.JSON
    typealias JSONOut = Mobile.JSONOut

    private let controllerComputer = "B0BA0000-0000-4000-8000-000000000002"
    private let controllerDevice = "1111222233334444"

    private var me: Mobile.ControllerInfo {
        Mobile.ControllerInfo(device: controllerDevice, name: "MacBook Air", app: "0.17", computer: controllerComputer)
    }

    // MARK: The shared vectors

    private func at(_ path: String...) -> JSON {
        var value = JSON.object(MobileProtocolTests.vectors)
        for key in path { value = value.object?[key] ?? .null }
        return value
    }

    private func b64(_ value: JSON?) -> [UInt8] {
        Libsodium.fromBase64URL(value?.string ?? "") ?? []
    }

    private func refusal(_ body: () throws -> Void) -> Mobile.Refusal? {
        do {
            try body()
            return nil
        } catch let error as Mobile.Refusal {
            return error
        } catch {
            Issue.record("not a refusal: \(error)")
            return nil
        }
    }

    @Test func approvedCodesTakeOnlyTheirComputer() throws {
        let hub = Mobile.KeyPair(publicKey: b64(at("keys", "hub", "public")), secretKey: b64(at("keys", "hub", "private")))
        let secret = b64(at("pairing", "code", "secret"))
        let expires = try #require(at("pairing", "code", "expires").safeInteger)
        let cases = try #require(at("pairing", "computer", "approved", "cases").array)
        #expect(cases.count == 7)
        for item in cases {
            let fields = try #require(item.object)
            let why = fields["why"]?.string ?? ""
            var approval: Mobile.Approval?
            if let given = fields["approval"]?.object {
                approval = Mobile.Approval(
                    why: try #require(given["why"]?.string.flatMap(Mobile.Approval.Why.init(rawValue:))),
                    computer: try #require(given["computer"]?.string), device: given["device"]?.string)
            }
            var code = Mobile.OpenCode(hub: hub, secret: secret, expires: expires, approved: approval)
            var press: Bool?
            let refused = refusal {
                _ = try code.offer(fields["sealed"]?.string ?? "", now: 1_764_420_100)
                press = code.needsPress
            }
            let got = refused?.rawValue ?? (press == true ? "press" : "no_press")
            #expect(got == fields["expect"]?.string, "\(why)")
            if refused == .proof { #expect(code.dead, "\(why): the code is dead") }
        }
    }

    @Test func offeredCodeMustBeTheControllersOwnHub() throws {
        let cases = try #require(at("pairing", "computer", "link_offer", "cases").array)
        #expect(cases.count == 4)
        for item in cases {
            let fields = try #require(item.object)
            let result = refusal {
                _ = try Mobile.checkOfferedCode(
                    fields["url"]?.string ?? "", controllerDevice: fields["controller_device"]?.string ?? "",
                    now: fields["now"]?.safeInteger ?? 0)
            }
            #expect((result?.rawValue ?? "ok") == fields["expect"]?.string, "\(fields["why"]?.string ?? "")")
        }
    }

    // MARK: The hub

    /// The controller's side of one pairing: its request and its frames.
    private struct Controller {
        let out: Mobile.OutgoingRequest
        var next: Int64 = 0
        var window = Mobile.ReplayWindow()

        mutating func frame(_ t: Mobile.MessageType, _ body: JSONOut, id: String = Mobile.newMessageID(), at: Int64) throws
            -> [UInt8] {
            let frame = try Mobile.sealFrame(keys: out.keys, counter: next, message: Mobile.message(t.rawValue, body: body, id: id, at: at))
            next += 1
            return Mobile.utf8(frame.json)
        }

        mutating func messages(_ texts: [String]) -> [Mobile.Message] {
            texts.compactMap { text in
                var receiver = Mobile.FrameReceiver(keys: out.keys, window: window) { _ in }
                guard let bytes = try? receiver.receive(Mobile.utf8(text)) else { return nil }
                window = receiver.window
                guard case .known(let message)? = try? Mobile.parseMessage(bytes) else { return nil }
                return message
            }
        }
    }

    private func request(_ hub: MobileHub, _ fixture: MobileHubTests.Fixture, reverse: Bool?) async throws
        -> (Controller, MobileHubTests.FakeConnection) {
        let code = try Mobile.parsePairingURL(try await hub.newCode(lan: []))
        let controller = Controller(out: try Mobile.controllerRequest(code: code, me: me, reverse: reverse, at: fixture.clock.now))
        let socket = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(controller.out.text), from: socket)
        return (controller, socket)
    }

    private func accept(_ messages: [Mobile.Message]) -> [String: JSON]? {
        messages.first { $0.t == .pairAccept }?.b
    }

    @Test func pressWithTheTickAnswersReverse() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let (madeController, socket) = try await request(hub, fixture, reverse: true)
        var controller = madeController
        let pending = fixture.events.all.compactMap { if case .pending(let request?) = $0 { request } else { nil } }.first
        #expect(pending?.reverse == true, "the dialog shows «И этот Mac будет видеть …»")
        await hub.decide(true, reverse: true)
        #expect(accept(controller.messages(socket.sent))?["reverse"]?.bool == true)

        // Unticked: `reverse: false`, and an offer afterwards is not taken.
        let other = MobileHubTests.Fixture()
        defer { other.cleanUp() }
        let second = other.hub()
        let (madeUnticked, line) = try await request(second, other, reverse: true)
        var unticked = madeUnticked
        await second.decide(true, reverse: false)
        #expect(accept(unticked.messages(line.sent))?["reverse"]?.bool == false)
        let code = try offeredURL(device: controllerDevice, now: other.clock.now)
        await second.received(try unticked.frame(.linkOffer, .object([("code", .string(code))]), id: "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1", at: other.clock.now), from: line)
        #expect(replyError(unticked.messages(line.sent), to: "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1") == "not_allowed")
    }

    /// Security pass 2026-12-09: unticked «И наоборот» on the controller is `reverse: false`, and the hub's own tick
    /// (on by default) must not turn it into a yes.
    @Test func requestThatSaysNoIsAnsweredNoWhateverTheTick() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let (madeController, socket) = try await request(hub, fixture, reverse: false)
        var controller = madeController
        await hub.decide(true, reverse: true)
        #expect(accept(controller.messages(socket.sent))?["reverse"]?.bool == false)
    }

    @Test func requestWithoutReverseIsAnsweredWithout() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let (madeController, socket) = try await request(hub, fixture, reverse: nil)
        var controller = madeController
        let pending = fixture.events.all.compactMap { if case .pending(let request?) = $0 { request } else { nil } }.first
        #expect(pending?.reverse == false, "no tick for a request that didn't ask")
        await hub.decide(true, reverse: true)
        let body = try #require(accept(controller.messages(socket.sent)))
        #expect(body["reverse"] == nil)
    }

    /// A code of the controller's own hub, as it would send it (`h` = its device id).
    private func offeredURL(device: String, now: Int64) throws -> String {
        try Mobile.pairingURL(Mobile.PairingCode(
            hub: device, hubKey: Mobile.KeyPair.generate().publicKey, secret: Libsodium.random(Mobile.secretBytes),
            expires: now + Mobile.codeLifetime, name: "MacBook Air", relay: "https://relay.example", lan: []))
    }

    private func replyError(_ messages: [Mobile.Message], to id: String) -> String? {
        guard let reply = messages.first(where: { $0.t == .reply && $0.re == id }) else { return "no reply" }
        if reply.b["ok"]?.bool == true { return nil }
        return reply.b["error"]?.object?["code"]?.string
    }

    @Test func linkOfferIsTakenOnceInTime() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let (madeController, socket) = try await request(hub, fixture, reverse: true)
        var controller = madeController
        await hub.decide(true, reverse: true)
        let now = fixture.clock.now

        // Another hub's code is refused; the offer stays open for the right one.
        let foreign = try offeredURL(device: "9999888877776666", now: now)
        await hub.received(try controller.frame(.linkOffer, .object([("code", .string(foreign))]), id: "b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1", at: now), from: socket)
        #expect(replyError(controller.messages(socket.sent), to: "b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1") == "invalid")

        let own = try offeredURL(device: controllerDevice, now: now)
        await hub.received(try controller.frame(.linkOffer, .object([("code", .string(own))]), id: "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2", at: now), from: socket)
        #expect(replyError(controller.messages(socket.sent), to: "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2") == nil)
        let offered = fixture.events.all.compactMap { event -> (String, String)? in
            if case let .linkOffered(code, _, computer) = event { (code, computer) } else { nil }
        }
        #expect(offered.count == 1 && offered.first?.0 == own && offered.first?.1 == controllerComputer)

        // Once only.
        await hub.received(try controller.frame(.linkOffer, .object([("code", .string(own))]), id: "b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3", at: now), from: socket)
        #expect(replyError(controller.messages(socket.sent), to: "b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3") == "not_allowed")
    }

    @Test func linkOfferAfterFiveMinutesIsNotTaken() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let (madeController, socket) = try await request(hub, fixture, reverse: true)
        var controller = madeController
        await hub.decide(true, reverse: true)
        fixture.clock.now += MobileHub.offerWindow + 1
        let own = try offeredURL(device: controllerDevice, now: fixture.clock.now)
        await hub.received(try controller.frame(.linkOffer, .object([("code", .string(own))]), id: "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1", at: fixture.clock.now), from: socket)
        #expect(replyError(controller.messages(socket.sent), to: "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1") == "not_allowed")
    }

    @Test func approvedCodePairsItsComputerWithNoPress() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let url = try await hub.newApprovedCode(
            lan: [], for: Mobile.Approval(why: .offer, computer: controllerComputer.lowercased(), device: controllerDevice))
        #expect(await hub.isNeeded)
        #expect(await hub.openRendezvous.count == 1, "its mailbox is read on the relay")
        let code = try Mobile.parsePairingURL(url)
        var controller = Controller(out: try Mobile.controllerRequest(code: code, me: me, reverse: nil, at: fixture.clock.now))
        let socket = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(controller.out.text), from: socket)

        #expect(!fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } }, "no six digits")
        #expect(fixture.events.all.contains { if case .linkedBack(let record) = $0 { record.phone.computer == controllerComputer } else { false } })
        let body = try #require(accept(controller.messages(socket.sent)))
        #expect(body["reverse"] == nil, "the request didn't ask")
        #expect(fixture.store.loadAll().records.first?.isComputer == true)
        #expect(await hub.openRendezvous.isEmpty, "used up")
    }

    @Test func approvedCodeTakenByAnotherComputerIsDead() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let url = try await hub.newApprovedCode(
            lan: [], for: Mobile.Approval(why: .offer, computer: "C0FFEE00-0000-4000-8000-0000000000AA", device: controllerDevice))
        let code = try Mobile.parsePairingURL(url)
        let out = try Mobile.controllerRequest(code: code, me: me, reverse: nil, at: fixture.clock.now)
        let socket = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(out.text), from: socket)
        #expect(socket.closed?.code == Mobile.CloseCode.pairingRefused.rawValue && socket.closed?.reason == "proof")
        #expect(fixture.store.loadAll().records.isEmpty)
        #expect(await hub.openRendezvous.isEmpty)
    }

    @Test func approvedCodeLeavesThePersonsCodeAlone() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let shown = try await hub.newCode(lan: [])
        _ = try await hub.newApprovedCode(
            lan: [], for: Mobile.Approval(why: .offer, computer: controllerComputer, device: controllerDevice))
        #expect(await hub.openRendezvous.count == 2)
        // A phone on the person's code still gets the six digits.
        let phone = try MobileHubTests.Phone(url: shown)
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: MobileHubTests.FakeConnection())
        #expect(fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } })
    }

    // MARK: Over the LAN

    @Test func controllerOffersItsCodeAfterReverse() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        defer { server.stop() }
        let url = try await hub.newCode(lan: ["127.0.0.1:\(port)"])

        let folder = FileManager.default.temporaryDirectory.appending(path: "mobile-both-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = me, clock = fixture.clock
        let client = MobileLinkClient(
            store: Mobile.LinkStore(folder: folder, machine: "MAC-B"), me: { me }, relayAuth: { nil },
            now: { clock.now }, lanWait: 2, pairWait: .seconds(20))
        let linking = Task { try await client.pair(url: url, reverse: true) { _ in } }
        try await waitFor { fixture.events.all.contains { if case .pending(.some) = $0 { true } else { false } } }
        await hub.decide(true, reverse: true)
        let record = try await linking.value
        #expect(await client.takeReverseAgreed(record.pairing))
        #expect(!(await client.takeReverseAgreed(record.pairing)), "asked once")

        let own = try offeredURL(device: controllerDevice, now: clock.now)
        #expect(await client.offer(own, on: record.pairing, within: 10))
        #expect(fixture.events.all.contains { if case .linkOffered(own, _, _) = $0 { true } else { false } })
        await client.stop()
    }

    private func waitFor(_ condition: @escaping () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await condition())
    }
}
