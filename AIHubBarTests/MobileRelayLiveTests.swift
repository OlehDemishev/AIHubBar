import Foundation
import Testing
@testable import AIHubBar

/// The hub against a real relay run locally (AIHubBar-mobile `relay/`, `wrangler dev --local`) and the phone's side
/// from AIHubBar-mobile `protocol/ts` — off unless `AIHB_RELAY_E2E` names a folder (pass it to xcodebuild as
/// `TEST_RUNNER_AIHB_RELAY_E2E=<folder>`). The phone's script writes `relay.txt` (the relay's URL) there; this test
/// writes `code.txt`, presses «Привязать» when the phone's request comes through the mailbox, answers the phone's
/// commands, pushes a permission request every 2 s while the phone is away, and ends when the phone unpairs.
struct MobileRelayLiveTests {
    static let folder = ProcessInfo.processInfo.environment["AIHB_RELAY_E2E"]

    /// Approves every `approval.answer`, else what `BasicHandler` says.
    struct Handler: Mobile.HubHandler {
        let basic: Mobile.BasicHandler

        func state(for pairing: Mobile.PairingRecord) async -> Mobile.JSONOut {
            await basic.state(for: pairing)
        }

        func answer(_ command: Mobile.HubCommand, to message: Mobile.Message, from pairing: Mobile.PairingRecord) async
            -> (Mobile.MessageType, Mobile.JSONOut)? {
            if case .approvalAnswer(let id, let allow, _, _, _) = command {
                AppLog.info("Mobile live test: \(allow ? "allow" : "deny") \(id)")
                return (.reply, .object([("ok", .bool(true)), ("note", .string(allow ? "Разрешено" : "Отклонено"))]))
            }
            return await basic.answer(command, to: message, from: pairing)
        }
    }

    @Test(.enabled(if: folder != nil), .timeLimit(.minutes(4)))
    func pairTalkPushAndUnpairThroughTheRelay() async throws {
        let folder = URL(filePath: try #require(Self.folder))
        let relayFile = folder.appending(path: "relay.txt")
        for _ in 0..<600 where !FileManager.default.fileExists(atPath: relayFile.path) {
            try await Task.sleep(for: .milliseconds(200))
        }
        let url = try #require(Mobile.RelaySetting.usable(try String(contentsOf: relayFile, encoding: .utf8)))
        let store = Mobile.PairingStore(folder: folder.appending(path: "hub-pairings"), machine: "LIVE")
        let identity = Mobile.HubIdentity(
            device: Mobile.hex(Libsodium.random(8)), computer: "C0FFEE00-0000-4000-8000-0000000000AA", keys: .generate())
        let events = MobileHubTests.Events()
        let hub = MobileHub(
            identity: identity, store: store,
            handler: Handler(basic: Mobile.BasicHandler(computer: identity.computer, name: "Live Mac")),
            info: Mobile.HubInfo(name: "Live Mac", relay: url, app: "0.0.0"), events: { events.add($0) })
        let relay = MobileRelay(url: url, device: identity.device, keychain: .none)
        await relay.attach(hub)
        await hub.attach(relay: relay)
        #expect(await relay.ensureDevice(), "registered before the first code")

        let code = try await hub.newCode(lan: [])
        try Data((code + "\n").utf8).write(to: folder.appending(path: "code.txt"))
        await relay.watchRendezvous()

        // The phone's request comes through the mailbox: «Привязать».
        for _ in 0..<600 where !events.all.contains(where: { if case .pending(_?) = $0 { true } else { false } }) {
            try await Task.sleep(for: .milliseconds(200))
        }
        await hub.decide(true)
        #expect(events.all.contains { if case .paired = $0 { true } else { false } })
        let pairing = try #require(await hub.pairings.first)
        try Data(pairing.pairing.utf8).write(to: folder.appending(path: "paired.txt"))

        // Until the phone unpairs: a permission request now and then, pushed while the phone is away.
        var pushes = 0
        while !(await hub.pairings.isEmpty) {
            try await Task.sleep(for: .seconds(2))
            pushes += 1
            await hub.push(Mobile.PushBody(
                kind: .approval, title: "Claude просит разрешение", text: "ClaudePult: Bash: npm test",
                computer: identity.computer, request: UUID().uuidString.lowercased(), session: "live-session"))
        }
        #expect(events.all.contains(.unpaired(pairing.pairing)))
        try await Task.sleep(for: .seconds(3)) // the relay removal after the unpair
        await relay.stop()
        try Data("\(pushes)\n".utf8).write(to: folder.appending(path: "hub-done.txt"))
    }
}
