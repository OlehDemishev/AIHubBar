import Foundation
import Observation

/// The person's account on this Mac (docs/specs/SPEC-accounts.md): signing in with Apple or Google (e-mail follows), the list of the
/// account's devices, and linking through it. A device of the account knocks; this Mac leaves it an ordinary pairing
/// code sealed to the knocker, and «Привязать?» with the six digits follows as for a code read from the screen.
@MainActor
@Observable
final class MobileAccount {
    struct Saved: Codable, Equatable, Sendable {
        var relay: String
        var account: String
        var email: String?
    }

    enum Activity: Equatable {
        case none
        case signingIn(Mobile.SignInProvider)
        case working
    }

    static let key = "mobileAccount"

    private(set) var saved: Saved?
    private(set) var view: Mobile.AccountView?
    private(set) var activity: Activity = .none
    private(set) var problem: String?

    var isSignedIn: Bool { saved != nil }
    /// The account's other computers: what «Добавить устройство» offers to link with one click.
    var otherComputers: [Mobile.AccountDevice] { (view?.devices ?? []).filter { !$0.isSelf && $0.isComputer } }

    @ObservationIgnored private let phones: MobilePhones
    @ObservationIgnored private let http: Mobile.RelayHTTP
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// Knocks answered already, so a notice repeated by the relay makes no second code.
    @ObservationIgnored private var answered: Set<String> = []
    /// When the knock that holds the hub's code was made: only a newer knock takes the code from it.
    @ObservationIgnored private var codeGivenFor: Int64?
    @ObservationIgnored private var answering = false
    @ObservationIgnored private var askedAgain = false
    /// The newest «look again» wins; an older one finds another number here and does nothing. Not a cancelled task:
    /// the look that asks for the next one runs inside the previous one and still has the relay to call.
    @ObservationIgnored private var laterTurn = 0
    @ObservationIgnored private var laterTries = 0
    /// This Mac's sign-in on the relay (`MobilePhones.relayAuthForLinks`), registered again in place of a stale one.
    @ObservationIgnored private let relayAuth: @MainActor (_ replacing: Mobile.RelayAuth?) async -> Mobile.RelayAuth?
    /// The pause after the relay answered the socket's upgrade with 5xx or 429, shared with every socket to it.
    @ObservationIgnored private let downPause: Mobile.RelayDownPause
    @ObservationIgnored private let outage: Mobile.RelayOutage

    init(
        phones: MobilePhones, http: Mobile.RelayHTTP = Mobile.RelayHTTP(), defaults: UserDefaults = .standard,
        downPause: Mobile.RelayDownPause = Mobile.relayDownPause, outage: Mobile.RelayOutage = .shared,
        relayAuth: (@MainActor (_ replacing: Mobile.RelayAuth?) async -> Mobile.RelayAuth?)? = nil
    ) {
        self.phones = phones
        self.http = http
        self.defaults = defaults
        self.downPause = downPause
        self.outage = outage
        self.relayAuth = relayAuth ?? { [phones] stale in await phones.relayAuthForLinks(replacing: stale) }
        if let text = defaults.string(forKey: Self.key),
           let read = Mobile.RelayKeychain.decoded(Saved.self, from: text), Mobile.isAccountID(read.account),
           read.relay == Mobile.RelaySetting.url {
            saved = read
        }
    }

    /// At launch: a Mac signed in earlier listens for knocks again.
    func start() {
        guard MobileFeature.isOn, saved != nil else { return }
        listen()
        Task { await refresh() }
    }

    // MARK: Signing in and out

    func signIn(_ provider: Mobile.SignInProvider) {
        // E-mail waits for a sender on the relay.
        guard activity == .none, provider != .email else { return }
        activity = .signingIn(provider)
        problem = nil
        Task {
            defer { activity = .none }
            guard var auth = await relayAuth(nil) else { return fail(Self.unreachable) }
            // A provider's token the relay refuses and a device it forgot both answer 401: the device is checked first.
            if await http.checkDevice(auth) == .unknown {
                guard let again = await relayAuth(auth) else { return fail(Self.unreachable) }
                auth = again
            }
            let nonce = Mobile.signInNonce(device: auth.device)
            let token: String
            let asked = provider == .apple
                ? await AccountSignIn.appleToken(nonce: nonce, relay: auth.url) : await AccountSignIn.googleToken(nonce: nonce)
            switch asked {
            case .success(let made): token = made
            case .failure(.cancelled): return
            case .failure(.failed):
                return fail(String(localized: "Не получилось войти. Попробуйте ещё раз."))
            }
            switch await http.signIn(auth, provider: provider, token: token, name: Mobile.accountName(ThisMac.name)).result {
            case let .signedIn(account, email):
                keep(Saved(relay: auth.url, account: account, email: email))
                AppLog.info("Account: signed in with \(provider.rawValue)")
                listen()
                await refresh()
            case .refused: fail(String(localized: "Сервер не принял вход. Попробуйте ещё раз."))
            case .off: fail(String(localized: "Этот способ входа пока выключен."))
            case .full: fail(String(localized: "В аккаунте уже 32 устройства. Уберите лишние и войдите снова."))
            case .unreachable: fail(Self.unreachable)
            }
        }
    }

    /// This Mac leaves the account; its pairings stay as they are.
    func signOut() {
        guard let saved, activity == .none else { return }
        activity = .working
        Task {
            defer { activity = .none }
            let status = await call { await (self.http.removeAccountDevice($0, account: saved.account, device: $0.device), ()) }?.status
            // 404: the relay has let this device go already.
            guard status == 204 || status == 404 else { return fail(Self.unreachable) }
            forget()
        }
    }

    /// Another device is taken out of the account (lost, sold). Its pairings are removed where they were made.
    func remove(_ device: Mobile.AccountDevice) {
        guard let saved, activity == .none, !device.isSelf else { return }
        activity = .working
        Task {
            defer { activity = .none }
            let status = await call { await (self.http.removeAccountDevice($0, account: saved.account, device: device.id), ()) }?.status
            if status != 204, status != 404 { fail(Self.unreachable) }
            await refresh()
        }
    }

    /// The account goes from the relay with its devices and sign-ins. Pairings do not depend on it and stay.
    func deleteAccount() {
        guard let saved, activity == .none else { return }
        activity = .working
        Task {
            defer { activity = .none }
            let status = await call { await (self.http.deleteAccount($0, account: saved.account), ()) }?.status
            guard status == 204 || status == 404 else { return fail(Self.unreachable) }
            AppLog.info("Account: deleted")
            forget()
        }
    }

    func refresh() async {
        guard let saved else { return }
        guard let answer = await call({ auth -> (Int, Mobile.AccountView?) in
            let read = await self.http.account(auth, account: saved.account)
            return (read.status, read.view)
        }) else { return }
        if answer.status == 404 {
            // Removed on another device, or the account was deleted there.
            AppLog.info("Account: this Mac is not in the account any more")
            forget()
        } else if let view = answer.value {
            self.view = view
            // This Mac was renamed in Sharing: the list shows the new name.
            let name = Mobile.accountName(ThisMac.name)
            if let mine = view.devices.first(where: \.isSelf), mine.name != name {
                _ = await call { await (self.http.renameAccountDevice($0, account: saved.account, name: name), ()) }
            }
        }
    }

    // MARK: Linking through the account

    /// This Mac asks another computer of the account for a pairing code: its answer opened, or nil. The code then goes
    /// the ordinary way (`MobileLinks.link`), with the six digits and the press there.
    func codeByKnock(_ device: Mobile.AccountDevice) async -> String? {
        guard let saved else { return nil }
        let keys = Libsodium.kxKeyPair()
        guard let made = await call({ await self.http.knock($0, account: saved.account, to: device.id, key: keys.publicKey) }),
              let id = made.value else { return nil }
        // The other computer answers within seconds when it is on; the knock itself lives ten minutes.
        for _ in 0..<45 {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return nil }
            guard let answer = await call({ await self.http.knockAnswer($0, account: saved.account, id: id) }) else { continue }
            if answer.status == 200, let sealed = answer.value {
                return Mobile.openKnockAnswer(sealed: sealed, publicKey: keys.publicKey, secretKey: keys.secretKey)
            }
            if answer.status == 404 { return nil }
        }
        return nil
    }

    /// The knocks waiting for this Mac get their code. One at a time: the hub has one open code.
    private func answerKnocks() async {
        // One at a time: a notice that comes while a knock is being answered is looked at right after.
        guard !answering else { return askedAgain = true }
        answering = true
        await answerNextKnock()
        answering = false
        if askedAgain {
            askedAgain = false
            await answerKnocks()
        }
    }

    private func answerNextKnock() async {
        guard let saved, let read = await call({ auth -> (Int, [Mobile.Knock]) in
            let list = await self.http.knocks(auth, account: saved.account)
            return (list.status, list.knocks)
        }) else { return AppLog.info("Account: the knocks could not be read") }
        guard let knock = Mobile.nextKnock(read.value, answered: answered) else {
            if laterTries == 0 { AppLog.info("Account: no knock to answer (\(read.status), \(read.value.count) read)") }
            laterTries = 0
            return
        }
        let newer = codeGivenFor.map { knock.at > $0 } ?? false
        guard let url = await phones.codeForKnock(replacingKnockCode: newer) else {
            if laterTries == 0 { AppLog.info("Account: a knock from \(knock.platform) waits — no code can be made now") }
            return answerLater()
        }
        guard let sealed = Mobile.sealKnockAnswer(url: url, key: knock.key) else {
            phones.cancel()
            return AppLog.error("Account: a knock's code could not be sealed")
        }
        answered.insert(knock.id)
        codeGivenFor = knock.at
        laterTries = 0
        let status = await call { await (self.http.answerKnock($0, account: saved.account, id: knock.id, sealed: sealed), ()) }?.status
        AppLog.info("Account: a knock from \(knock.platform) answered (\(status ?? 0))")
        if status != 204 { phones.cancel() }
        // Older knocks, if any, get their turn when this code is used or gone.
        if Mobile.nextKnock(read.value, answered: answered) != nil { answerLater() }
    }

    /// A knock that could not be answered now is looked at again every 5 seconds for 2 minutes: the relay sends no
    /// second notice for it.
    private func answerLater() {
        laterTurn += 1
        guard laterTries < 24 else { return laterTries = 0 }
        laterTries += 1
        let turn = laterTurn
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.laterTurn == turn, self.saved != nil else { return }
            await self.answerKnocks()
        }
    }

    // MARK: The socket

    /// The account's socket while signed in: notices only. It reconnects with a growing pause; while the relay is down
    /// (5xx / 429 to the upgrade, here or on any other socket to it) only after `downPause`, with no refresh.
    private func listen() {
        listening?.cancel()
        listening = Task { [weak self] in
            var pause: Double = 2
            while !Task.isCancelled {
                guard let self, let saved = self.saved else { return }
                let auth = await self.relayAuth(nil)
                if let auth, self.outage.pausedUntil(auth.url) != nil {
                    await self.outage.waitWhileDown(auth.url, pause: self.downPause)
                    continue
                }
                var lasted: TimeInterval = 0
                var down = false
                if let auth, let task = self.http.accountSocket(auth, account: saved.account) {
                    task.resume()
                    let start = Date.now
                    // An idle socket dies quietly (a router, sleep): without a ping this Mac would wait on it for ever
                    // and never hear a knock.
                    let pings = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(Self.pingEvery))
                            guard !Task.isCancelled else { return }
                            if await Self.answersPing(task) { continue }
                            AppLog.info("Account: the socket does not answer, opening it again")
                            return task.cancel(with: .goingAway, reason: nil)
                        }
                    }
                    if await Self.answersPing(task) {
                        AppLog.info("Account: listening for knocks")
                        self.outage.up(auth.url)
                    }
                    while !Task.isCancelled, let message = try? await task.receive() {
                        guard case .string(let text) = message else { continue }
                        switch Mobile.accountNotice(Array(text.utf8)) {
                        case "knock"?: await self.answerKnocks()
                        case "devices"?: await self.refresh()
                        default: break
                        }
                    }
                    pings.cancel()
                    lasted = Date.now.timeIntervalSince(start)
                    let code = await Mobile.closeCode(of: task)
                    let refusal = Mobile.upgradeRefusal(of: task)
                    AppLog.info("Account: the socket closed (\(code.rawValue)\(refusal.map { ", HTTP \($0.status)" } ?? "")) after \(Int(lasted)) s")
                    down = self.outage.ended(task, url: auth.url, pause: self.downPause) != nil
                    // 4000: this Mac was removed or the account deleted; any other end may be the same.
                    let removed = code.rawValue == 4000
                    task.cancel(with: .normalClosure, reason: nil)
                    // The relay down: the refresh would be refused too; the loop's top waits out the pause.
                    if !down, removed || lasted < 10 { await self.refresh() }
                }
                guard !Task.isCancelled else { return }
                if down {
                    pause = 2
                    continue
                }
                pause = lasted >= 10 ? 2 : min(pause * 2, 300)
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    /// The socket closed and not opened again; the sign-in is kept (tests).
    func stopListening() {
        listening?.cancel()
        listening = nil
    }

    private static let pingEvery: Double = 25

    /// Whether the relay answers a ping on this socket within 10 seconds. Not of the main actor: the system calls the
    /// answer on its own queue.
    nonisolated static func answersPing(_ task: URLSessionWebSocketTask, within seconds: Double = 10) async -> Bool {
        await Mobile.answersPing(task, within: seconds)
    }

    // MARK: Parts

    private static var unreachable: String {
        String(localized: "Сервер не отвечает. Проверьте интернет и попробуйте ещё раз.")
    }

    private func fail(_ text: String) {
        problem = text
    }

    private func keep(_ made: Saved) {
        saved = made
        problem = nil
        defaults.set(Mobile.RelayKeychain.encoded(made), forKey: Self.key)
    }

    private func forget() {
        listening?.cancel()
        listening = nil
        saved = nil
        view = nil
        answered = []
        codeGivenFor = nil
        laterTurn += 1
        laterTries = 0
        defaults.removeObject(forKey: Self.key)
    }

    /// One call with this Mac's device; a 401 has the device registered again and the call made once more. Nil when
    /// the relay could not be reached.
    private func call<Value: Sendable>(_ body: @MainActor (Mobile.RelayAuth) async -> (Int, Value)) async
        -> (status: Int, value: Value)? {
        guard let auth = await relayAuth(nil) else { return nil }
        var answer = await body(auth)
        if answer.0 == 401, let again = await relayAuth(auth) {
            answer = await body(again)
        }
        return answer.0 == 0 ? nil : (answer.0, answer.1)
    }
}
