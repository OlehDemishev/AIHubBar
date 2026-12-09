import Foundation
import Network
import Testing
@testable import AIHubBar

/// «В этой сети» (SPEC-computers-relay way 3): a computer knocks on a hub it found over Bonjour, the hub shows its
/// code to copy there. Nothing secret goes over the LAN.
struct MobileLANKnockTests {
    private let air = "C0FFEE00-0000-4000-8000-0000000000A1"

    private func knocked(_ events: MobileHubTests.Events) -> [String] {
        events.all.compactMap { if case let .lanKnock(name, _) = $0 { name } else { nil } }
    }

    @Test func knockIsReadStrictly() throws {
        func refused(_ text: String) throws -> Bool {
            Mobile.LANKnock.parse(try Mobile.parseJSON(Mobile.utf8(text))) == nil
        }
        let made = try Mobile.parseJSON(Mobile.utf8(Mobile.LANKnock.message(name: "MacBook Air", computer: air)))
        let knock = try #require(made.object?["knock"].flatMap(Mobile.LANKnock.parse))
        #expect(knock.name == "MacBook Air" && knock.computer == air)
        #expect(try refused(#"{"name": "Air", "computer": "not-an-id"}"#))
        #expect(try refused(#"{"computer": "\#(air)"}"#))
        #expect(try refused(#"{"name": "  ", "computer": "\#(air)"}"#))
        #expect(try refused(#"{"name": "Air\nMini", "computer": "\#(air)"}"#))
        #expect(try refused(#"{"name": "\#(String(repeating: "я", count: 65))", "computer": "\#(air)"}"#), "130 bytes")
        #expect(try refused(#"["Air"]"#))
        #expect(Mobile.LANKnock.parseAnswer(Mobile.LANKnock.answer(.shown)) == .shown)
        #expect(Mobile.LANKnock.parseAnswer(Mobile.LANKnock.answer(.busy)) == .busy)
        #expect(Mobile.LANKnock.parseAnswer(#"{"knock": "code"}"#) == nil)
    }

    @Test func hubShowsItsCodeOncePerHalfMinute() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let first = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "MacBook Air", computer: air)), from: first)
        #expect(first.sent == [Mobile.LANKnock.answer(.shown)])
        #expect(first.closed?.code == Mobile.CloseCode.pairingRefused.rawValue, "one answer, then the socket goes")
        #expect(knocked(fixture.events) == ["MacBook Air"])

        fixture.clock.now += 10
        let second = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "Someone", computer: air)), from: second)
        #expect(second.sent == [Mobile.LANKnock.answer(.busy)])
        #expect(knocked(fixture.events) == ["MacBook Air"])

        fixture.clock.now += Mobile.LANKnock.everySeconds
        let third = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "MacBook Air", computer: air)), from: third)
        #expect(third.sent == [Mobile.LANKnock.answer(.shown)])
        #expect(knocked(fixture.events) == ["MacBook Air", "MacBook Air"])
        #expect(!(await hub.isNeeded), "a knock makes no code by itself")
    }

    /// Security pass 2026-12-09: a knock through the relay or the mailbox is not one (anyone with the hub's id could
    /// send it from anywhere); it goes on like any other unbound frame and is refused as an unknown pairing.
    @Test func knockOnlyComesOverTheLAN() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let line = MobileRelayTests.RelayLine()
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "Mac mini", computer: air)), from: line)
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "Mac mini", computer: air)), from: MobileMailbox())
        #expect(line.sent.isEmpty)
        #expect(knocked(fixture.events).isEmpty)
    }

    @Test func hubRefusesItselfAndBadKnocks() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let itself = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "Mac mini", computer: fixture.identity.computer)), from: itself)
        #expect(itself.sent.isEmpty && itself.closed?.code == Mobile.CloseCode.pairingRefused.rawValue)
        let bad = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(#"{"knock": {"name": "Air"}}"#), from: bad)
        #expect(bad.sent.isEmpty && bad.closed?.code == Mobile.CloseCode.pairingRefused.rawValue)
        #expect(knocked(fixture.events).isEmpty)
        // A refused knock doesn't count against the next one.
        let good = MobileHubTests.FakeConnection()
        await hub.received(Mobile.utf8(Mobile.LANKnock.message(name: "MacBook Air", computer: air)), from: good)
        #expect(good.sent == [Mobile.LANKnock.answer(.shown)])
    }

    @Test func knockGoesOverTheLANSocket() async throws {
        let fixture = MobileHubTests.Fixture()
        defer { fixture.cleanUp() }
        let hub = fixture.hub()
        let server = try MobileLANServer(hub: hub, port: 0, loopbackOnly: true)
        let port = try await server.start()
        defer { server.stop() }
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: try #require(NWEndpoint.Port(rawValue: port)))
        let address = await Mobile.LANKnock.address(of: endpoint)
        #expect(address == "127.0.0.1:\(port)")
        let answer = await Mobile.LANKnock.send(name: "MacBook Air", computer: air, to: "127.0.0.1:\(port)")
        #expect(answer == .shown)
        #expect(knocked(fixture.events) == ["MacBook Air"])
        #expect(await Mobile.LANKnock.send(name: "MacBook Air", computer: air, to: "127.0.0.1:\(port)") == .busy)
    }

    @Test func noHubAnswersNil() async throws {
        // A port nobody listens on: refused at once, or the time runs out.
        #expect(await Mobile.LANKnock.send(name: "MacBook Air", computer: air, to: "127.0.0.1:9", within: 2) == nil)
        #expect(await Mobile.LANKnock.send(name: "MacBook Air", computer: air, to: "not an address") == nil)
    }
}
