import Foundation

/// One connection the hub talks over: a LAN WebSocket or a pairing's socket on the relay. Text messages only.
protocol MobileConnection: AnyObject, Sendable {
    func send(_ text: String)
    func close(code: UInt16, reason: String)
    /// A pairing's socket on the relay (`MobileRelayLine`), not one on the LAN.
    var isRelay: Bool { get }
}

extension MobileConnection {
    var isRelay: Bool { false }
}

/// A pairing request that came through the relay's mailbox (README «Pairing through the relay»): there is no socket to
/// answer on. `pair.accept` goes on the pairing's relay socket after the press; a refusal goes nowhere.
final class MobileMailbox: MobileConnection {
    func send(_ text: String) {}
    func close(code: UInt16, reason: String) {}
}

extension Mobile {
    /// Close codes from the hub (README «Same network»).
    enum CloseCode: UInt16, Sendable {
        case unpaired = 4000
        case otherPairing = 4001
        case notText = 4002
        case pairingRefused = 4003
        case unknownPairing = 4004
        /// From the relay, not the hub (README «Pro»): the pairing is beyond the free tier and neither device has Pro
        /// or its free days. Trying again soon can't help: the relay is left out for `Mobile.relayProPause`.
        case proRequired = 4402
    }

    /// Who this hub is: its relay device id (16 hex), the computer's id, its long-term key pair.
    struct HubIdentity: Sendable {
        let device: String
        let computer: String
        let keys: KeyPair
    }

    /// What can change while the app runs.
    struct HubInfo: Sendable {
        var name: String
        var relay: String
        var app: String
    }

    /// A phone's request waiting for «Привязать» on the Mac.
    struct PendingPairing: Sendable, Equatable {
        let name: String
        let platform: Platform
        let model: String
        /// Six digits.
        let digits: String
        /// A computer that will offer the reverse pairing: the dialog shows «и этот компьютер будет видеть …» ticked.
        var reverse = false
    }

    enum HubEvent: Sendable, Equatable {
        /// A request to show with its six digits, or none any more.
        case pending(PendingPairing?)
        /// A second request for one code: «Кто-то ещё пытается привязаться — сделайте новый код».
        case conflict
        case paired(PairingRecord)
        /// Paired on an approved code, with no press (README «Without the six digits»): the computer that offered to
        /// see this one now does.
        case linkedBack(PairingRecord)
        /// A controller this hub agreed to see back sent its own hub's code (`link.offer`): pair with it as a
        /// controller, no press there (README «Both ways in one step»).
        case linkOffered(code: String, name: String, computer: String)
        /// A computer in this network asked for this hub's code (`LANKnock`): the person is shown a fresh one to copy.
        case lanKnock(name: String, computer: String)
        /// After the press, the pairing could not be made: through the relay only, and the relay refused or was away.
        case failed(RelayRegistration)
        case unpaired(String)
        /// Pairings dropped because their file could not be trusted.
        case lost([String])
    }

    /// What the rest of the app answers: the state and the commands.
    protocol HubHandler: Sendable {
        /// The body of `state`: `{rev, c}`.
        func state(for pairing: PairingRecord) async -> JSONOut
        /// The answer to a command (`reply`, `run.log`, `economics`); nil when there is none.
        func answer(_ command: HubCommand, to message: Message, from pairing: PairingRecord) async
            -> (MessageType, JSONOut)?
        /// An answer in several messages (`companion.answer`, `companion.audio`, README «The companion»): each but the
        /// last handed to `part` as it comes, the last returned.
        func stream(_ command: HubCommand, from pairing: PairingRecord,
                    part: @escaping @Sendable (MessageType, JSONOut) async -> Void) async -> (MessageType, JSONOut)
    }

    /// Commands a pairing may send in a minute (SPEC-mobile «Phone → hub»).
    static let commandsPerMinute = 30
    /// Every message of a paired phone, commands or not: a `sync` rebuilds the state and `run.log` reads a whole log,
    /// so a phone app gone wrong must not be able to ask without end.
    static let messagesPerMinute = 240
}

/// The hub's side of every pairing over whatever carries the frames (README «Pairing», «Same network»): pairing
/// requests and the press, frames opened through each pairing's window, `hello`, `sync`, commands checked for time,
/// rate and shape before the handler sees them, `unpair`.
actor MobileHub {
    private var identity: Mobile.HubIdentity
    private let store: Mobile.PairingStore
    private let handler: any Mobile.HubHandler
    private var info: Mobile.HubInfo
    private let now: @Sendable () -> Int64
    private let events: @Sendable (Mobile.HubEvent) -> Void
    /// Where pairing and unpairing are written: «Журнал» (`AppLog`); tests read them here.
    private let journal: @Sendable (String) -> Void

    private var sessions: [String: Mobile.PairingSession] = [:]
    private var bound: [ObjectIdentifier: (connection: any MobileConnection, pairing: String)] = [:]
    private var code: Mobile.OpenCode?
    /// Codes approved for one computer (README «Without the six digits»), apart from the code the person has open.
    private var offered: [Mobile.OpenCode] = []
    /// Controllers told `reverse: true` in `pair.accept`, by pairing: when, and whether their `link.offer` was taken.
    private var reverseAgreed: [String: (at: Int64, taken: Bool)] = [:]
    private var pending: (request: Mobile.PairRequest, connection: any MobileConnection)?
    private var commandTimes: [String: [Int64]] = [:]
    private var messageTimes: [String: [Int64]] = [:]
    /// When the last knock over the LAN was acted on (`LANKnock.everySeconds`).
    private var lastKnock: Int64?
    private var relay: (any MobileRelayRoute)?
    /// How long «Привязать» on the LAN waits for the relay before `pair.accept` (README «Relay»: an unreachable relay
    /// doesn't hold the LAN up; the registration goes on in the background).
    private let relayWait: Duration

    init(
        identity: Mobile.HubIdentity, store: Mobile.PairingStore, handler: any Mobile.HubHandler, info: Mobile.HubInfo,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        relayWait: Duration = .seconds(3),
        events: @escaping @Sendable (Mobile.HubEvent) -> Void = { _ in },
        journal: @escaping @Sendable (String) -> Void = { AppLog.info($0) }
    ) {
        self.relayWait = relayWait
        self.journal = journal
        self.identity = identity
        self.store = store
        self.handler = handler
        self.info = info
        self.now = now
        self.events = events
        let loaded = store.loadAll()
        for record in loaded.records {
            if let session = Mobile.PairingSession(record: record, store: store) { sessions[record.pairing] = session }
        }
        if !loaded.lost.isEmpty {
            AppLog.info("Mobile: \(loaded.lost.count) pairing(s) dropped, their files could not be trusted")
            events(.lost(loaded.lost))
        }
    }

    var pairings: [Mobile.PairingRecord] {
        sessions.values.map(\.record).sorted { $0.paired < $1.paired }
    }

    /// Whether anything needs the server: an open code or a pairing.
    var isNeeded: Bool {
        code != nil || !liveOffered.isEmpty || !sessions.isEmpty
    }

    private var liveOffered: [Mobile.OpenCode] {
        offered.filter { !$0.dead && $0.expires >= now() }
    }

    func update(_ info: Mobile.HubInfo) {
        self.info = info
    }

    /// The relay to use from now on (nil: the LAN only); every kept pairing gets its socket there.
    func attach(relay: (any MobileRelayRoute)?) {
        self.relay = relay
        guard let relay else { return }
        for target in sessions.values.compactMap({ Mobile.RelayTarget($0.record) }) {
            Task { _ = await relay.connect(target) }
        }
    }

    /// The relay took a new device id for this Mac (its id was taken there): every new code carries it.
    func setDevice(_ device: String) {
        identity = Mobile.HubIdentity(device: device, computer: identity.computer, keys: identity.keys)
    }

    /// The open codes' rendezvous mailboxes, read while a code is open — also while a request waits for the press, so
    /// a second one there is a `conflict` as on the LAN. The approved codes' mailboxes come after the person's code.
    var openRendezvous: [String] {
        var all: [String] = []
        if let code, !code.dead, code.expires >= now() { all.append(code.rendezvous) }
        return all + liveOffered.map(\.rendezvous)
    }

    /// A pairing request read from the relay's mailbox.
    func mailboxRequest(_ sealed: String) async {
        await pairRequest(sealed, from: MobileMailbox())
    }

    // MARK: Pairing

    /// A new code (any earlier one and its waiting request are dropped); returns what the QR code says.
    func newCode(lan: [String]) throws(Mobile.Refusal) -> String {
        dropPending()
        let made = try Mobile.OpenCode.make(
            hubID: identity.device, hub: identity.keys, name: info.name, relay: info.relay, lan: lan, now: now())
        code = made.code
        return made.url
    }

    func cancelCode() {
        dropPending()
        code = nil
    }

    /// A code approved for one computer (README «Without the six digits»): its request pairs with no six digits and no
    /// press. The person's own open code, if any, stays as it is.
    func newApprovedCode(lan: [String], for approval: Mobile.Approval) throws(Mobile.Refusal) -> String {
        offered.removeAll { $0.dead || $0.expires < now() }
        let made = try Mobile.OpenCode.make(
            hubID: identity.device, hub: identity.keys, name: info.name, relay: info.relay, lan: lan, now: now(),
            approved: approval)
        offered.append(made.code)
        return made.url
    }

    /// The person's answer to the waiting request: «Привязать» or not. After «Привязать» the pairing is registered on
    /// the relay before `pair.accept` goes out on any route (README «Relay»): on the LAN the hub answers even when the
    /// relay is away (and registers it in the background); a request from the mailbox needs the relay.
    /// `reverse`: a computer that asked to be seen back keeps «и этот компьютер будет видеть …» ticked.
    func decide(_ accept: Bool, reverse: Bool = true) async {
        guard let waiting = pending, let open = code else { return }
        pending = nil
        events(.pending(nil))
        guard accept else {
            reject(waiting.request, .declined, secret: open.secret, on: waiting.connection)
            // «Отклонить» ends the code: the same request sent again must not bring the question back.
            code = nil
            return
        }
        code = nil
        // Only a request that asked to be seen back can be: `reverse: false` (the other side unticked it) stays false.
        await complete(waiting.request, open: open, on: waiting.connection,
                       reverse: waiting.request.reverse.map { $0 && reverse }, approved: false)
    }

    /// The pairing made after the press, or at once on an approved code: kept, registered on the relay, `pair.accept`.
    private func complete(
        _ request: Mobile.PairRequest, open: Mobile.OpenCode, on connection: any MobileConnection, reverse: Bool?,
        approved: Bool
    ) async {
        let waiting = (request: request, connection: connection)
        guard let keys = try? open.sessionKeys(for: request) else { return }
        var record = Mobile.PairingRecord(
            pairing: keys.pairing,
            phone: .init(device: request.device, name: request.name, platform: request.platform.rawValue,
                         model: request.model, app: request.app, computer: request.computer),
            phoneKey: Libsodium.base64URL(request.phoneKey), tx: Libsodium.base64URL(keys.tx),
            rx: Libsodium.base64URL(keys.rx), paired: now(), next: 0, window: Mobile.ReplayWindow(),
            relay: open.relayID(for: request))
        if approved, let approval = open.approved {
            record.consent = .init(why: approval.why.rawValue, from: approval.from, at: now())
        }
        do {
            try store.save(record)
        } catch {
            AppLog.error("Mobile: the pairing with \(request.name) could not be written: \(error)")
            reject(request, .busy, secret: open.secret, on: waiting.connection)
            return
        }
        guard let session = Mobile.PairingSession(record: record, store: store) else { return }
        sessions[record.pairing] = session
        let viaMailbox = waiting.connection is MobileMailbox
        var line = waiting.connection
        if let relay, let target = Mobile.RelayTarget(record) {
            // Through the mailbox the relay is the only route, so its answer is waited for; on the LAN only briefly.
            let registered = viaMailbox ? await relay.register(target)
                : await Mobile.first(within: relayWait, otherwise: .unreachable) { await relay.register(target) }
            if viaMailbox {
                guard registered == .registered, let opened = await relay.connect(target) else {
                    AppLog.info("Mobile: pairing with \(request.name) through the relay failed: \(registered)")
                    forget(record.pairing, by: nil)
                    if !approved { events(.failed(registered == .registered ? .unreachable : registered)) }
                    return
                }
                line = opened
            } else if registered != .taken, registered != .full {
                Task { _ = await relay.connect(target) }
            }
        } else if viaMailbox {
            forget(record.pairing, by: nil)
            if !approved { events(.failed(.unreachable)) }
            return
        }
        guard sessions[record.pairing] != nil else { return } // unpaired while the relay answered
        bound[ObjectIdentifier(line)] = (line, record.pairing)
        // «и наоборот»: a controller told yes may send its own hub's code once, within five minutes (`link.offer`).
        let accept = Mobile.pairAccept(
            hub: identity.device, hubName: info.name, computer: identity.computer, relay: info.relay,
            request: request.hash, reverse: reverse, at: now())
        if reverse == true, request.platform.isComputer { reverseAgreed[record.pairing] = (now(), false) }
        send(accept, to: record.pairing, on: [line])
        journal(Mobile.Journal.paired(request.name, platform: request.platform.rawValue, relay: viaMailbox))
        if let consent = record.consent {
            journal("Mobile: \(request.name) paired with no press (\(consent.why)\(consent.from.map { " from " + $0 } ?? ""))")
        }
        ActionJournal.record(.phonePaired, title: request.name,
                             detail: record.consent?.why == "ssh" ? "\(request.platform.rawValue) · ssh" : request.platform.rawValue)
        events(approved ? .linkedBack(record) : .paired(record))
    }

    /// How long after `pair.accept {reverse: true}` the controller's `link.offer` is taken.
    static let offerWindow: Int64 = 300

    /// `link.offer` (README «Both ways in one step»): taken once, from a controller told `reverse: true` at most five
    /// minutes ago, when the code is that controller's own hub's and still valid.
    private func linkOffer(_ url: String, pairing: String) -> Mobile.JSONOut {
        guard let record = sessions[pairing]?.record, record.isComputer, let computer = record.phone.computer,
              let agreed = reverseAgreed[pairing], !agreed.taken, now() - agreed.at <= Self.offerWindow else {
            return Mobile.reply(ok: false, error: "not_allowed")
        }
        do {
            _ = try Mobile.checkOfferedCode(url, controllerDevice: record.phone.device, now: now())
        } catch {
            return Mobile.reply(ok: false, error: "invalid")
        }
        reverseAgreed[pairing] = (agreed.at, true)
        journal("Mobile: \(record.phone.name) offered its own code; pairing back")
        events(.linkOffered(code: url, name: record.phone.name, computer: computer))
        return Mobile.reply(ok: true)
    }

    private func dropPending() {
        if let waiting = pending, let open = code {
            reject(waiting.request, .expired, secret: open.secret, on: waiting.connection)
            pending = nil
            events(.pending(nil))
        }
    }

    private func pairRequest(_ sealed: String, from connection: any MobileConnection) async {
        if await approvedRequest(sealed, from: connection) { return }
        guard var open = code else {
            connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: "no open code")
            return
        }
        let request: Mobile.PairRequest
        do {
            request = try open.offer(sealed, now: now())
            // A computer pairing with itself (README «Computers as controllers»): refused, the code stays as it was.
            if Mobile.sameComputer(request.computer, identity.computer) {
                connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: Mobile.Refusal.shape.rawValue)
                return
            }
            code = open
        } catch .conflict {
            code = open
            // Both are answered and dropped; the person makes a new code (README «The six digits»).
            if let second = try? Mobile.openPairRequest(
                sealed: sealed, hub: identity.keys, secret: open.secret, expires: open.expires, now: now()) {
                reject(second, .conflict, secret: open.secret, on: connection)
            }
            if let waiting = pending {
                reject(waiting.request, .conflict, secret: open.secret, on: waiting.connection)
                pending = nil
                events(.pending(nil))
            }
            connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: Mobile.Refusal.conflict.rawValue)
            events(.conflict)
            return
        } catch {
            connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: error.rawValue)
            return
        }
        let isNew = pending?.request != request
        pending = (request, connection)
        if isNew {
            events(.pending(Mobile.PendingPairing(
                name: request.name, platform: request.platform, model: request.model, digits: open.sas(for: request),
                reverse: request.reverse == true)))
        }
    }

    /// A request on one of the approved codes, if it is for one: paired at once when it is the computer the code was
    /// made for, else refused and the code is dead. False when no approved code is this request's.
    private func approvedRequest(_ sealed: String, from connection: any MobileConnection) async -> Bool {
        offered.removeAll { $0.dead || $0.expires < now() }
        for index in offered.indices {
            var candidate = offered[index]
            let request: Mobile.PairRequest
            do {
                request = try candidate.offer(sealed, now: now())
            } catch {
                // Another code's request opens to a wrong proof here and leaves this code as it was.
                guard candidate.dead else { continue }
                offered.remove(at: index)
                journal("Mobile: an approved code was taken by another device; it is dead")
                connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: error.rawValue)
                return true
            }
            offered.remove(at: index)
            if Mobile.sameComputer(request.computer, identity.computer) {
                connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: Mobile.Refusal.shape.rawValue)
                return true
            }
            await complete(request, open: candidate, on: connection, reverse: request.reverse, approved: true)
            return true
        }
        return false
    }

    /// `pair.reject` sealed with the keys of a pairing that is not kept.
    private func reject(
        _ request: Mobile.PairRequest, _ reason: Mobile.RejectReason, secret: [UInt8], on connection: any MobileConnection
    ) {
        guard let keys = try? Mobile.hubSessionKeys(hub: identity.keys, phoneKey: request.phoneKey, secret: secret),
              var session = Mobile.PairingSession(record: Mobile.PairingRecord(
                  pairing: keys.pairing, phone: .init(device: "", name: "", platform: "", model: "", app: ""),
                  phoneKey: "", tx: Libsodium.base64URL(keys.tx), rx: Libsodium.base64URL(keys.rx), paired: 0, next: 0,
                  window: Mobile.ReplayWindow()), store: nil) else { return }
        if let frame = try? session.seal(Mobile.pairReject(reason, at: now())) { connection.send(frame) }
    }

    // MARK: Unpairing

    /// Removes a pairing here: the phone is told and its sockets closed.
    func unpair(_ pairing: String) {
        send(Mobile.message(Mobile.MessageType.unpair.rawValue, body: .object([]), at: now()), to: pairing)
        forget(pairing, by: .mac)
    }

    /// Everything of a pairing goes: here, and on the relay (which closes the phone's socket there with 4000). `side`:
    /// who unpaired; nil — a pairing that was never finished, dropped without an event.
    private func forget(_ pairing: String, by side: Mobile.Journal.Side?) {
        let target = sessions[pairing].flatMap { Mobile.RelayTarget($0.record) }
        let name = sessions[pairing]?.record.phone.name
        for (key, entry) in bound where entry.pairing == pairing {
            if !entry.connection.isRelay {
                entry.connection.close(code: Mobile.CloseCode.unpaired.rawValue, reason: "unpaired")
            }
            bound[key] = nil
        }
        sessions[pairing] = nil
        reverseAgreed[pairing] = nil
        commandTimes[pairing] = nil
        messageTimes[pairing] = nil
        store.remove(pairing)
        if let relay, let target {
            // A moment for a sealed `unpair` just sent on the relay socket to leave before the relay drops the pairing.
            Task {
                try? await Task.sleep(for: .seconds(2))
                await relay.disconnect(relay: target.relay)
            }
        }
        if let side {
            journal(name.map { Mobile.Journal.unpaired($0, by: side) } ?? "Mobile: unpaired \(pairing.prefix(8))")
            ActionJournal.record(.phoneUnpaired, title: name ?? String(pairing.prefix(8)), origin: side == .mac ? .mac : .phone(name ?? ""))
            events(.unpaired(pairing))
        } else {
            journal(Mobile.Journal.pairingDropped(name ?? String(pairing.prefix(8))))
        }
    }

    // MARK: Connections

    func closed(_ connection: any MobileConnection) {
        bound[ObjectIdentifier(connection)] = nil
        if let waiting = pending, waiting.connection === connection {
            pending = nil
            events(.pending(nil))
        }
    }

    /// One text message from a connection.
    func received(_ text: [UInt8], from connection: any MobileConnection) async {
        guard let value = try? Mobile.parseJSON(text), let object = value.object else {
            connection.close(code: Mobile.CloseCode.notText.rawValue, reason: "not JSON")
            return
        }
        let key = ObjectIdentifier(connection)
        if bound[key] == nil, object["p"] == nil, object["rv"]?.string != nil, let sealed = object["sealed"]?.string {
            await pairRequest(sealed, from: connection)
            return
        }
        // A knock comes only on the LAN: through the relay anyone who knows the hub's id could send one.
        if bound[key] == nil, object["p"] == nil, let knock = object["knock"], !connection.isRelay,
           !(connection is MobileMailbox) {
            lanKnock(knock, from: connection)
            return
        }
        let pairing = object["p"]?.string ?? ""
        if let entry = bound[key], entry.pairing != pairing {
            connection.close(code: Mobile.CloseCode.otherPairing.rawValue, reason: "another pairing")
            return
        }
        guard var session = sessions[pairing] else {
            connection.close(code: Mobile.CloseCode.unknownPairing.rawValue, reason: "unknown pairing")
            return
        }
        let envelope: Mobile.Envelope
        do {
            envelope = try session.open(text)
            sessions[pairing] = session
        } catch {
            // A refused frame is dropped without an answer; one whose window could not be written is not acted on.
            if !(error is Mobile.Refusal) { AppLog.error("Mobile: a frame's window could not be written: \(error)") }
            return
        }
        bound[key] = (connection, pairing)
        // Past the limit nothing is answered, not even a refusal: an answer is work too.
        guard allow(pairing, in: &messageTimes, limit: Mobile.messagesPerMinute) else { return }
        switch envelope {
        case .unknown(_, let id):
            send(Mobile.unknownReply(to: id, at: now()), to: pairing, on: [connection])
        case .known(let message):
            await handle(message, pairing: pairing, connection: connection)
        }
    }

    /// «В этой сети» (`LANKnock`): a computer here asks to be shown this hub's code. Nothing secret goes back; the
    /// socket is closed after the one answer.
    private func lanKnock(_ body: Mobile.JSON, from connection: any MobileConnection) {
        guard let knock = Mobile.LANKnock.parse(body), !Mobile.sameComputer(knock.computer, identity.computer) else {
            connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: Mobile.Refusal.shape.rawValue)
            return
        }
        let at = now()
        if let last = lastKnock, at - last < Mobile.LANKnock.everySeconds, at >= last {
            connection.send(Mobile.LANKnock.answer(.busy))
            connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: "busy")
            return
        }
        lastKnock = at
        journal("Mobile: \(knock.name) in this network asked for a code")
        events(.lanKnock(name: knock.name, computer: knock.computer))
        connection.send(Mobile.LANKnock.answer(.shown))
        connection.close(code: Mobile.CloseCode.pairingRefused.rawValue, reason: "shown")
    }

    private func handle(_ message: Mobile.Message, pairing: String, connection: any MobileConnection) async {
        let command: Mobile.HubCommand
        do {
            command = try Mobile.hubCommand(message)
        } catch {
            reply(error: "invalid", to: message, pairing: pairing, on: connection)
            return
        }
        if case .notForHub = command { return }
        do {
            try Mobile.checkCommandTime(message, now: now())
        } catch {
            send(Mobile.expiredReply(to: message.id, at: now()), to: pairing, on: [connection])
            return
        }
        if message.t.isCommand, !allowCommand(pairing) {
            reply(error: "rate_limited", to: message, pairing: pairing, on: connection)
            return
        }
        switch command {
        case .companionAsk, .companionSpeech:
            // Not commands (they change nothing), but each asks a model or OpenAI: the commands' rate applies.
            guard allowCommand(pairing) else {
                reply(error: "rate_limited", to: message, pairing: pairing, on: connection)
                return
            }
            guard let record = sessions[pairing]?.record else { return }
            // Answered while other messages go on: an answer takes seconds.
            let re = message.id
            let handler = handler
            Task { [weak self] in
                let last = await handler.stream(command, from: record) { [weak self] t, body in
                    await self?.part(t, body, re: re, pairing: pairing, on: connection)
                }
                await self?.part(last.0, last.1, re: re, pairing: pairing, on: connection)
            }
        case .hello:
            send(Mobile.message(Mobile.MessageType.hello.rawValue, body: helloBody, re: message.id, at: now()),
                 to: pairing, on: [connection])
        case .sync:
            guard let record = sessions[pairing]?.record else { return }
            let state = await handler.state(for: record)
            send(Mobile.message(Mobile.MessageType.state.rawValue, body: state, re: message.id, at: now()),
                 to: pairing, on: [connection])
        case .unpair:
            forget(pairing, by: .phone)
        case let .linkOffer(url):
            send(Mobile.message(Mobile.MessageType.reply.rawValue, body: linkOffer(url, pairing: pairing),
                                re: message.id, at: now()),
                 to: pairing, on: [connection])
        case .pushPrefs where sessions[pairing]?.record.isComputer == true:
            // A computer keeps its socket open and is never pushed to.
            reply(error: "not_allowed", to: message, pairing: pairing, on: connection)
        case let .pushPrefs(events, quiet):
            // Kept with the pairing here, since the hub is the one that pushes.
            let ok: Bool
            do {
                try sessions[pairing]?.setPush(Mobile.PushPrefs(events: events, quiet: quiet))
                ok = sessions[pairing] != nil
                if let name = sessions[pairing]?.record.phone.name {
                    journal("Mobile: push settings set from \(Mobile.Journal.phone(name))")
                }
            } catch {
                AppLog.error("Mobile: push settings could not be written: \(error)")
                ok = false
            }
            send(Mobile.message(Mobile.MessageType.reply.rawValue, body: Mobile.reply(ok: ok, error: ok ? nil : "failed"),
                                re: message.id, at: now()),
                 to: pairing, on: [connection])
        default:
            guard let record = sessions[pairing]?.record,
                  let answer = await handler.answer(command, to: message, from: record) else { return }
            send(Mobile.message(answer.0.rawValue, body: answer.1, re: message.id, at: now()),
                 to: pairing, on: [connection])
        }
    }

    /// One message of an answer in several (`stream`), on the connection the question came on.
    private func part(_ t: Mobile.MessageType, _ body: Mobile.JSONOut, re: String, pairing: String, on connection: any MobileConnection) {
        send(Mobile.message(t.rawValue, body: body, re: re, at: now()), to: pairing, on: [connection])
    }

    private func allowCommand(_ pairing: String) -> Bool {
        allow(pairing, in: &commandTimes, limit: Mobile.commandsPerMinute)
    }

    private func allow(_ pairing: String, in all: inout [String: [Int64]], limit: Int) -> Bool {
        let at = now()
        var times = (all[pairing] ?? []).filter { at - $0 < 60 }
        guard times.count < limit else {
            all[pairing] = times
            return false
        }
        times.append(at)
        all[pairing] = times
        return true
    }

    private var helloBody: Mobile.JSONOut {
        .object([
            ("device", .string(identity.device)), ("name", .string(info.name)), ("role", .string("hub")),
            ("platform", .string("macos")), ("app", .string(info.app)), ("protocols", .array([.integer(1)])),
            ("computer", .string(identity.computer)), ("pro", .bool(false)), ("main_capable", .bool(true)),
        ])
    }

    private func reply(error code: String, to message: Mobile.Message, pairing: String, on connection: any MobileConnection) {
        let body = Mobile.JSONOut.object([("ok", .bool(false)), ("error", .object([("code", .string(code))]))])
        send(Mobile.message(Mobile.MessageType.reply.rawValue, body: body, re: message.id, at: now()),
             to: pairing, on: [connection])
    }

    // MARK: Sending

    // MARK: Pushes

    /// A push to every phone that is neither on the LAN nor on the relay now (README «Push»), sealed for its pairing,
    /// unless that phone's `push.prefs` switched the kind off or it is in its quiet hours.
    func push(_ body: Mobile.PushBody) async {
        guard let relay else { return }
        let onLAN = Set(bound.values.filter { !$0.connection.isRelay }.map(\.pairing))
        let date = Date(timeIntervalSince1970: TimeInterval(now()))
        // A computer seeing this one keeps its socket open instead and is never pushed to.
        let targets = sessions.values.filter { !onLAN.contains($0.record.pairing) && !$0.record.isComputer }
            .filter { $0.record.push?.allows(body.kind, at: date) ?? true }
            .compactMap { session in Mobile.RelayTarget(session.record).map { (session.keys, $0) } }
        for (keys, target) in targets {
            guard !(await relay.isPhoneOnline(relay: target.relay)),
                  let message = Mobile.pushMessage(body, at: now()),
                  let sealed = try? Mobile.sealPush(keys: keys, message: message) else { continue }
            let collapse = Mobile.pushCollapse(keys: keys, kind: body.kind, subject: body.subject)
            await relay.push(relay: target.relay, kind: body.kind, collapse: collapse, sealed: sealed)
        }
    }

    /// Whether any phone is connected now (patches are worth making).
    var hasConnections: Bool {
        !bound.isEmpty
    }

    /// A message to every connected phone of every pairing (`patch`).
    func broadcast(_ t: Mobile.MessageType, body: Mobile.JSONOut) {
        for pairing in Set(bound.values.map(\.pairing)) {
            send(Mobile.message(t.rawValue, body: body, at: now()), to: pairing)
        }
    }

    /// A message to the pairing's live connections (`patch`, a push of state), or to the given ones.
    func send(_ t: Mobile.MessageType, body: Mobile.JSONOut, to pairing: String) {
        send(Mobile.message(t.rawValue, body: body, at: now()), to: pairing)
    }

    private func send(_ message: [UInt8], to pairing: String, on connections: [any MobileConnection]? = nil) {
        let targets = connections ?? bound.values.filter { $0.pairing == pairing }.map(\.connection)
        guard !targets.isEmpty, var session = sessions[pairing] else { return }
        // One frame per connection: a counter is never sent twice.
        for connection in targets {
            do {
                let frame = try session.seal(message)
                sessions[pairing] = session
                connection.send(frame)
            } catch {
                AppLog.error("Mobile: a frame's counter could not be written: \(error)")
                return
            }
        }
    }
}

extension Mobile {
    /// `work`'s answer if it comes within `within`, else `otherwise`; `work` goes on either way.
    static func first<T: Sendable>(
        within: Duration, otherwise: T, _ work: @escaping @Sendable () async -> T
    ) async -> T {
        let once = Once<T>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            Task { once.resume(await work()) }
            Task {
                try? await Task.sleep(for: within)
                once.resume(otherwise)
            }
        }
    }

    /// The first value `start` hands its callback; later calls are dropped. For a system callback that may come more
    /// than once: resuming a continuation twice stops the app.
    static func firstCallback<T: Sendable>(_ start: (@escaping @Sendable (T) -> Void) -> Void) async -> T {
        let once = Once<T>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            start { once.resume($0) }
        }
    }

    /// Whether the other side answers a ping on `task` within `seconds`. A ping's handler has been called twice once
    /// the socket was cancelled while the ping waited, and the second call stopped the app (#887, #888), so only the
    /// first counts.
    static func answersPing(_ task: URLSessionWebSocketTask, within seconds: Double) async -> Bool {
        await first(within: .seconds(seconds), otherwise: false) {
            await firstCallback { answer in task.sendPing { error in answer(error == nil) } }
        }
    }

    /// Resumes a continuation once, whichever side comes first; later answers are dropped.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?

        func set(_ continuation: CheckedContinuation<T, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func resume(_ value: T) {
            let waiting: CheckedContinuation<T, Never>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }
}
