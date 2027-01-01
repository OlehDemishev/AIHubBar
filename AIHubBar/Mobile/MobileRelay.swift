import Foundation
import os

// The relay (protocol README «Relay», «Push»): from any network the hub and its phones talk through it. It moves
// sealed frames and never opens them. This is the hub's side: its device registration, each pairing registered after
// the press, one WebSocket per pairing, the rendezvous mailbox while a code is open, pushes, unpairing there.

extension Mobile {
    /// The relay the hub uses: AI Hub Bar's own (AIHubBar-mobile `relay/`, deployed 2026-12-01) unless
    /// `defaults write com.demishev.aihubbar mobileRelayURL …` names another; an empty value means the LAN only.
    /// `https://` only; a Debug build may also use a relay run on this Mac (`http://localhost:8787`, `wrangler dev`).
    /// Never plain http to anything else.
    enum RelaySetting {
        static let key = "mobileRelayURL"
        static let builtIn = "https://aihubbar-relay.oleh-demishev.workers.dev"

        static var url: String? {
            resolved(UserDefaults.standard.string(forKey: key))
        }

        /// What a stored value means: none → the built-in relay, empty → no relay, else that one if usable.
        static func resolved(_ stored: String?) -> String? {
            usable(stored ?? builtIn)
        }

        /// The base URL without trailing slashes, or nil when it may not be used.
        static func usable(_ text: String) -> String? {
            var url = text.trimmingCharacters(in: .whitespacesAndNewlines)
            while url.hasSuffix("/") { url.removeLast() }
            return !url.isEmpty && url.utf8.count <= 200 && isRelayURL(url) ? url : nil
        }
    }

    /// How long the relay is left out after it closed a pairing's socket with 4402 (`CloseCode.proRequired`): the
    /// phone's link waits the same (AIHubBar-mobile `protocol/ts/src/phone.ts`, `relayPausedUntil`). Every try costs
    /// the relay's Durable Objects requests, and a refused pairing would otherwise be tried every 30 s for ever.
    static let relayProPause: Duration = .seconds(10 * 60)

    /// The close code of a socket whose `receive()` just ended. `receive()` may throw a moment before URLSession sets
    /// `closeCode` (not seen with the tests' local server, not ruled out either), so while it is still `.invalid` it is
    /// asked again for up to about 1 s, stopping on cancellation. Call it before this side cancels the task. An upgrade
    /// answered with an HTTP status ends the wait at once: that socket never opened, it has no close code.
    static func closeCode(of task: URLSessionWebSocketTask) async -> URLSessionWebSocketTask.CloseCode {
        for _ in 0..<20 where task.closeCode == .invalid && upgradeRefusal(of: task) == nil && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return task.closeCode
    }

    /// The HTTP status a socket's upgrade was answered with when it did not open, with `Retry-After` in seconds if
    /// given; nil when it opened (101) or no answer came (no network). URLSession has the response in place by the
    /// time `receive()` throws (-1011, seen with a local server); `closeCode(of:)` waits a moment for it anyway.
    static func upgradeRefusal(of task: URLSessionWebSocketTask) -> (status: Int, retryAfter: Duration?)? {
        guard let http = task.response as? HTTPURLResponse, http.statusCode != 101 else { return nil }
        let seconds = http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return (http.statusCode, seconds.flatMap { $0 >= 0 ? .seconds($0) : nil })
    }

    /// Statuses that mean the relay itself is down or over its limits, not that this socket is wrong: Cloudflare's
    /// free plan answers 500 to everything once the day's 100,000 Durable Objects requests are spent (till 01:00).
    static func isRelayDown(status: Int) -> Bool {
        status == 429 || (500...599).contains(status)
    }

    /// The pause after the relay answered a socket's upgrade with 5xx or 429: `first`, doubling up to `cap` while it
    /// stays down, back to `first` once any socket opens on it. A relay that came back is found within `cap`. A socket
    /// waiting out the pause looks again every `recheck`, and goes on as soon as another socket opened.
    struct RelayDownPause: Sendable {
        var first: Duration
        var cap: Duration
        var recheck: Duration = .seconds(30)
    }

    /// 2 min doubling to 15 min: a day's outage costs each socket about four tries an hour instead of 120, and the
    /// relay is found again at most 15 min after its limit resets.
    static let relayDownPause = RelayDownPause(first: .seconds(2 * 60), cap: .seconds(15 * 60))

    /// Which relays are down (5xx / 429 to a socket's upgrade) and until when, for every socket of this app at once:
    /// the hub's pairings, the links to other computers and the account's socket all go to the same relay and are
    /// down together, so one refused try pauses them all, and the pause is logged once.
    final class RelayOutage: Sendable {
        private struct Entry {
            var until: ContinuousClock.Instant
            var pause: Duration
        }

        static let shared = RelayOutage()

        private let entries = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])

        /// Until when the relay at `url` is left out; nil when it is not.
        func pausedUntil(_ url: String) -> ContinuousClock.Instant? {
            let now = ContinuousClock.now
            return entries.withLock { $0[url].map(\.until).flatMap { $0 > now ? $0 : nil } }
        }

        /// A socket's upgrade on `url` was answered `status`: until when the relay is left out. A pause still running
        /// (another socket was refused a moment ago) is kept as it is; otherwise the next one is twice the last, at most
        /// `cap`, and no shorter than `Retry-After` (capped too). A pause that ended more than `cap` ago is forgotten:
        /// a single 5xx days later starts at `first`.
        @discardableResult
        func down(
            _ url: String, status: Int, retryAfter: Duration?, pause: RelayDownPause, now: ContinuousClock.Instant = .now
        ) -> ContinuousClock.Instant {
            let made: (until: ContinuousClock.Instant, wait: Duration)? = entries.withLock { entries in
                if let entry = entries[url], entry.until > now { return nil }
                let last = entries[url].flatMap { now - $0.until <= pause.cap ? $0 : nil }
                let next = last.map { min($0.pause * 2, pause.cap) } ?? pause.first
                let wait = min(max(next, retryAfter ?? .zero), pause.cap)
                entries[url] = Entry(until: now + wait, pause: next)
                return (now + wait, wait)
            }
            guard let made else { return entries.withLock { $0[url]?.until } ?? now }
            AppLog.info("Mobile: the relay answers \(status), next try in \(Mobile.minutes(made.wait))")
            return made.until
        }

        /// A socket opened on `url`: the relay is up, the pause starts over, and the sockets waiting go on.
        func up(_ url: String) {
            let was = entries.withLock { $0.removeValue(forKey: url) }
            if was != nil { AppLog.info("Mobile: the relay answers again") }
        }

        /// What a socket on `url` that ended tells: until when the relay is left out when its upgrade was answered
        /// with 5xx or 429; nil otherwise. Another refusal (one socket's 401 / 404) leaves a pause as it is: only a
        /// socket that opens clears it. `Retry-After` counts with 429 and 503. Call it after `closeCode(of:)`.
        @discardableResult
        func ended(_ task: URLSessionWebSocketTask, url: String, pause: RelayDownPause) -> ContinuousClock.Instant? {
            guard let refusal = Mobile.upgradeRefusal(of: task), Mobile.isRelayDown(status: refusal.status) else { return nil }
            let retryAfter = refusal.status == 429 || refusal.status == 503 ? refusal.retryAfter : nil
            return down(url, status: refusal.status, retryAfter: retryAfter, pause: pause)
        }

        /// Waits while the relay at `url` is left out, looking again every `pause.recheck`: a socket that opened
        /// meanwhile (`up`) ends the wait early. Ends on cancellation too.
        func waitWhileDown(_ url: String, pause: RelayDownPause) async {
            while !Task.isCancelled, let until = pausedUntil(url) {
                let left = until - ContinuousClock.now
                try? await Task.sleep(for: min(left, pause.recheck))
            }
        }
    }

    /// Whether a socket was closed by the relay with 4402 (asked before this side cancels the task).
    static func refusedForPro(_ task: URLSessionWebSocketTask) async -> Bool {
        await closeCode(of: task).rawValue == Int(CloseCode.proRequired.rawValue)
    }

    /// «N min» for a log line.
    static func minutes(_ pause: Duration) -> String {
        "\(max(1, Int((Double(pause.components.seconds) / 60).rounded()))) min"
    }

    /// What a code and `pair.accept` carry when there is no relay (both need one): `.invalid` never resolves.
    static let noRelayURL = "https://relay.invalid"

    /// This hub as a device on one relay. The token is kept in the login Keychain like every secret of the app (the
    /// app is signed ad hoc, so `…ThisDeviceOnly` items are not available to it; DECISIONS.md «Mobile protocol on the
    /// Mac»).
    struct RelayAuth: Codable, Sendable, Equatable {
        var url: String
        var device: String
        var token: String

        var header: String { "Bearer \(device).\(token)" }
    }

    enum RelayRegistration: Sendable, Equatable {
        case registered
        /// The relay could not be reached (or answered something else): tried again in the background.
        case unreachable
        /// 409 / 403: another hub has this pairing on the relay. Retrying can't help: the person pairs again.
        case taken
        /// 429: more than 64 pairings for this hub.
        case full
    }

    enum PushOutcome: String, Sendable {
        case sent, none, unconfirmed, rate, off, failed, unreachable
    }

    /// The relay's notice on a pairing's socket (not a frame): `{"relay": "presence", "side", "online"}`. Unsigned — a
    /// hint for «на связи» and for the choice to push, nothing more.
    struct RelayNotice: Sendable, Equatable {
        let side: String
        let online: Bool
    }

    /// Nil for anything that isn't a notice. Any text starting with `{"relay"` is skipped before frames are parsed.
    static func relayNotice(_ text: [UInt8]) -> RelayNotice?? {
        guard text.starts(with: utf8("{\"relay\"")) else { return .none }
        guard let object = try? parseJSON(text).object, object["relay"]?.string == "presence",
              let side = object["side"]?.string, side == "hub" || side == "phone",
              let online = object["online"]?.bool else { return .some(nil) }
        return .some(RelayNotice(side: side, online: online))
    }

    /// The relay's HTTP calls (`relay/src/index.ts`).
    struct RelayHTTP: Sendable {
        let session: URLSession

        init(session: URLSession = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)) {
            self.session = session
        }

        /// The relay answers itself: a redirect would carry the hub's token and requests to a host the relay names.
        final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
            func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest) async -> URLRequest? {
                nil
            }
        }

        func request(_ url: String, _ path: String, method: String = "GET", auth: RelayAuth?,
                             body: JSONOut? = nil) -> URLRequest? {
            guard let address = URL(string: url + path) else { return nil }
            var request = URLRequest(url: address, timeoutInterval: 10)
            request.httpMethod = method
            if let auth { request.setValue(auth.header, forHTTPHeaderField: "Authorization") }
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(body.bytes)
            }
            return request
        }

        /// The status and body; nil when the relay could not be reached.
        func call(_ request: URLRequest?) async -> (status: Int, body: Data)? {
            guard let request, let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse else { return nil }
            return (http.statusCode, data)
        }

        enum DeviceResult: Sendable, Equatable {
            case token(String)
            case taken
            case unreachable
        }

        /// `POST /v1/devices {device, platform}` → 201 `{token}`; 409 when the id is taken.
        func registerDevice(url: String, device: String) async -> DeviceResult {
            let body = JSONOut.object([("device", .string(device)), ("platform", .string("macos"))])
            guard let answer = await call(request(url, "/v1/devices", method: "POST", auth: nil, body: body)) else {
                return .unreachable
            }
            if answer.status == 409 { return .taken }
            guard answer.status == 201, let token = (try? parseJSON(Array(answer.body)))?.object?["token"]?.string,
                  !token.isEmpty, token.utf8.count <= 256 else { return .unreachable }
            return .token(token)
        }

        enum DeviceCheck: Sendable, Equatable {
            case known, unknown, unreachable
        }

        /// `GET /v1/devices/me`: 204 known, 401 not (the token was lost or the relay let the device go).
        func checkDevice(_ auth: RelayAuth) async -> DeviceCheck {
            switch await call(request(auth.url, "/v1/devices/me", auth: auth))?.status {
            case 204?: .known
            case 401?: .unknown
            default: .unreachable
            }
        }

        /// `GET /v1/rendezvous/<rv>` → `{sealed: […]}`; nil on any failure.
        func readRendezvous(_ auth: RelayAuth, rendezvous: String) async -> (status: Int, sealed: [String]) {
            guard let answer = await call(request(auth.url, "/v1/rendezvous/\(rendezvous)", auth: auth)) else {
                return (0, [])
            }
            guard answer.status == 200 else { return (answer.status, []) }
            let list = (try? parseJSON(Array(answer.body)))?.object?["sealed"]?.array ?? []
            return (200, list.prefix(8).compactMap(\.string))
        }

        /// A controller's pairing request into a hub's mailbox (README «Pairing through the relay»): `POST
        /// /v1/rendezvous/<rv> {sealed}` → 201/202/204; 0 when the relay could not be reached.
        func postRendezvous(_ auth: RelayAuth, rendezvous: String, sealed: String) async -> Int {
            let body = JSONOut.object([("sealed", .string(sealed))])
            return await call(request(auth.url, "/v1/rendezvous/\(rendezvous)", method: "POST", auth: auth, body: body))?
                .status ?? 0
        }

        /// `POST /v1/pairings {relay, pairing, phone}`: 201 new, 200 again, 409 another hub's, 429 over 64.
        func registerPairing(_ auth: RelayAuth, relay: String, pairing: String, phone: String) async
            -> (status: Int, result: RelayRegistration) {
            let body = JSONOut.object([("relay", .string(relay)), ("pairing", .string(pairing)), ("phone", .string(phone))])
            guard let status = await call(request(auth.url, "/v1/pairings", method: "POST", auth: auth, body: body))?.status
            else { return (0, .unreachable) }
            switch status {
            case 200, 201: return (status, .registered)
            case 403, 409: return (status, .taken)
            case 429: return (status, .full)
            default: return (status, .unreachable)
            }
        }

        /// `DELETE /v1/pairings/<relay id>`: 204 removed, 404 gone already, 401 a token the relay doesn't know; 0 when
        /// the relay could not be reached.
        func removePairing(_ auth: RelayAuth, relay: String) async -> Int {
            await call(request(auth.url, "/v1/pairings/\(relay)", method: "DELETE", auth: auth))?.status ?? 0
        }

        /// `POST /v1/pairings/<relay id>/push {kind, collapse, sealed}`, and 401 for a token the relay doesn't know.
        func sendPush(_ auth: RelayAuth, relay: String, kind: PushBody.Kind, collapse: String, sealed: SealedPush) async
            -> (status: Int, outcome: PushOutcome) {
            let body = JSONOut.object([("kind", .string(kind.rawValue)), ("collapse", .string(collapse)), ("sealed", sealed.json)])
            guard let status = await call(request(auth.url, "/v1/pairings/\(relay)/push", method: "POST", auth: auth, body: body))?
                .status else { return (0, .unreachable) }
            let outcome: PushOutcome = switch status {
            case 202: .sent
            case 204: .none
            case 409: .unconfirmed
            case 429: .rate
            case 503: .off
            default: .failed
            }
            return (status, outcome)
        }

        /// The pairing's WebSocket: `ws(s)://…/v1/pairings/<relay id>` with the subprotocols `aihb.v1` and
        /// `aihb.auth.<device>.<token>`.
        func socket(_ auth: RelayAuth, relay: String) -> URLSessionWebSocketTask? {
            let base = auth.url.hasPrefix("https://") ? "wss://" + auth.url.dropFirst(8) : "ws://" + auth.url.dropFirst(7)
            guard let url = URL(string: "\(base)/v1/pairings/\(relay)") else { return nil }
            let task = session.webSocketTask(with: url, protocols: ["aihb.v1", "aihb.auth.\(auth.device).\(auth.token)"])
            task.maximumMessageSize = 128 * 1024
            return task
        }
    }
}

/// What the hub needs of the relay. `MobileRelay` is the real one; tests may give their own.
protocol MobileRelayRoute: Sendable {
    /// The relay's base URL, for codes and `pair.accept`.
    var url: String { get }
    func register(_ target: Mobile.RelayTarget) async -> Mobile.RelayRegistration
    /// Keeps the pairing's socket open from now on (reconnecting); returns it once it is open, nil if it did not open
    /// within a few seconds.
    func connect(_ target: Mobile.RelayTarget) async -> (any MobileConnection)?
    /// The pairing is gone: its socket closed for good and the pairing removed on the relay.
    func disconnect(relay: String) async
    func isPhoneOnline(relay: String) async -> Bool
    func push(relay: String, kind: Mobile.PushBody.Kind, collapse: String, sealed: Mobile.SealedPush) async
}

extension Mobile {
    /// One pairing as the relay knows it: its relay id, the pairing id its frames carry, the phone's device id.
    struct RelayTarget: Sendable, Equatable {
        let relay: String
        let pairing: String
        let phone: String

        init(relay: String, pairing: String, phone: String) {
            self.relay = relay
            self.pairing = pairing
            self.phone = phone
        }

        init?(_ record: PairingRecord) {
            guard let relay = record.relay, isLowerHex(relay, count: 32), isLowerHex(record.phone.device, count: 16) else {
                return nil
            }
            self.relay = relay
            pairing = record.pairing
            phone = record.phone.device
        }
    }

    enum RelayProblem: Sendable, Equatable {
        /// Another hub has this pairing on the relay: the phone reaches this Mac on the LAN only until paired again.
        case taken(pairing: String)
        /// 429: this Mac has 64 pairings on the relay; this one is not there (the LAN only) until others are unpaired.
        case full(pairing: String)
        /// The relay took the pairing after all (others were unpaired): the note goes.
        case cleared(pairing: String)
    }

    /// Pairings to remove on the relay that it hasn't confirmed yet (204 / 404), kept across restarts: a pairing the
    /// relay kept would keep its phone's socket «active», so the phone would never hear 4000 and the relay's 30-day
    /// cleanup would never come (README «Relay»).
    struct RelayRemovals: Sendable {
        struct Entry: Codable, Sendable, Equatable {
            var url: String
            var relay: String
        }

        /// nil: kept in memory only (tests).
        let file: URL?

        static var standard: RelayRemovals {
            RelayRemovals(file: Mobile.folder.appending(path: "relay-removals.json", directoryHint: .notDirectory))
        }

        func load() -> [Entry] {
            guard let file, let data = try? Data(contentsOf: file) else { return [] }
            return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }

        func save(_ entries: [Entry]) {
            guard let file else { return }
            if entries.isEmpty {
                try? FileManager.default.removeItem(at: file)
                return
            }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
        }

        var hasPending: Bool {
            !load().isEmpty
        }
    }
}

/// A pairing's socket on the relay. The hub sees it like a LAN socket; notices are taken out before it.
final class MobileRelayLine: MobileConnection {
    let relay: String
    let task: URLSessionWebSocketTask

    init(relay: String, task: URLSessionWebSocketTask) {
        self.relay = relay
        self.task = task
    }

    var isRelay: Bool { true }

    func send(_ text: String) {
        task.send(.string(text)) { _ in }
    }

    func close(code: UInt16, reason: String) {
        // URLSession knows only the standard close codes; the hub's are hints anyway (README «Same network»).
        task.cancel(with: .normalClosure, reason: Data(reason.utf8.prefix(120)))
    }
}

/// The hub's side of the relay: the device (registered before the first code, again on 401, a new id on 409), each
/// pairing's socket (reconnecting with a growing pause; a socket that didn't open has the device checked and the
/// pairing registered again, at most once a minute), the rendezvous mailbox while a code is open, pushes.
actor MobileRelay: MobileRelayRoute {
    nonisolated let url: String
    private let http: Mobile.RelayHTTP
    private var device: String
    private var auth: Mobile.RelayAuth?
    private weak var hub: MobileHub?
    private let keychain: Mobile.RelayKeychain
    private let problems: @Sendable (Mobile.RelayProblem) -> Void
    /// A new device id after 409: kept by the app (the hub's `h` in every code).
    private let newDevice: @Sendable (String) async -> Void

    private struct Line {
        var target: Mobile.RelayTarget
        var task: Task<Void, Never>?
        var socket: MobileRelayLine?
        var opened = false
        var phoneOnline = false
        var lastRepair: Date = .distantPast
    }

    private var lines: [String: Line] = [:]
    private var polling: Task<Void, Never>?
    private var registering: Task<Bool, Never>?
    private let removalStore: Mobile.RelayRemovals
    private var removals: [Mobile.RelayRemovals.Entry]
    /// Pairings the relay refused with 429, by relay id: registered again once it confirms removing another one.
    private var full: [String: Mobile.RelayTarget] = [:]
    private var retrying: Task<Void, Never>?
    /// The first pause before removals are tried again; doubled up to an hour.
    private let removalPause: Duration
    /// The pause after the relay refused a pairing's socket for Pro (4402).
    private let proPause: Duration
    /// The pause after the relay answered a socket's upgrade with 5xx or 429, shared with every socket on it.
    private let downPause: Mobile.RelayDownPause
    private let outage: Mobile.RelayOutage

    init(
        url: String, device: String, http: Mobile.RelayHTTP = Mobile.RelayHTTP(), keychain: Mobile.RelayKeychain = .standard,
        removals: Mobile.RelayRemovals = .standard, removalPause: Duration = .seconds(30),
        proPause: Duration = Mobile.relayProPause, downPause: Mobile.RelayDownPause = Mobile.relayDownPause,
        outage: Mobile.RelayOutage = .shared,
        problems: @escaping @Sendable (Mobile.RelayProblem) -> Void = { _ in },
        newDevice: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.url = url
        self.device = device
        self.http = http
        self.keychain = keychain
        removalStore = removals
        self.removals = removals.load()
        self.removalPause = removalPause
        self.proPause = proPause
        self.downPause = downPause
        self.outage = outage
        self.problems = problems
        self.newDevice = newDevice
    }

    func attach(_ hub: MobileHub) {
        self.hub = hub
    }

    /// This Mac's sign-in on the relay, for its links to other computers (README «Computers as controllers»: one
    /// device id in every role); nil when the relay could not be reached.
    func authForLinks() async -> Mobile.RelayAuth? {
        guard await ensureDevice() else { return nil }
        return auth
    }

    // MARK: The device

    /// Registered on this relay (README «Relay»: before the first code; again after 401; a new id on 409). False when
    /// the relay could not be reached: the code still shows, the LAN still works.
    @discardableResult
    func ensureDevice() async -> Bool {
        if let auth, auth.url == url, auth.device == device { return true }
        let kept = await keychain.look()
        if kept == .unreadable {
            // Not «no token»: registering again would be refused (409), and a new id leaves every pairing behind.
            AppLog.error("Mobile: the relay's token can't be read from the Keychain, trying again later")
            return false
        }
        if case let .found(saved) = kept {
            if saved.url == url, saved.device == device {
                auth = saved
                return true
            }
            // About to be replaced by this relay's token: kept aside while the earlier relay has removals to hear.
            await keepEarlier(saved)
        }
        if let registering { return await registering.value }
        let task = Task { await register() }
        registering = task
        let done = await task.value
        registering = nil
        return done
    }

    private func register() async -> Bool {
        for _ in 0..<3 {
            switch await http.registerDevice(url: url, device: device) {
            case .token(let token):
                let made = Mobile.RelayAuth(url: url, device: device, token: token)
                auth = made
                await keychain.save(made)
                AppLog.info("Mobile: registered on the relay as \(device)")
                return true
            case .taken:
                // Ids are first come, first served: this Mac takes a new one for the relay (and every new code).
                device = Mobile.hex(Libsodium.random(8))
                AppLog.info("Mobile: the relay had this Mac's id already; taking a new one")
                await newDevice(device)
            case .unreachable:
                return false
            }
        }
        AppLog.error("Mobile: the relay refused three ids for this Mac")
        return false
    }

    /// The same after the relay answered 401 to `stale`: registered again (the account's calls, `MobileAccount`).
    func authForLinks(replacing stale: Mobile.RelayAuth) async -> Mobile.RelayAuth? {
        if auth == stale { await forgetToken() }
        return await authForLinks()
    }

    /// The token stopped working (401): registered again with the same id (a new one on 409).
    private func forgetToken() async {
        auth = nil
        await keychain.remove()
    }

    // MARK: Pairings

    func register(_ target: Mobile.RelayTarget) async -> Mobile.RelayRegistration {
        let result = await registerOnce(target)
        switch result {
        case .registered:
            full[target.relay] = nil
        case .taken:
            full[target.relay] = nil
            problems(.taken(pairing: target.pairing))
        case .full:
            full[target.relay] = target
            problems(.full(pairing: target.pairing))
        case .unreachable:
            break
        }
        return result
    }

    private func registerOnce(_ target: Mobile.RelayTarget) async -> Mobile.RelayRegistration {
        guard await ensureDevice(), let auth else { return .unreachable }
        let answer = await http.registerPairing(auth, relay: target.relay, pairing: target.pairing, phone: target.phone)
        if answer.status == 401 {
            await forgetToken()
            guard await ensureDevice(), let again = self.auth else { return .unreachable }
            return await http.registerPairing(again, relay: target.relay, pairing: target.pairing, phone: target.phone).result
        }
        return answer.result
    }

    /// A removal the relay confirmed may have made room: the pairings it had refused as one too many are registered
    /// again and get their socket, without waiting for the app to start again. Stops at the first one still refused.
    private func reviveFull() async {
        for target in full.values.sorted(by: { $0.relay < $1.relay }) where full[target.relay] != nil {
            guard await register(target) == .registered else { return }
            AppLog.info("Mobile: pairing \(target.pairing.prefix(8)) is on the relay now")
            problems(.cleared(pairing: target.pairing))
            open(target)
        }
    }

    private func open(_ target: Mobile.RelayTarget) {
        guard lines[target.relay] == nil else { return }
        lines[target.relay] = Line(target: target)
        lines[target.relay]?.task = Task { await self.keepOpen(target.relay) }
    }

    func connect(_ target: Mobile.RelayTarget) async -> (any MobileConnection)? {
        open(target)
        for _ in 0..<100 {
            if let line = lines[target.relay], line.opened, let socket = line.socket { return socket }
            guard lines[target.relay] != nil else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func disconnect(relay: String) async {
        if let line = lines.removeValue(forKey: relay) {
            line.task?.cancel()
            line.socket?.task.cancel(with: .normalClosure, reason: nil)
        }
        full[relay] = nil
        let entry = Mobile.RelayRemovals.Entry(url: url, relay: relay)
        if !removals.contains(entry) {
            removals.append(entry)
            removalStore.save(removals)
        }
        await retryRemovals()
    }

    /// The relay ids still to remove on this relay.
    var pendingRemovals: [String] {
        removals.filter { $0.url == url }.map(\.relay)
    }

    /// Tries every removal not yet confirmed (after a restart too); those left are tried again later, 30 s doubling to
    /// an hour, until the relay says 204 or 404.
    func retryRemovals() async {
        await tryRemovals()
        if !removals.isEmpty, retrying == nil {
            retrying = Task { await self.retryLater() }
        }
    }

    private func tryRemovals() async {
        await tryEarlierRemovals()
        let mine = removals.filter { $0.url == url }
        guard !mine.isEmpty, await ensureDevice(), let auth else { return }
        var confirmed = false
        for entry in mine {
            let status = await http.removePairing(auth, relay: entry.relay)
            if status == 204 || status == 404 {
                removals.removeAll { $0 == entry }
                removalStore.save(removals)
                confirmed = true
            } else if status == 401 {
                await forgetToken() // registered again on the next try
                break
            }
        }
        if confirmed { await reviveFull() }
    }

    /// The token of a relay this Mac used before, kept while that relay still has removals to hear.
    private func keepEarlier(_ saved: Mobile.RelayAuth) async {
        guard saved.url != url, removals.contains(where: { $0.url == saved.url }) else { return }
        var earlier = await keychain.loadEarlier()
        guard !earlier.contains(where: { $0.url == saved.url }) else { return }
        earlier.append(saved)
        await keychain.saveEarlier(earlier)
    }

    /// Removals left for a relay used before this one (the relay setting changed while they were pending): tried with
    /// that relay's token. Without the token, or once the relay no longer knows it (401), nothing here can remove
    /// them — they are let go, and that relay drops the pairings itself after 30 days unused.
    private func tryEarlierRemovals() async {
        let others = removals.filter { $0.url != url }
        guard !others.isEmpty else { return }
        if auth == nil, let saved = await keychain.load() { await keepEarlier(saved) }
        var earlier = await keychain.loadEarlier()
        for address in Set(others.map(\.url)).sorted() {
            if let old = earlier.first(where: { $0.url == address }) {
                for entry in others where entry.url == address {
                    let status = await http.removePairing(old, relay: entry.relay)
                    if status == 204 || status == 404 {
                        removals.removeAll { $0 == entry }
                    } else if status == 401 {
                        removals.removeAll { $0.url == address }
                        break
                    }
                }
            } else {
                AppLog.info("Mobile: \(others.filter { $0.url == address }.count) removal(s) for an earlier relay let go: its token is gone")
                removals.removeAll { $0.url == address }
            }
            if !removals.contains(where: { $0.url == address }) { earlier.removeAll { $0.url == address } }
        }
        removalStore.save(removals)
        await keychain.saveEarlier(earlier)
    }

    private func retryLater() async {
        var pause = removalPause
        while !Task.isCancelled, !removals.isEmpty {
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, .seconds(3600))
            await tryRemovals()
        }
        retrying = nil
    }

    func isPhoneOnline(relay: String) -> Bool {
        lines[relay]?.phoneOnline ?? false
    }

    /// Every socket closed (the relay setting changed, the app stops); nothing removed on the relay.
    func stop() {
        polling?.cancel()
        polling = nil
        retrying?.cancel()
        retrying = nil
        for line in lines.values {
            line.task?.cancel()
            line.socket?.task.cancel(with: .normalClosure, reason: nil)
        }
        lines = [:]
        full = [:]
    }

    /// One pairing's socket for as long as the pairing is kept: 1 s, doubling, at most 30 s between tries; after the
    /// relay's 4402 (beyond the free tier without Pro) `proPause`, with no repair; while the relay is down (5xx / 429
    /// to the upgrade, here or on any other socket to it) nothing until `downPause` is over, with no repair either.
    private func keepOpen(_ relay: String) async {
        var pause: Double = 1
        while !Task.isCancelled, lines[relay] != nil {
            if outage.pausedUntil(url) != nil {
                await outage.waitWhileDown(url, pause: downPause)
                continue
            }
            var opened = false
            var refused = false
            var down = false
            var lasted: TimeInterval = 0
            if await ensureDevice(), let auth, let task = http.socket(auth, relay: relay) {
                let socket = MobileRelayLine(relay: relay, task: task)
                lines[relay]?.socket = socket
                task.resume()
                let start = Date.now
                opened = await receive(socket)
                lasted = Date.now.timeIntervalSince(start)
                refused = await Mobile.closeCode(of: task).rawValue == Int(Mobile.CloseCode.proRequired.rawValue)
                down = !opened && outage.ended(task, url: url, pause: downPause) != nil
                lines[relay]?.opened = false
                lines[relay]?.phoneOnline = false
                if lines[relay]?.socket === socket { lines[relay]?.socket = nil }
                task.cancel(with: .normalClosure, reason: nil)
                await hub?.closed(socket)
            }
            // The relay won't carry this pairing until a device has Pro: the device and the pairing are fine, so no
            // repair, and the next try only after a long pause (ended early when the line goes).
            if refused {
                AppLog.info("Mobile: the relay refused a pairing's socket (Pro), next try in \(Mobile.minutes(proPause))")
                guard !Task.isCancelled, lines[relay] != nil else { return }
                try? await Task.sleep(for: proPause)
                pause = 1
                continue
            }
            // The relay is down or over its limits: the device and the pairing are fine, so no repair (its calls would
            // only be refused too); the loop's top waits out the pause, then the usual backoff starts over.
            if down {
                pause = 1
                continue
            }
            // A socket closed soon after it opened (4005: another copy of this hub opened the same pairing) keeps the
            // pause growing, so two copies don't replace each other in a tight loop.
            if opened, lasted >= 10 {
                pause = 1
            } else if !opened {
                await repair(relay)
            }
            guard !Task.isCancelled, lines[relay] != nil else { return }
            try? await Task.sleep(for: .seconds(pause))
            pause = min(pause * 2, 30)
        }
    }

    /// Reads one socket until it closes; whether it opened (the relay's presence notice always comes first).
    private func receive(_ socket: MobileRelayLine) async -> Bool {
        var opened = false
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await socket.task.receive()
            } catch {
                return opened
            }
            if !opened {
                opened = true
                lines[socket.relay]?.opened = true
                outage.up(url)
            }
            guard case .string(let text) = message else {
                continue // the relay sends text only
            }
            let bytes = Array(text.utf8)
            if let notice = Mobile.relayNotice(bytes) {
                if let notice, notice.side == "phone" {
                    lines[socket.relay]?.phoneOnline = notice.online
                    // The phone left the relay: what the hub sends goes elsewhere (or into a push), not into its queue.
                    if !notice.online { await hub?.closed(socket) }
                }
                continue
            }
            await hub?.received(bytes, from: socket)
        }
        return opened
    }

    /// A socket that didn't open (README «Relay»): at most once a minute the device's token is checked (401 → register
    /// again) and the pairing registered again (404: the relay let it go after 30 days unused, or the relay was down
    /// when it was made). 409 stops the socket: someone else has the pairing there.
    private func repair(_ relay: String) async {
        guard let line = lines[relay], Date.now.timeIntervalSince(line.lastRepair) >= 60 else { return }
        lines[relay]?.lastRepair = .now
        guard await ensureDevice(), let auth else { return }
        if await http.checkDevice(auth) == .unknown {
            await forgetToken()
            guard await ensureDevice() else { return }
        }
        switch await register(line.target) {
        case .taken, .full:
            // Retrying can't help: the person pairs again (taken) or unpairs other phones (full); a note shows it.
            AppLog.info("Mobile: pairing \(line.target.pairing.prefix(8)) can't be on the relay; its socket stops")
            lines[relay]?.task?.cancel()
            lines[relay] = nil
        case .registered, .unreachable:
            break
        }
    }

    // MARK: The rendezvous mailbox

    /// While a code of the hub is open, its mailbox is read every 1.5 s, so a phone or a computer off the LAN can pair
    /// (README «Pairing through the relay»).
    func watchRendezvous() {
        guard polling == nil else { return }
        polling = Task { await self.poll() }
    }

    private func poll() async {
        // What each open mailbox already gave; a mailbox no longer open is forgotten.
        var seen: [String: Set<String>] = [:]
        defer { polling = nil }
        while !Task.isCancelled {
            guard let hub else { return }
            let mailboxes = await hub.openRendezvous
            guard !mailboxes.isEmpty else { return }
            seen = seen.filter { mailboxes.contains($0.key) }
            if await ensureDevice(), let auth {
                for rendezvous in mailboxes {
                    let answer = await http.readRendezvous(auth, rendezvous: rendezvous)
                    if answer.status == 401 { await forgetToken() }
                    for sealed in answer.sealed where seen[rendezvous]?.contains(sealed) != true {
                        seen[rendezvous, default: []].insert(sealed)
                        await hub.mailboxRequest(sealed)
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    // MARK: Pushes

    func push(relay: String, kind: Mobile.PushBody.Kind, collapse: String, sealed: Mobile.SealedPush) async {
        guard await ensureDevice(), let auth else { return }
        let answer = await http.sendPush(auth, relay: relay, kind: kind, collapse: collapse, sealed: sealed)
        if answer.status == 401 { await forgetToken() }
        // 204 nobody to push to, 409 the phone hasn't confirmed, 429 too many, 502/503 Apple / Google: all quiet.
        AppLog.info("Mobile: push \(kind.rawValue) → \(answer.outcome.rawValue)")
    }
}

extension Mobile {
    /// Where the hub's relay token is kept: the login Keychain, through `APIKeyStore` like every secret of the app.
    struct RelayKeychain: Sendable {
        /// For tests: the values in memory instead of the Keychain.
        final class Memory: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String: String] = [:]
            private var locked = false

            /// As a Keychain that is locked or doesn't answer.
            var unreadable: Bool {
                get { lock.withLock { locked } }
                set { lock.withLock { locked = newValue } }
            }

            subscript(account: String) -> String? {
                get { lock.withLock { values[account] } }
                set { lock.withLock { values[account] = newValue } }
            }
        }

        let account: String
        let memory: Memory?

        init(account: String, memory: Memory? = nil) {
            self.account = account
            self.memory = memory
        }

        static var standard: RelayKeychain {
            RelayKeychain(account: "mobile-relay\(Mobile.variant)")
        }

        /// For tests: nothing kept.
        static var none: RelayKeychain {
            RelayKeychain(account: "")
        }

        /// The tokens of relays used before this one, kept only while they have removals to hear.
        private var earlierAccount: String { account + "-earlier" }

        private func read(_ account: String) async -> String? {
            if case let .found(text) = await lookUp(account) { text } else { nil }
        }

        private func lookUp(_ account: String) async -> APIKeyStore.Lookup {
            if let memory { return memory.unreadable ? .unreadable : memory[account].map { .found($0) } ?? .missing }
            return account.isEmpty ? .missing : await APIKeyStore.look(account: account)
        }

        enum Kept: Equatable {
            case found(RelayAuth)
            case missing
            case unreadable
        }

        /// The sign-in, told apart from one that is there but can't be read now.
        func look() async -> Kept {
            switch await lookUp(account) {
            case let .found(text): Self.decoded(RelayAuth.self, from: text).map { .found($0) } ?? .missing
            case .missing: .missing
            case .unreadable: .unreadable
            }
        }

        /// What goes into the Keychain: the JSON as base64url. `APIKeyStore` takes a plain token only — JSON itself, with
        /// its quotes and braces, was refused, so the sign-in was never kept and the hub registered anew at every start.
        static func encoded(_ value: some Encodable) -> String? {
            (try? JSONEncoder().encode(value)).map { Libsodium.base64URL([UInt8]($0)) }
        }

        static func decoded<Value: Decodable>(_ type: Value.Type, from text: String) -> Value? {
            Libsodium.fromBase64URL(text).flatMap { try? JSONDecoder().decode(type, from: Data($0)) }
        }

        private func write(_ text: String?, _ account: String, label: String) async {
            if let memory {
                // As the Keychain would: a text it refuses is not kept here either, so the tests see it.
                memory[account] = text.flatMap { APIKeyStore.isValid($0) ? $0 : nil }
            } else if !self.account.isEmpty {
                if let text {
                    try? await APIKeyStore.save(text, account: account, label: label)
                } else {
                    await APIKeyStore.delete(account: account)
                }
            }
        }

        func load() async -> RelayAuth? {
            guard let text = await read(account) else { return nil }
            return Self.decoded(RelayAuth.self, from: text)
        }

        func save(_ auth: RelayAuth) async {
            guard let text = Self.encoded(auth) else { return }
            await write(text, account, label: "ретранслятор для телефонов")
        }

        func remove() async {
            await write(nil, account, label: "")
        }

        func loadEarlier() async -> [RelayAuth] {
            guard let text = await read(earlierAccount) else { return [] }
            return Self.decoded([RelayAuth].self, from: text) ?? []
        }

        func saveEarlier(_ list: [RelayAuth]) async {
            // One Keychain item holds 512 characters: the newest relays that fit are kept.
            var kept = list
            while kept.count > 1, (Self.encoded(kept)?.count ?? 0) > 512 { kept.removeFirst() }
            guard !kept.isEmpty, let text = Self.encoded(kept) else {
                if await read(earlierAccount) != nil { await write(nil, earlierAccount, label: "") }
                return
            }
            await write(text, earlierAccount, label: "прежний ретранслятор для телефонов")
        }
    }
}
