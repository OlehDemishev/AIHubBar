import Foundation
import Network
import Observation

extension Mobile {
    /// «В этой сети» (SPEC-computers-relay, way 3): a computer asks a hub it found over Bonjour to show its code.
    /// The knock carries no secret and gets none back: the hub opens its «Привязать устройство» window with a fresh
    /// code, the person copies it there, and it reaches the controller through the clipboard, as in way 2. A code
    /// fetched over the LAN itself would let anyone on the network stand in the middle and grind keys until both
    /// screens show the same six digits; the clipboard is the trusted path the digits rely on.
    enum LANKnock {
        /// One knock a hub acts on in this many seconds, whoever sends it: a stranger on the network can't keep
        /// opening the window.
        static let everySeconds: Int64 = 30

        /// The first text message on a hub's LAN socket: `{"knock": {"name", "computer"}}`.
        static func message(name: String, computer: String) -> String {
            JSONOut.object([("knock", .object([("name", .string(name)), ("computer", .string(computer))]))]).text
        }

        /// The knock's name and computer id, or nil when it isn't one: a computer id, a name of at most 128 UTF-8
        /// bytes without control characters.
        static func parse(_ value: JSON) -> (name: String, computer: String)? {
            guard let object = value.object, let name = object["name"]?.string,
                  let computer = object["computer"]?.string, isComputerID(computer) else { return nil }
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.utf8.count <= 128,
                  !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
            return (name, computer)
        }

        /// The hub's one answer before it closes the socket: `shown` (its window opened), `busy` (a knock came less
        /// than `everySeconds` ago).
        enum Answer: String, Sendable {
            case shown, busy
        }

        static func answer(_ answer: Answer) -> String {
            JSONOut.object([("knock", .string(answer.rawValue))]).text
        }

        static func parseAnswer(_ text: String) -> Answer? {
            guard let value = try? parseJSON(utf8(text)), let word = value.object?["knock"]?.string else { return nil }
            return Answer(rawValue: word)
        }

        /// Knocks on a hub at `host:port`, as the link's client reaches it (`ws://…/v1`): its answer, or nil when
        /// it didn't answer.
        static func send(name: String, computer: String, to address: String,
                         within seconds: Double = 6) async -> Answer? {
            guard isLANAddress(address), let url = URL(string: "ws://\(address)/v1") else { return nil }
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let task = session.webSocketTask(with: url)
            task.resume()
            let text = message(name: name, computer: computer)
            let answer = await withTaskGroup(of: Answer?.self) { group in
                group.addTask {
                    do {
                        try await task.send(.string(text))
                        guard case .string(let reply) = try await task.receive() else { return nil }
                        return parseAnswer(reply)
                    } catch {
                        return nil
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(seconds))
                    return nil
                }
                let first = await group.next() ?? nil
                task.cancel(with: .goingAway, reason: nil)
                group.cancelAll()
                return first
            }
            return answer
        }

        /// The IPv4 `host:port` of a hub found over Bonjour, or nil when it can't be reached within `seconds`.
        static func address(of endpoint: NWEndpoint, within seconds: Double = 4) async -> String? {
            let parameters = NWParameters.tcp
            (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
            let connection = NWConnection(to: endpoint, using: parameters)
            let queue = DispatchQueue(label: "com.demishev.aihubbar.lan-knock")
            let result = OneAnswer()
            return await withCheckedContinuation { continuation in
                result.set(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint {
                            result.finish(String("\(host)".prefix { $0 != "%" }) + ":\(port.rawValue)")
                        } else {
                            result.finish(nil)
                        }
                        connection.cancel()
                    case .failed, .cancelled:
                        result.finish(nil)
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + seconds) {
                    result.finish(nil)
                    connection.cancel()
                }
            }
        }
    }
}

/// Resumes the address's continuation once, whichever comes first: the address, a failure or the time.
private final class OneAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    func set(_ continuation: CheckedContinuation<String?, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func finish(_ address: String?) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: address)
    }
}

/// The hubs with AI Hub Bar in this network (`_aihubbar._tcp`), while «Связать через интернет» is open. A hub is
/// announced only while its server runs: a phone or computer is paired there, or a code is open.
@MainActor
@Observable
final class LANHubs {
    struct Found: Identifiable, Equatable {
        /// The hub's device id from the TXT record (`h`).
        var id: String { hub }
        let hub: String
        let name: String
        let endpoint: NWEndpoint
    }

    private(set) var found: [Found] = []
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var all: [Found] = []
    /// This Mac's own hub, which announces itself too.
    @ObservationIgnored private var ownHub: String?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Mobile.bonjourType, domain: "local."), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(Self.found)
            MainActor.assumeIsolated { self?.update(found) }
        }
        browser.start(queue: .main)
        self.browser = browser
        Task { [weak self] in
            let own = try? await Mobile.IdentityStore.load().device
            self?.ownHub = own
            self?.update(self?.all ?? [])
        }
    }

    func stop() {
        browser?.cancel()
        browser = nil
        all = []
        found = []
    }

    nonisolated static func found(_ result: NWBrowser.Result) -> Found? {
        guard case let .service(name, _, _, _) = result.endpoint, case let .bonjour(record) = result.metadata,
              let hub = record["h"], hub.wholeMatch(of: /[0-9a-f]{16}/) != nil, record["v"] == "1" else { return nil }
        return Found(hub: hub, name: name, endpoint: result.endpoint)
    }

    private func update(_ list: [Found]) {
        all = list
        var seen: Set<String> = []
        found = list
            .filter { $0.hub != ownHub && seen.insert($0.hub).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
