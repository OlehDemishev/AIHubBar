import Foundation
import Observation

/// Whether the hub's side shows at all: linking other computers through the relay and the account, and the phones.
/// On in every build since 0.16 (Oleh, 2026-12-01: «включи ВСЕ функции которые уже есть»); kept as a switch in case it
/// has to be hidden again. The phones alone follow `Availability.phoneApp`.
enum MobileFeature {
    static let isOn = true
}

/// The phones paired with this Mac, and pairing a new one (protocol README «Pairing»): the hub and its LAN server run
/// only while a code is open or a phone is paired.
@MainActor
@Observable
final class MobilePhones {
    enum Step: Equatable {
        case idle
        case starting
        /// The QR code to show.
        case showing(url: String, expires: Date)
        /// A phone asked: its six digits to compare.
        case waiting(Mobile.PendingPairing)
        case expired
        case conflict
        case paired(String)
        case failed(String)
    }

    private(set) var phones: [Mobile.PairingRecord] = []
    /// What the app lists: the computers that see this Mac always, the phones only while the phone app is available
    /// (`Availability.phoneApp`).
    var listed: [Mobile.PairingRecord] { Availability.phoneApp ? phones : phones.filter(\.isComputer) }
    private(set) var step: Step = .idle
    /// Pairings the relay won't keep (another hub has them, or this Mac has 64 there): pairing id → why. Their phone
    /// reaches this Mac on the LAN only.
    private(set) var relayProblems: [String: Mobile.RelayProblem] = [:]

    /// The note for a phone whose pairing the relay won't keep; nil when there is none.
    func relayNote(for pairing: String) -> String? {
        switch relayProblems[pairing] {
        case .taken?: String(localized: "Ретранслятор занят другой привязкой: вне этой сети телефон не достучится до Mac. Привяжите телефон заново.")
        case .full?: String(localized: "На ретрансляторе слишком много телефонов этого Mac. Отвяжите лишние и попробуйте снова.")
        case .cleared?, nil: nil
        }
    }
    /// Whether a relay is set (`Mobile.RelaySetting`): a phone off the LAN can pair and reach this Mac.
    var usesRelay: Bool { info.relay != Mobile.noRelayURL }

    @ObservationIgnored private var hub: MobileHub?
    @ObservationIgnored private var relay: MobileRelay?
    @ObservationIgnored private var relayAttached = false
    @ObservationIgnored private var server: MobileLANServer?
    @ObservationIgnored private var port: UInt16 = 0
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private let store: Mobile.PairingStore
    @ObservationIgnored private var info: Mobile.HubInfo
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// The open code was made for a knock (`codeForKnock`): no sheet shows it.
    @ObservationIgnored private var forKnock = false
    /// Opens the «Привязать?» window when a knock's request arrives; set by the app.
    @ObservationIgnored var onKnockRequest: (() -> Void)?
    /// A knock in this network («В этой сети»): its self-declared name. A notification, not the window: anyone on the
    /// same Wi-Fi can knock, and must not be able to bring a window over the person's work.
    @ObservationIgnored var onLANKnock: ((String) -> Void)?
    /// A computer in this network asked for the code (`LANKnock`): its name while that code is on screen in the
    /// window that opened by itself.
    private(set) var knockedOverLAN: String?
    /// The app's data for the phones; set by the app once its stores exist.
    @ObservationIgnored var appState: MobileAppState?
    /// A phone or another computer is connected right now (read every second while the hub listens).
    private(set) var connected = false
    /// Told when `connected` changes: «Не спать» looks again at once.
    @ObservationIgnored var onConnectedChange: (() -> Void)?
    /// A computer this Mac agreed to see back sent its own code (`link.offer`): the code and that computer's id. Set by
    /// `MobileLinks`, which pairs with it as a controller.
    @ObservationIgnored var onLinkOffer: ((_ code: String, _ computer: String) -> Void)?
    /// A computer paired on a code approved for it (it now sees this Mac): its computer id, its name, and whether the
    /// code came over SSH (one click) rather than inside a link («и наоборот»).
    @ObservationIgnored var onLinkedBack: ((_ computer: String, _ name: String, _ overSSH: Bool) -> Void)?
    /// `pair-code` requests from the helper being answered, by id.
    @ObservationIgnored private var answering: Set<String> = []
    @ObservationIgnored private var pairCodeWatch: Task<Void, Never>?

    init(store: Mobile.PairingStore = .standard) {
        self.store = store
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        info = Mobile.HubInfo(
            name: ThisMac.name, relay: Mobile.RelaySetting.url ?? Mobile.noRelayURL, app: version)
    }

    /// At launch: phones paired earlier get their server back.
    func start() {
        guard MobileFeature.isOn else { return }
        watchPairCodes()
        if !store.isEmpty {
            Task { _ = try? await running() }
        } else if usesRelay, Mobile.RelayRemovals.standard.hasPending {
            // No phone left, but the relay hasn't confirmed removing the last one: tried again without the server.
            Task {
                guard let identity = try? await Mobile.IdentityStore.load() else { return }
                await madeRelay(identity).retryRemovals()
            }
        }
    }

    // MARK: Pairing

    func pairPhone() {
        forKnock = false
        knockedOverLAN = nil
        step = .starting
        Task {
            do {
                let hub = try await running()
                // The hub's id is in every code, so it is registered on the relay first (README «Relay»); a relay
                // that doesn't answer doesn't hold the code up.
                await relay?.ensureDevice()
                let url = try await hub.newCode(lan: Mobile.lanAddresses(port: port))
                show(url)
                await relay?.watchRendezvous()
            } catch {
                step = .failed(Self.describe(error))
            }
        }
    }

    /// `reverse`: a computer that asked to be seen back keeps «И этот Mac будет видеть …» ticked.
    func decide(_ accept: Bool, reverse: Bool = true) {
        guard case .waiting = step, let hub else { return }
        if !accept { step = .idle }
        Task { await hub.decide(accept, reverse: reverse) }
    }

    /// A code approved for one computer (README «Without the six digits»), made with no window: its request pairs with
    /// no six digits and no press. Nil when the hub could not start.
    func approvedCode(for approval: Mobile.Approval) async -> String? {
        do {
            let hub = try await running()
            await relay?.ensureDevice()
            let url = try await hub.newApprovedCode(lan: Mobile.lanAddresses(port: port), for: approval)
            await relay?.watchRendezvous()
            // An approved code nobody used: the server goes after it, unless something else keeps it.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Mobile.codeLifetime + 5))
                await self?.stopIfIdle()
            }
            return url
        } catch {
            AppLog.error("Mobile: no approved code: \(Self.describe(error))")
            return nil
        }
    }

    /// The sheet closed: the code goes, and the server too if no phone is paired.
    func cancel() {
        expiry?.cancel()
        forKnock = false
        knockedOverLAN = nil
        step = .idle
        guard let hub else { return }
        Task {
            await hub.cancelCode()
            await stopIfIdle()
        }
    }

    func unpair(_ pairing: String) {
        guard let hub else { return }
        Task {
            await hub.unpair(pairing)
            await stopIfIdle()
        }
    }

    /// This Mac's sign-in on the relay for its links to other computers (`MobileLinks`): the same device as the hub's;
    /// nil without a relay or when the relay doesn't answer.
    func relayAuthForLinks(replacing stale: Mobile.RelayAuth? = nil) async -> Mobile.RelayAuth? {
        guard usesRelay, let identity = try? await Mobile.IdentityStore.load() else { return nil }
        if let stale { return await madeRelay(identity).authForLinks(replacing: stale) }
        return await madeRelay(identity).authForLinks()
    }

    // MARK: One click over SSH

    /// The helper's `pair-code` requests (`PairCodeFiles`), read every second: each gets a code approved for the
    /// computer that asked over SSH, or a refusal.
    private func watchPairCodes() {
        guard pairCodeWatch == nil else { return }
        pairCodeWatch = Task { [weak self] in
            while !Task.isCancelled {
                let requests = await Task.detached(priority: .utility) { PairCodeFiles.requests() }.value
                guard let self else { return }
                // A request stays in the folder until the helper reads its answer: it is answered once.
                answering.formIntersection(requests.map(\.id))
                for request in requests where !answering.contains(request.id) {
                    answering.insert(request.id)
                    Task { await self.answer(request) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func answer(_ request: PairCodeFiles.Request) async {
        guard let identity = try? await Mobile.IdentityStore.load() else {
            PairCodeFiles.answer(request.id, .init(error: "no identity"))
            return
        }
        if let refusal = PairCodeFiles.refusal(request, thisComputer: identity.computer) {
            AppLog.info("Mobile: a pairing code over SSH refused: \(refusal)")
            PairCodeFiles.answer(request.id, .init(error: refusal))
            return
        }
        let approval = Mobile.Approval(why: .ssh, computer: request.computer, name: request.name, from: request.from)
        guard let url = await approvedCode(for: approval) else {
            PairCodeFiles.answer(request.id, .init(error: "failed"))
            return
        }
        AppLog.info("Mobile: a pairing code for \(request.name) over SSH from \(request.from ?? "?")")
        PairCodeFiles.answer(request.id, .init(code: url))
    }

    // MARK: A knock through the account

    /// A device of the person's account asked to be linked (README «Accounts»): an ordinary one-use code, made with
    /// no window. The request that follows opens «Привязать?» by itself (`onKnockRequest`); nothing is paired without
    /// that press. Nil while a code of the person's own is on screen: the knock waits.
    func codeForKnock(replacingKnockCode: Bool = false) async -> String? {
        switch step {
        case .showing where forKnock && replacingKnockCode:
            // A newer knock: the unused code of an older one gives way (`newCode` below replaces it in the hub).
            expiry?.cancel()
            forKnock = false
            step = .idle
        case .starting, .showing, .waiting: return nil
        case .idle, .expired, .conflict, .paired, .failed: break
        }
        do {
            let hub = try await running()
            await relay?.ensureDevice()
            let url = try await hub.newCode(lan: Mobile.lanAddresses(port: port))
            forKnock = true
            show(url)
            await relay?.watchRendezvous()
            return url
        } catch {
            AppLog.error("Mobile: no code for a knock: \(Self.describe(error))")
            return nil
        }
    }

    // MARK: A knock in this network

    /// A computer found this Mac over Bonjour and asked for its code: the window «Привязать устройство» opens with a
    /// fresh code to copy there. Nothing when a code is already on screen or being compared: the person is busy here.
    private func answerLANKnock(from name: String) async {
        guard await codeForKnock() != nil else {
            return AppLog.info("Mobile: \(name) in this network asked for a code — one is already open")
        }
        knockedOverLAN = name
        onLANKnock?(name)
    }

    // MARK: The hub and the server

    private func running() async throws -> MobileHub {
        if let hub, server != nil { return hub }
        let identity = try await Mobile.IdentityStore.load()
        appState?.computer = (identity.computer, info.name)
        let handler: any Mobile.HubHandler = appState ?? Mobile.BasicHandler(computer: identity.computer, name: info.name)
        let hub = self.hub ?? MobileHub(
            identity: identity, store: store, handler: handler, info: info,
            events: { [weak self] event in Task { @MainActor in self?.handle(event) } })
        self.hub = hub
        phones = await hub.pairings
        if usesRelay, !relayAttached {
            relayAttached = true
            let relay = madeRelay(identity)
            await relay.attach(hub)
            await hub.attach(relay: relay)
            await relay.retryRemovals()
        }
        let bonjour = (name: info.name, hubID: identity.device)
        do {
            let server = try MobileLANServer(hub: hub, port: Mobile.lanPort, bonjour: bonjour)
            port = try await server.start()
            self.server = server
        } catch {
            // The usual port is taken: any free one (a phone paired earlier finds it again through Bonjour).
            let server = try MobileLANServer(hub: hub, port: 0, bonjour: bonjour)
            port = try await server.start()
            self.server = server
        }
        AppLog.info("Mobile: listening on port \(port)")
        startPatches(hub)
        return hub
    }

    /// Changes go to the connected phones as patches, at most once a second (SPEC-mobile: at most twice).
    private func startPatches(_ hub: MobileHub) {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.server != nil else { continue }
                let connected = await hub.hasConnections
                if connected != self.connected {
                    self.connected = connected
                    AppLog.info("Mobile: " + (connected ? "a phone or computer connected" : "nothing connected"))
                    self.onConnectedChange?()
                }
                // A phone away from the Mac hears of a request, a waiting session, a finished task through a push.
                for push in self.appState?.pushEvents() ?? [] {
                    await hub.push(push)
                }
                guard await hub.hasConnections, let body = self.appState?.patch() else { continue }
                await hub.broadcast(.patch, body: body)
            }
        }
    }

    private func stopIfIdle() async {
        guard let hub, !(await hub.isNeeded) else { return }
        server?.stop()
        server = nil
        ticker?.cancel()
        ticker = nil
        if connected {
            connected = false
            onConnectedChange?()
        }
        AppLog.info("Mobile: stopped listening")
    }

    private func show(_ url: String) {
        let expires = Date().addingTimeInterval(TimeInterval(Mobile.codeLifetime))
        step = .showing(url: url, expires: expires)
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Mobile.codeLifetime))
            guard !Task.isCancelled, let self, case .showing = self.step else { return }
            // A knock's code nobody used: no window is showing it, so the server goes too.
            if self.forKnock { self.cancel() } else { self.step = .expired }
        }
    }

    private func handle(_ event: Mobile.HubEvent) {
        switch event {
        case .pending(let request?):
            expiry?.cancel()
            step = .waiting(request)
            if forKnock { onKnockRequest?() }
        case .pending(nil):
            if case .waiting = step { step = .idle }
        case .conflict:
            step = .conflict
        case .paired(let record):
            step = .paired(record.phone.name)
            refresh()
        case .linkedBack(let record):
            refresh()
            if let computer = record.phone.computer { onLinkedBack?(computer, record.phone.name, record.consent?.why == "ssh") }
        case let .linkOffered(code, _, computer):
            onLinkOffer?(code, computer)
        case let .lanKnock(name, _):
            Task { await self.answerLANKnock(from: name) }
        case .failed(let reason):
            step = .failed(Self.describe(reason))
        case .unpaired, .lost:
            refresh()
        }
    }

    /// The relay client, made once.
    private func madeRelay(_ identity: Mobile.HubIdentity) -> MobileRelay {
        if let relay { return relay }
        let made = MobileRelay(
            url: info.relay, device: identity.device,
            problems: { [weak self] problem in Task { @MainActor in self?.relayProblem(problem) } },
            newDevice: { [weak self] device in
                try? Mobile.IdentityStore.replaceDevice(device)
                await self?.setHubDevice(device)
            })
        relay = made
        return made
    }

    private func setHubDevice(_ device: String) async {
        await hub?.setDevice(device)
    }

    private func relayProblem(_ problem: Mobile.RelayProblem) {
        switch problem {
        case .taken(let pairing), .full(let pairing): relayProblems[pairing] = problem
        case .cleared(let pairing): relayProblems[pairing] = nil
        }
    }

    private static func describe(_ reason: Mobile.RelayRegistration) -> String {
        switch reason {
        case .taken: String(localized: "Ретранслятор не принял эту привязку. Сделайте новый код.")
        case .full: String(localized: "На ретрансляторе слишком много телефонов этого Mac. Отвяжите лишние и попробуйте снова.")
        case .registered, .unreachable:
            String(localized: "Ретранслятор не отвечает. Попробуйте ещё раз или привяжите телефон в той же сети, что и Mac.")
        }
    }

    private func refresh() {
        guard let hub else { return }
        Task {
            phones = await hub.pairings
            let kept = Set(phones.map(\.pairing))
            relayProblems = relayProblems.filter { kept.contains($0.key) }
        }
    }

    private static func describe(_ error: any Error) -> String {
        if let failure = error as? Mobile.IdentityStore.Failure, failure == .keyUnreadable {
            return String(localized: "Связка ключей не отдала ключ для телефонов. Откройте «Связку ключей» и разрешите доступ.")
        }
        if error is MobileLANServer.Failure {
            return String(localized: "Не получилось открыть сетевой порт для телефона.")
        }
        return String(localized: "Не получилось начать привязку.")
    }
}
