import Foundation

/// One WebSocket of a link: to the hub's LAN address, or the link's pairing socket on the relay.
final class LinkSocket: @unchecked Sendable {
    let task: URLSessionWebSocketTask
    let isRelay: Bool

    init(task: URLSessionWebSocketTask, isRelay: Bool) {
        self.task = task
        self.isRelay = isRelay
        task.maximumMessageSize = 128 * 1024
        task.resume()
    }

    /// `ws://<host:port>/v1` (README «Same network»).
    static func lan(_ address: String, session: URLSession) -> LinkSocket? {
        guard Mobile.isLANAddress(address), let url = URL(string: "ws://\(address)/v1") else { return nil }
        return LinkSocket(task: session.webSocketTask(with: url), isRelay: false)
    }

    func send(_ text: String) {
        task.send(.string(text)) { _ in }
    }

    /// The next text message; nil once the socket closed.
    func receive() async -> String? {
        switch try? await task.receive() {
        case .string(let text)?: text
        case .data(let data)?: String(bytes: data, encoding: .utf8) ?? ""
        default: nil
        }
    }

    /// Whether the socket opened within `seconds` (a ping answered).
    func opened(within seconds: Double) async -> Bool {
        await Mobile.answersPing(task, within: seconds)
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// This computer's links to other computers' hubs (protocol README «Computers as controllers»): pairing with a code
/// as a controller, each link's connection kept open (the hub's LAN addresses first, then the relay), the hub's state
/// and patches, requests answered by `reply`, `unpair` from either side.
actor MobileLinkClient {
    enum Failure: Error, Equatable {
        /// Not a pairing code at all.
        case badCode
        case expired
        /// The code is this computer's own.
        case itself
        /// Neither a LAN address nor the relay answered.
        case unreachable
        /// The code names another relay than this Mac's.
        case otherRelay
        /// `pair.reject` with its reason, or the hub closed the socket on the request.
        case refused(String)
        case timeout
        case failed
    }

    enum Route: String, Sendable {
        case lan, relay
    }

    /// What this side knows of one hub, from its `state` and `patch` frames.
    struct HubState: Sendable, Equatable {
        var rev: Int64?
        /// Collection → item id → the item.
        var collections: [String: [String: Mobile.JSON]] = [:]
        /// The hub answers now: on its LAN socket, or present on the relay.
        var online = false
        var route: Route?
        /// The last frame from the hub.
        var lastSeen: Date?
    }

    enum Event: Sendable, Equatable {
        /// A link's state changed (its items, online or not).
        case changed(String)
        case linked(Mobile.LinkRecord)
        case unpaired(String)
        /// Links dropped because their file could not be trusted.
        case lost([String])
    }

    private let store: Mobile.LinkStore
    private let http: Mobile.RelayHTTP
    private let urlSession: URLSession
    private let me: @Sendable () async -> Mobile.ControllerInfo?
    private let relayAuth: @Sendable () async -> Mobile.RelayAuth?
    private let events: @Sendable (Event) -> Void
    private let now: @Sendable () -> Int64
    /// How long a LAN address gets to answer before the next one.
    private let lanWait: Double
    /// How often the LAN is tried again while a link is on the relay's socket.
    private let lanRetry: Double
    /// How often a link's socket is pinged, and how long the answer may take.
    private let pingEvery: Double
    private let pingWait: Double
    private let pairWait: Duration
    /// How long a link leaves the relay out after the relay closed its socket with 4402 (Pro); the LAN goes on.
    private let proPause: Duration
    /// How long the relay is left out after it answered a socket's upgrade with 5xx or 429; shared with every socket
    /// to it (`Mobile.RelayOutage`). The LAN goes on.
    private let downPause: Mobile.RelayDownPause
    private let outage: Mobile.RelayOutage

    private var sessions: [String: Mobile.LinkSession] = [:]
    private(set) var states: [String: HubState] = [:]
    private var lines: [String: Task<Void, Never>] = [:]
    private var sockets: [String: LinkSocket] = [:]
    private var waiting: [String: CheckedContinuation<Mobile.Message?, Never>] = [:]
    /// Links whose hub answered `pair.accept {reverse: true}`: it waits for this computer's own code (`link.offer`).
    private var reverseAgreed: Set<String> = []
    /// This Mac's computer id, from the last `pair`.
    private var ownComputer: String?
    /// Links whose relay socket was refused for Pro (4402): the relay route is left out until then. A relay that is
    /// down (5xx / 429) is left out through `outage` instead.
    private var relayPausedUntil: [String: ContinuousClock.Instant] = [:]

    init(
        store: Mobile.LinkStore, http: Mobile.RelayHTTP = Mobile.RelayHTTP(),
        urlSession: URLSession = URLSession(configuration: .ephemeral),
        me: @escaping @Sendable () async -> Mobile.ControllerInfo?,
        relayAuth: @escaping @Sendable () async -> Mobile.RelayAuth?,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        lanWait: Double = 3, lanRetry: Double = 20, pingEvery: Double = 15, pingWait: Double = 5,
        pairWait: Duration = .seconds(Mobile.codeLifetime), proPause: Duration = Mobile.relayProPause,
        downPause: Mobile.RelayDownPause = Mobile.relayDownPause, outage: Mobile.RelayOutage = .shared,
        events: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.store = store
        self.http = http
        self.urlSession = urlSession
        self.me = me
        self.relayAuth = relayAuth
        self.now = now
        self.lanWait = lanWait
        self.lanRetry = lanRetry
        self.pingEvery = pingEvery
        self.pingWait = pingWait
        self.pairWait = pairWait
        self.proPause = proPause
        self.downPause = downPause
        self.outage = outage
        self.events = events
        let loaded = store.loadAll()
        for record in loaded.records {
            if let session = Mobile.LinkSession(record: record, store: store) { sessions[record.pairing] = session }
        }
        if !loaded.lost.isEmpty {
            AppLog.info("Links: \(loaded.lost.count) link(s) dropped, their files could not be trusted")
            events(.lost(loaded.lost))
        }
    }

    var links: [Mobile.LinkRecord] {
        sessions.values.map(\.record).sorted { $0.paired < $1.paired }
    }

    /// Every kept link gets its connection.
    func start() {
        for pairing in sessions.keys { connect(pairing) }
    }

    /// Every connection closed (the app stops); the links are kept.
    func stop() {
        for task in lines.values { task.cancel() }
        lines = [:]
        for socket in sockets.values { socket.close() }
        sockets = [:]
    }

    // MARK: Pairing

    /// Pairs with the hub of a code as its controller. `digits` gets the six digits once the request went out; the
    /// person compares them with the other computer's and presses «Привязать» there.
    func pair(url: String, reverse: Bool? = nil, digits: @escaping @Sendable (String) -> Void) async throws(Failure)
        -> Mobile.LinkRecord {
        guard let code = try? Mobile.parsePairingURL(url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw .badCode
        }
        guard code.expires >= now() else { throw .expired }
        guard let me = await me() else { throw .failed }
        guard code.hub != me.device else { throw .itself }
        ownComputer = me.computer
        let request: Mobile.OutgoingRequest
        do {
            request = try Mobile.controllerRequest(code: code, me: me, reverse: reverse, at: now())
        } catch {
            throw .failed
        }
        let draft = Mobile.LinkRecord(
            pairing: request.keys.pairing, relayID: request.relayID,
            hub: .init(device: code.hub, name: code.name, computer: ""), lan: code.lan, relay: code.relay,
            tx: Libsodium.base64URL(request.keys.tx), rx: Libsodium.base64URL(request.keys.rx), paired: now(), next: 0,
            window: Mobile.ReplayWindow())
        guard var session = Mobile.LinkSession(record: draft, store: nil) else { throw .failed }
        let deadline = ContinuousClock.now + pairWait

        // The hub's LAN addresses in turn; the first that opens takes the request and is kept until the press there.
        for address in code.lan {
            guard let socket = LinkSocket.lan(address, session: urlSession) else { continue }
            guard await socket.opened(within: lanWait) else {
                socket.close()
                continue
            }
            socket.send(request.text)
            digits(request.digits)
            let answer = await Self.answer(on: socket, session: &session, hash: request.hash, until: deadline)
            socket.close()
            // A LAN socket closed before any answer: the hub refused the request (or went away), unless time ran out.
            let closed: Result<Mobile.PairAnswer, Failure> = ContinuousClock.now >= deadline ? .failure(.timeout) : .failure(.refused(""))
            return try finish(answer ?? closed, request: request, code: code, session: session, asked: reverse == true)
        }

        // Through the relay: the request into the hub's mailbox, then the link's socket until `pair.accept` waits there.
        guard let auth = await relayAuth() else { throw .unreachable }
        guard auth.url == code.relay else { throw .otherRelay }
        // A relay left out (5xx / 429 on any socket to it) for longer than the code is waited for can't bring the
        // answer: said now, before the person there is asked to press for nothing.
        if let until = outage.pausedUntil(code.relay), until >= deadline { throw .unreachable }
        let status = await http.postRendezvous(auth, rendezvous: request.rendezvous, sealed: request.sealed)
        guard (200..<300).contains(status) else { throw status == 0 ? .unreachable : .failed }
        digits(request.digits)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            // The relay is down: no socket until its pause is over, looked at again every `recheck` (another socket may
            // open sooner, or be refused again and lengthen it past the deadline).
            if let until = outage.pausedUntil(code.relay) {
                guard until < deadline else { throw .unreachable }
                try? await Task.sleep(for: min(until - ContinuousClock.now, downPause.recheck))
                continue
            }
            var retry = ContinuousClock.now
            if let task = http.socket(auth, relay: request.relayID) {
                let socket = LinkSocket(task: task, isRelay: true)
                let answer = await Self.answer(on: socket, session: &session, hash: request.hash, until: deadline)
                retry = ContinuousClock.now
                // Why the relay ended it, asked before the socket is closed here; not once the time ran out.
                let ended = answer == nil && retry < deadline
                let refused = ended ? await Mobile.refusedForPro(task) : false
                socket.close()
                if answer != nil { return try finish(answer, request: request, code: code, session: session, asked: reverse == true) }
                if refused {
                    // 4402: the relay won't carry this link until a device has Pro. Its pause (10 min) outlives a code
                    // (5 min), so the answer can't come this way: an end now, not a silent wait for the timeout.
                    guard ContinuousClock.now + proPause < deadline else {
                        AppLog.info("Links: the relay refused \(code.name) (Pro), pairing through it ended")
                        throw .unreachable
                    }
                    AppLog.info("Links: the relay refused \(code.name) (Pro), next try in \(Mobile.minutes(proPause))")
                    try? await Task.sleep(for: proPause)
                    continue
                }
                if ended, outage.ended(task, url: code.relay, pause: downPause) != nil { continue }
            }
            try? await Task.sleep(until: retry + .seconds(2))
        }
        throw .timeout
    }

    /// The hub's answer on one socket: `pair.accept` or `pair.reject` for this request; nil when the socket closed
    /// first or the time ran out.
    private static func answer(
        on socket: LinkSocket, session: inout Mobile.LinkSession, hash: String, until deadline: ContinuousClock.Instant
    ) async -> Result<Mobile.PairAnswer, Failure>? {
        let timer = Task {
            try? await Task.sleep(until: deadline)
            socket.close()
        }
        defer { timer.cancel() }
        while let text = await socket.receive() {
            let bytes = Array(text.utf8)
            if Mobile.relayNotice(bytes) != nil { continue }
            guard case .known(let message)? = try? session.open(bytes) else { continue }
            do {
                if let answer = try Mobile.pairAnswer(message, requestHash: hash) { return .success(answer) }
            } catch {
                return .failure(.refused(error.rawValue))
            }
        }
        // The hub closes the socket with a reason when it refuses the request outright (4003, e.g. `expired`).
        if socket.task.closeCode.rawValue == Int(Mobile.CloseCode.pairingRefused.rawValue) {
            let reason = socket.task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return .failure(.refused(reason))
        }
        return nil
    }

    private func finish(
        _ answer: Result<Mobile.PairAnswer, Failure>?, request: Mobile.OutgoingRequest, code: Mobile.PairingCode,
        session: Mobile.LinkSession, asked: Bool
    ) throws(Failure) -> Mobile.LinkRecord {
        switch answer {
        case nil: throw .timeout
        case .failure(let failure)?: throw failure
        case .success(.rejected(let reason))?: throw .refused(reason)
        case .success(.accepted(let accept))?:
            // A hub that names this Mac's own computer id is not another computer.
            if Mobile.sameComputer(accept.computer, ownComputer) { throw .itself }
            var record = session.record
            record.hub = .init(device: accept.hub, name: accept.hubName, computer: accept.computer)
            record.relay = Mobile.isRelayURL(accept.relay) ? accept.relay : code.relay
            record.paired = now()
            do {
                try store.save(record)
            } catch {
                AppLog.error("Links: the link with \(accept.hubName) could not be written: \(error)")
                throw .failed
            }
            guard let kept = Mobile.LinkSession(record: record, store: store) else { throw .failed }
            sessions[record.pairing] = kept
            // Seen back only when this side asked: a hub answering yes to a question nobody put is not taken.
            if accept.reverse == true, asked { reverseAgreed.insert(record.pairing) }
            AppLog.info("Links: linked with \(accept.hubName) (\(record.pairing.prefix(8)))")
            ActionJournal.record(.computerLinked, computer: accept.hubName)
            events(.linked(record))
            connect(record.pairing)
            return record
        }
    }

    // MARK: Both ways

    /// Whether the hub of a link just made agreed to see this computer back; asked once.
    func takeReverseAgreed(_ pairing: String) -> Bool {
        reverseAgreed.remove(pairing) != nil
    }

    /// `link.offer` (README «Both ways in one step»): this computer's own hub's code, approved for that hub alone, sent
    /// inside the link once its socket is open. Whether the hub took it.
    func offer(_ code: String, on pairing: String, within seconds: Double = 30) async -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        while sockets[pairing] == nil, Date.now < deadline, sessions[pairing] != nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        let reply = await request(.linkOffer, body: .object([("code", .string(code))]), to: pairing)
        return reply?.b["ok"]?.bool == true
    }

    // MARK: Unpairing

    /// Removes a link here: the hub is told, and the link goes on the relay.
    func unpair(_ pairing: String) async {
        if let socket = sockets[pairing] {
            _ = seal(Mobile.message(Mobile.MessageType.unpair.rawValue, body: .object([]), at: now()), pairing: pairing)
                .map(socket.send)
        }
        await forget(pairing, removeOnRelay: true)
        events(.unpaired(pairing))
    }

    private func forget(_ pairing: String, removeOnRelay: Bool) async {
        let record = sessions[pairing]?.record
        lines[pairing]?.cancel()
        lines[pairing] = nil
        sessions[pairing] = nil
        states[pairing] = nil
        relayPausedUntil[pairing] = nil
        reverseAgreed.remove(pairing)
        store.remove(pairing)
        let socket = sockets.removeValue(forKey: pairing)
        guard removeOnRelay, let record else {
            socket?.close()
            return
        }
        // A moment for the sealed `unpair` to leave before the socket and the pairing on the relay go.
        try? await Task.sleep(for: .seconds(1))
        socket?.close()
        if let auth = await relayAuth(), auth.url == record.relay {
            _ = await http.removePairing(auth, relay: record.relayID)
        }
    }

    // MARK: The connection

    private func connect(_ pairing: String) {
        guard lines[pairing] == nil else { return }
        lines[pairing] = Task { await self.keepConnected(pairing) }
    }

    /// One link's connection for as long as it is kept: 1 s, doubling, at most 30 s between tries.
    private func keepConnected(_ pairing: String) async {
        var pause: Double = 1
        while !Task.isCancelled, let record = sessions[pairing]?.record {
            var socket: LinkSocket?
            for address in record.lan {
                guard let candidate = LinkSocket.lan(address, session: urlSession) else { continue }
                if await candidate.opened(within: lanWait) {
                    socket = candidate
                    break
                }
                candidate.close()
            }
            if socket == nil, relayPausedUntil[pairing].map({ ContinuousClock.now >= $0 }) ?? true,
               outage.pausedUntil(record.relay) == nil,
               let auth = await relayAuth(), auth.url == record.relay,
               let task = http.socket(auth, relay: record.relayID) {
                socket = LinkSocket(task: task, isRelay: true)
            }
            var lasted: TimeInterval = 0
            if let socket {
                let start = Date.now
                var next: LinkSocket? = socket
                while let current = next, !Task.isCancelled {
                    next = nil
                    guard current.isRelay, !record.lan.isEmpty else {
                        await run(current, pairing: pairing)
                        continue
                    }
                    // The relay's socket stays open whether the hub is there or not. A hub whose app started again
                    // answers in this network a few seconds later, and may never come to the relay: without another
                    // try of the LAN the link stayed dead until this app was started again (seen 2026-12-06).
                    let addresses = record.lan, session = urlSession, wait = lanWait, every = lanRetry
                    let again = Task { await Self.lanAgain(addresses, session: session, wait: wait, every: every, closing: current) }
                    await run(current, pairing: pairing)
                    again.cancel()
                    next = await again.value
                }
                next?.close()
                lasted = Date.now.timeIntervalSince(start)
            }
            guard !Task.isCancelled, sessions[pairing] != nil else { return }
            pause = lasted >= 10 ? 1 : min(pause * 2, 30)
            try? await Task.sleep(for: .seconds(pause))
        }
    }

    /// While a link is on the relay: every `every` seconds the hub's LAN addresses are tried; the first that answers
    /// closes the relay's socket and is returned open. nil when cancelled first.
    private static func lanAgain(
        _ addresses: [String], session: URLSession, wait: Double, every: Double, closing relay: LinkSocket
    ) async -> LinkSocket? {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(every))
            guard !Task.isCancelled else { return nil }
            for address in addresses {
                guard let candidate = LinkSocket.lan(address, session: session) else { continue }
                if await candidate.opened(within: wait) {
                    relay.close()
                    return candidate
                }
                candidate.close()
            }
        }
        return nil
    }

    /// Reads one socket until it closes.
    private func run(_ socket: LinkSocket, pairing: String) async {
        sockets[pairing] = socket
        var greeted = false
        func greet() {
            guard !greeted, let me = cachedMe else { return }
            greeted = true
            for message in [Self.hello(me, at: now()), Mobile.message(Mobile.MessageType.sync.rawValue,
                                                                        body: .object([("rev", .null)]), at: now())] {
                guard let frame = seal(message, pairing: pairing) else { return }
                socket.send(frame)
            }
        }
        if cachedMe == nil { cachedMe = await me() }
        let name = sessions[pairing]?.record.hub.name ?? pairing
        if !socket.isRelay {
            update(pairing) { $0.online = true; $0.route = .lan }
            AppLog.info("Links: \(name) connected in this network")
            greet()
        }
        // A socket whose other side is gone stays open: the hub's app quit on 2026-12-06 and the Air's socket to it
        // was «Established» minutes later, read for ever. A ping that is not answered closes it, and the link is
        // opened again.
        let every = pingEvery, wait = pingWait
        let pings = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(every))
                guard !Task.isCancelled else { return }
                if await socket.opened(within: wait) { continue }
                guard !Task.isCancelled else { return }
                AppLog.info("Links: \(name) does not answer, opening the link again")
                return socket.close()
            }
        }
        defer { pings.cancel() }
        while let text = await socket.receive() {
            guard sessions[pairing] != nil else { break }
            let bytes = Array(text.utf8)
            if socket.isRelay, !greeted {
                // The relay's presence notice comes first: the socket is open.
                update(pairing) { $0.route = .relay }
                AppLog.info("Links: \(name) reached through the relay")
                if let relay = sessions[pairing]?.record.relay { outage.up(relay) }
                greet()
            }
            if let notice = Mobile.relayNotice(bytes) {
                if let notice, notice.side == "hub" { update(pairing) { $0.online = notice.online } }
                continue
            }
            guard var session = sessions[pairing] else { break }
            let envelope: Mobile.Envelope
            do {
                envelope = try session.open(bytes)
                sessions[pairing] = session
            } catch {
                if !(error is Mobile.Refusal) { AppLog.error("Links: a frame's window could not be written: \(error)") }
                continue
            }
            guard case .known(let message) = envelope else { continue }
            await handle(message, pairing: pairing, socket: socket)
        }
        if sockets[pairing] === socket { sockets[pairing] = nil }
        if states[pairing] != nil { update(pairing) { $0.online = false; $0.route = nil } }
        // 4402: the relay won't carry this link until a device has Pro (README «Pro»); the LAN is tried as before.
        // Asked before the socket is closed here (`keepConnected` closes it only after this returns); the link may be
        // forgotten meanwhile, and then it must not start paused if it is added again.
        if socket.isRelay, await Mobile.refusedForPro(socket.task), sessions[pairing] != nil {
            relayPausedUntil[pairing] = ContinuousClock.now + proPause
            AppLog.info("Links: the relay refused \(name) (Pro), next try in \(Mobile.minutes(proPause))")
        } else if socket.isRelay, !greeted, let relay = sessions[pairing]?.record.relay {
            // 5xx / 429 to the upgrade: the relay itself is down (its free plan's daily limit, till 01:00). It is left
            // out while `outage` says so (logged once there, checked before each try); the LAN is tried as before.
            outage.ended(socket.task, url: relay, pause: downPause)
        }
    }

    private var cachedMe: Mobile.ControllerInfo?

    private static func hello(_ me: Mobile.ControllerInfo, at: Int64) -> [UInt8] {
        Mobile.message(Mobile.MessageType.hello.rawValue, body: .object([
            ("device", .string(me.device)), ("name", .string(Mobile.cutToBytes(me.name))), ("role", .string("phone")),
            ("platform", .string(me.platform.rawValue)), ("app", .string(String(me.app.prefix(32)))),
            ("protocols", .array([.integer(1)])), ("computer", .string(me.computer)),
        ]), at: at)
    }

    private func handle(_ message: Mobile.Message, pairing: String, socket: LinkSocket) async {
        switch message.t {
        case .state:
            guard let rev = message.b["rev"]?.safeInteger, let c = message.b["c"]?.object else { return }
            var collections: [String: [String: Mobile.JSON]] = [:]
            for (name, value) in c {
                for item in value.array ?? [] {
                    guard let id = item.object?["id"]?.string else { continue }
                    collections[name, default: [:]][id] = item
                }
            }
            update(pairing) {
                $0.rev = rev
                $0.collections = collections
                $0.lastSeen = .now
                $0.online = true
            }
        case .patch:
            guard let rev = message.b["rev"]?.safeInteger, let base = message.b["base"]?.safeInteger,
                  let ops = message.b["ops"]?.array else { return }
            guard states[pairing]?.rev == base else {
                // A patch on a base this side doesn't have: the whole state again.
                if let frame = seal(Mobile.message(Mobile.MessageType.sync.rawValue, body: .object([("rev", .null)]),
                                                   at: now()), pairing: pairing) { socket.send(frame) }
                return
            }
            update(pairing) { state in
                for op in ops {
                    guard let object = op.object, let name = object["c"]?.string else { continue }
                    switch object["op"]?.string {
                    case "put":
                        if let item = object["v"], let id = item.object?["id"]?.string { state.collections[name, default: [:]][id] = item }
                    case "del":
                        if let id = object["id"]?.string { state.collections[name]?[id] = nil }
                    default: break
                    }
                }
                state.rev = rev
                state.lastSeen = .now
                state.online = true
            }
        case .reply, .economics, .limitsHistory, .sessionsArchived, .runLog, .sessionLog, .sessionField, .sessionWork, .sessionDiff, .filesList, .filesRead, .filesWrite:
            // Every answer the hub gives under its own type; left out, a request waits its whole timeout for nothing.
            if let re = message.re, let continuation = waiting.removeValue(forKey: re) { continuation.resume(returning: message) }
        case .unpair:
            AppLog.info("Links: \(sessions[pairing]?.record.hub.name ?? pairing) unlinked this computer")
            ActionJournal.record(.computerUnlinked, computer: sessions[pairing]?.record.hub.name, origin: .app)
            await forget(pairing, removeOnRelay: false)
            events(.unpaired(pairing))
        default:
            break
        }
    }

    private func update(_ pairing: String, _ change: (inout HubState) -> Void) {
        var state = states[pairing] ?? HubState()
        change(&state)
        guard state != states[pairing] else { return }
        states[pairing] = state
        events(.changed(pairing))
    }

    private func seal(_ message: [UInt8], pairing: String) -> String? {
        guard var session = sessions[pairing] else { return nil }
        do {
            let frame = try session.seal(message)
            sessions[pairing] = session
            return frame
        } catch {
            AppLog.error("Links: a frame's counter could not be written: \(error)")
            return nil
        }
    }

    // MARK: Requests

    /// A request to the hub and its answer (`reply`, or the request's own type: `economics`, `run.log`, `files.list`…); nil when the hub isn't connected or
    /// didn't answer within `timeout`.
    func request(_ t: Mobile.MessageType, body: Mobile.JSONOut, to pairing: String, timeout: Duration = .seconds(10)) async
        -> Mobile.Message? {
        guard let socket = sockets[pairing] else { return nil }
        let id = Mobile.newMessageID()
        guard let frame = seal(Mobile.message(t.rawValue, body: body, id: id, at: now()), pairing: pairing) else { return nil }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            self.giveUp(id)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            socket.send(frame)
        }
    }

    private func giveUp(_ id: String) {
        waiting.removeValue(forKey: id)?.resume(returning: nil)
    }

    /// «Разрешить» / «Отклонить» on a request of the hub: whether the hub took it.
    func answer(request id: String, allow: Bool, answers: [String]? = nil, plan: Bool = false, message: String? = nil,
                on pairing: String) async -> Bool {
        var body: [(String, Mobile.JSONOut)] = [("id", .string(id)), ("allow", .bool(allow))]
        if let answers { body.append(("answers", .array(answers.map { .string($0) }))) }
        if plan { body.append(("plan", .bool(true))) }
        if let message { body.append(("message", .string(message))) }
        let reply = await request(.approvalAnswer, body: .object(body), to: pairing)
        return reply?.b["ok"]?.bool == true
    }
}
