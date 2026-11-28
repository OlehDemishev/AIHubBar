import Foundation
import Network
import SystemConfiguration
import dnssd

/// Computers in this network that take SSH: a Mac with «Удалённый вход» on announces itself as `_ssh._tcp`, and so do
/// Linux machines with Avahi. Only for the wizard, while it is open; the address is the name the computer announces
/// (`MacBook-Air.local`), which outlives a new IP address from the router.
@MainActor
@Observable
final class SSHDiscovery {
    struct Found: Identifiable, Equatable {
        var id: String { name }
        /// What the computer calls itself: «MacBook Air Олега».
        var name: String
        /// `MacBook-Air.local`, once resolved.
        var host: String?
    }

    private(set) var found: [Found] = []
    /// The browser could not start, in its own words (no network, the local network permission declined).
    private(set) var problem: String?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var resolvers: [String: Resolver] = [:]
    @ObservationIgnored private let ownHost = SSHDiscovery.localHostName()

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_ssh._tcp", domain: "local."), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case let .service(name, _, _, _) = result.endpoint { return name }
                return nil
            }
            MainActor.assumeIsolated { self?.update(names) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case let .failed(error), let .waiting(error): self?.problem = error.localizedDescription
                case .ready: self?.problem = nil
                default: break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        resolvers.values.forEach { $0.cancel() }
        resolvers.removeAll()
    }

    private func update(_ names: [String]) {
        let names = Array(Set(names)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        found = names.map { name in found.first { $0.name == name } ?? Found(name: name) }
        for name in names where resolvers[name] == nil {
            let resolver = Resolver(name: name) { [weak self] host in
                MainActor.assumeIsolated { self?.resolved(name, host: host) }
            }
            resolvers[name] = resolver
            resolver.start()
        }
        for name in resolvers.keys where !names.contains(name) {
            resolvers.removeValue(forKey: name)?.cancel()
        }
    }

    private func resolved(_ name: String, host: String) {
        // Not from inside its own callback: the resolver goes on the next turn of the queue.
        if let resolver = resolvers.removeValue(forKey: name) { DispatchQueue.main.async { resolver.cancel() } }
        // This Mac announces itself too.
        if let ownHost, host.caseInsensitiveCompare(ownHost) == .orderedSame {
            found.removeAll { $0.name == name }
            return
        }
        guard let index = found.firstIndex(where: { $0.name == name }) else { return }
        found[index].host = host
    }

    nonisolated static func localHostName() -> String? {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" }
    }

    nonisolated static func computerName() -> String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    /// `MacBook-Air.local.` → `MacBook-Air.local`; nil for a target `ssh` could not take as one word.
    nonisolated static func host(fromTarget target: String) -> String? {
        let host = target.hasSuffix(".") ? String(target.dropLast()) : target
        return RemoteMachine.isValidHost(host) && !host.contains("@") ? host : nil
    }
}

/// One `DNSServiceResolve`: the service's target host. Its callback comes on the main queue.
private final class Resolver: @unchecked Sendable {
    private let name: String
    private let done: (String) -> Void
    private var ref: DNSServiceRef?

    init(name: String, done: @escaping (String) -> Void) {
        self.name = name
        self.done = done
    }

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceResolve(&ref, 0, 0, name, "_ssh._tcp", "local.", { _, _, _, errorCode, _, target, _, _, _, context in
            guard errorCode == kDNSServiceErr_NoError, let target, let context else { return }
            let resolver = Unmanaged<Resolver>.fromOpaque(context).takeUnretainedValue()
            if let host = SSHDiscovery.host(fromTarget: String(cString: target)) { resolver.done(host) }
        }, context)
        guard error == kDNSServiceErr_NoError, let ref else {
            self.ref = nil
            return
        }
        DNSServiceSetDispatchQueue(ref, .main)
    }

    func cancel() {
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
    }

    deinit { cancel() }
}
