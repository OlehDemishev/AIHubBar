import Foundation
import Testing
@testable import AIHubBar

/// `push.prefs` (SPEC-mobile «Phone → hub»): kept with the pairing across restarts, answered `{ok: true}`, and obeyed by
/// the hub's pushes — a kind switched off is not pushed, quiet hours (also across midnight) hold back all but
/// `approval`, a pairing that never sent prefs gets everything.
struct MobilePushPrefsTests {
    typealias Phone = MobileHubTests.Phone
    typealias Fixture = MobileHubTests.Fixture
    typealias FakeConnection = MobileHubTests.FakeConnection
    typealias FakeRelay = MobileRelayTests.FakeRelay

    /// A phone paired over the LAN with a hub that has a relay; its socket is still open.
    private func paired(_ fixture: Fixture) async throws -> (MobileHub, FakeRelay, Phone, FakeConnection) {
        let hub = fixture.hub()
        let relay = FakeRelay()
        await hub.attach(relay: relay)
        var phone = try Phone(url: try await hub.newCode(lan: ["192.168.1.20:47321"]))
        let socket = FakeConnection()
        await hub.received(Mobile.utf8(try phone.request(at: fixture.clock.now).text), from: socket)
        await hub.decide(true)
        #expect(try phone.open(try #require(socket.sent.last)).t == .pairAccept)
        return (hub, relay, phone, socket)
    }

    private func prefs(_ events: [(String, Bool)], quiet: (Int64, Int64)? = nil) -> Mobile.JSONOut {
        var fields: [(String, Mobile.JSONOut)] = [("events", .object(events.map { ($0.0, .bool($0.1)) }))]
        if let quiet { fields.append(("quiet", .object([("from", .integer(quiet.0)), ("to", .integer(quiet.1))]))) }
        return .object(fields)
    }

    /// Sends `push.prefs` and returns the hub's answer.
    private func send(
        _ body: Mobile.JSONOut, _ hub: MobileHub, _ phone: inout Phone, _ socket: FakeConnection, _ fixture: Fixture
    ) async throws -> Mobile.Message {
        let id = Mobile.newMessageID()
        await hub.received(try phone.frame("push.prefs", body, id: id, at: fixture.clock.now), from: socket)
        let reply = try phone.open(try #require(socket.sent.last))
        #expect(reply.t == .reply && reply.re == id)
        return reply
    }

    private func body(_ kind: Mobile.PushBody.Kind) -> Mobile.PushBody {
        Mobile.PushBody(
            kind: kind, title: "Claude", text: "ClaudePult", computer: "C0FFEE00-0000-4000-8000-000000000001",
            request: kind == .approval ? "8d7f6e5d4c3b2a190807060504030201" : nil, session: "s-1")
    }

    /// Seconds since 1970 for an hour today in this Mac's time zone (the hub reads quiet hours in local time).
    private func local(hour: Int) throws -> Int64 {
        let date = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: hour, minute: 30)))
        return Int64(date.timeIntervalSince1970)
    }

    @Test func prefsAreKeptAndAnsweredOK() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let (hub, _, first, socket) = try await paired(fixture)
        var phone = first
        #expect(await hub.pairings.first?.push == nil)
        let reply = try await send(prefs([("limit", false), ("run", true)], quiet: (23, 8)), hub, &phone, socket, fixture)
        #expect(reply.b["ok"] == .bool(true) && reply.b["error"] == nil)
        let expected = Mobile.PushPrefs(events: ["limit": false, "run": true], quiet: Mobile.Quiet(from: 23, to: 8))
        #expect(await hub.pairings.first?.push == expected)
        #expect(await fixture.hub().pairings.first?.push == expected, "kept after a restart")
        _ = try await send(prefs([]), hub, &phone, socket, fixture)
        #expect(await fixture.hub().pairings.first?.push == Mobile.PushPrefs(events: [:], quiet: nil),
                "a new push.prefs replaces the old one, quiet hours included")
    }

    @Test func badPrefsAreInvalid() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let (hub, _, first, socket) = try await paired(fixture)
        var phone = first
        let reply = try await send(prefs([("approval", true)], quiet: (23, 24)), hub, &phone, socket, fixture)
        #expect(reply.b["error"]?.object?["code"] == .string("invalid"))
        #expect(await hub.pairings.first?.push == nil)
    }

    @Test func aKindSwitchedOffIsNotPushed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let (hub, relay, first, socket) = try await paired(fixture)
        var phone = first
        _ = try await send(prefs([("run", false), ("approval", false)]), hub, &phone, socket, fixture)
        await hub.closed(socket)
        await hub.push(body(.run))
        await hub.push(body(.approval))
        #expect(relay.pushes.isEmpty, "both switched off")
        await hub.push(body(.waiting))
        #expect(relay.pushes.map(\.kind) == [.waiting], "a kind the phone did not name is pushed")
    }

    @Test func quietHoursAcrossMidnight() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let (hub, relay, first, socket) = try await paired(fixture)
        var phone = first
        _ = try await send(prefs([], quiet: (23, 8)), hub, &phone, socket, fixture)
        await hub.closed(socket)
        for hour in [23, 0, 3, 7] {
            fixture.clock.now = try local(hour: hour)
            await hub.push(body(.waiting))
            await hub.push(body(.limit))
        }
        #expect(relay.pushes.isEmpty, "23:30 to 7:30 are quiet")
        fixture.clock.now = try local(hour: 3)
        await hub.push(body(.approval))
        #expect(relay.pushes.map(\.kind) == [.approval], "a permission request still comes")
        for hour in [8, 12, 22] {
            fixture.clock.now = try local(hour: hour)
            await hub.push(body(.waiting))
        }
        #expect(relay.pushes.map(\.kind) == [.approval, .waiting, .waiting, .waiting])
    }

    @Test func aPairingWithoutPrefsGetsEverything() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let (hub, relay, _, socket) = try await paired(fixture)
        await hub.closed(socket)
        for hour in [3, 12] {
            fixture.clock.now = try local(hour: hour)
            for kind in Mobile.PushBody.Kind.allCases { await hub.push(body(kind)) }
        }
        #expect(relay.pushes.map(\.kind) == Mobile.PushBody.Kind.allCases + Mobile.PushBody.Kind.allCases)
    }

    @Test func quietHoursAreHalfOpen() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func at(_ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: hour, minute: 59)))
        }
        let day = Mobile.PushPrefs(events: [:], quiet: Mobile.Quiet(from: 13, to: 15))
        #expect(try [12, 15, 16].allSatisfy { day.allows(.run, at: try at($0), calendar: calendar) })
        #expect(try [13, 14].allSatisfy { !day.allows(.run, at: try at($0), calendar: calendar) })
        let night = Mobile.PushPrefs(events: [:], quiet: Mobile.Quiet(from: 22, to: 6))
        #expect(try [22, 23, 0, 5].allSatisfy { !night.allows(.stuck, at: try at($0), calendar: calendar) })
        #expect(try [6, 12, 21].allSatisfy { night.allows(.stuck, at: try at($0), calendar: calendar) })
        let none = Mobile.PushPrefs(events: [:], quiet: Mobile.Quiet(from: 9, to: 9))
        #expect(try (0..<24).allSatisfy { none.allows(.limit, at: try at($0), calendar: calendar) }, "from == to: never quiet")
    }
}
