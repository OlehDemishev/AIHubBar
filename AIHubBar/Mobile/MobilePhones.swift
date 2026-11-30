import Foundation
import Observation

/// Whether the phone app's side shows in this build. Hidden in releases until the phone app is out (SPEC-1.0); a Debug
/// build, or `defaults write com.demishev.claudepult mobilePhones -bool YES`, shows it.
enum MobileFeature {
    static var isOn: Bool {
        #if DEBUG
        true
        #else
        UserDefaults.standard.bool(forKey: "mobilePhones")
        #endif
    }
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
    private(set) var step: Step = .idle
    /// Pairings another hub has on the relay: their phone reaches this Mac on the LAN only until paired again.
    private(set) var relayTaken: Set<String> = []
    /// Whether a relay is set (`Mobile.RelaySetting`): a phone off the LAN can pair and reach this Mac.
    var usesRelay: Bool { info.relay != Mobile.noRelayURL }

    @ObservationIgnored private var hub: MobileHub?
    @ObservationIgnored private var relay: MobileRelay?
    @ObservationIgnored private var server: MobileLANServer?
    @ObservationIgnored private var port: UInt16 = 0
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private let store: Mobile.PairingStore
    @ObservationIgnored private var info: Mobile.HubInfo
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// The app's data for the phones; set by the app once its stores exist.
    @ObservationIgnored var appState: MobileAppState?

    init(store: Mobile.PairingStore = .standard) {
        self.store = store
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        info = Mobile.HubInfo(
            name: Host.current().localizedName ?? "Mac", relay: Mobile.RelaySetting.url ?? Mobile.noRelayURL, app: version)
    }

    /// At launch: phones paired earlier get their server back.
    func start() {
        guard MobileFeature.isOn, !store.isEmpty else { return }
        Task { _ = try? await running() }
    }

    // MARK: Pairing

    func pairPhone() {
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

    func decide(_ accept: Bool) {
        guard case .waiting = step, let hub else { return }
        if !accept { step = .idle }
        Task { await hub.decide(accept) }
    }

    /// The sheet closed: the code goes, and the server too if no phone is paired.
    func cancel() {
        expiry?.cancel()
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
        if relay == nil, usesRelay {
            let relay = MobileRelay(
                url: info.relay, device: identity.device,
                problems: { [weak self] problem in Task { @MainActor in self?.relayProblem(problem) } },
                newDevice: { device in
                    try? Mobile.IdentityStore.replaceDevice(device)
                    await hub.setDevice(device)
                })
            self.relay = relay
            await relay.attach(hub)
            await hub.attach(relay: relay)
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
        AppLog.info("Mobile: stopped listening")
    }

    private func show(_ url: String) {
        let expires = Date().addingTimeInterval(TimeInterval(Mobile.codeLifetime))
        step = .showing(url: url, expires: expires)
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Mobile.codeLifetime))
            guard !Task.isCancelled, let self, case .showing = self.step else { return }
            self.step = .expired
        }
    }

    private func handle(_ event: Mobile.HubEvent) {
        switch event {
        case .pending(let request?):
            expiry?.cancel()
            step = .waiting(request)
        case .pending(nil):
            if case .waiting = step { step = .idle }
        case .conflict:
            step = .conflict
        case .paired(let record):
            step = .paired(record.phone.name)
            refresh()
        case .failed(let reason):
            step = .failed(Self.describe(reason))
        case .unpaired, .lost:
            refresh()
        }
    }

    private func relayProblem(_ problem: Mobile.RelayProblem) {
        switch problem {
        case .taken(let pairing): relayTaken.insert(pairing)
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
            relayTaken.formIntersection(phones.map(\.pairing))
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
