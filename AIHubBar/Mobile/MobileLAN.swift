import Foundation
import Network
import os
import SystemConfiguration

extension Mobile {
    /// The port the hub listens on when it is free (the same as the phone's stand-in hub). The phone keeps the address
    /// from the QR code, so the port stays the same across restarts.
    static let lanPort: UInt16 = 47321
    static let bonjourType = "_aihubbar._tcp"
    /// Open sockets at once; more are closed straight away.
    static let maxLANConnections = 32
    /// One phone needs one socket; a few more cover a reconnect before the old one is seen closed.
    static let maxLANConnectionsPerHost = 4
    /// A socket that says nothing after connecting is closed: idle ones must not fill the listener.
    static let firstMessageSeconds = 15

    /// The addresses for the QR code's `l`: this Mac's IPv4 addresses on Wi-Fi and Ethernet, then its `.local` name, at most 4.
    static func lanAddresses(port: UInt16) -> [String] {
        var hosts: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            var item: UnsafeMutablePointer<ifaddrs>? = first
            while let current = item {
                defer { item = current.pointee.ifa_next }
                let flags = Int32(current.pointee.ifa_flags)
                guard let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                      flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
                // Wi-Fi and Ethernet only: `bridge*` is a VM's network here (colima), which a phone can't reach, and
                // the phone tries the first address.
                let name = String(cString: current.pointee.ifa_name)
                guard name.hasPrefix("en") else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                                  NI_NUMERICHOST) == 0 else { continue }
                let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !text.hasPrefix("169.254."), !hosts.contains(text) { hosts.append(text) }
            }
            freeifaddrs(first)
        }
        if let local = SCDynamicStoreCopyLocalHostName(nil) as String?, !local.isEmpty {
            hosts.append("\(local).local")
        }
        return hosts.prefix(4).map { "\($0):\(port)" }.filter(isLANAddress)
    }

    /// Until the app's data is wired in: this Mac alone, nothing to act on.
    struct BasicHandler: HubHandler {
        let computer: String
        let name: String

        func state(for pairing: PairingRecord) async -> JSONOut {
            .object([
                ("rev", .integer(0)),
                ("c", .object([
                    ("computers", .array([.object([
                        ("id", .string(computer)), ("name", .string(name)), ("via", .string("self")),
                        ("online", .bool(true)),
                    ])])),
                    ("sessions", .array([])), ("requests", .array([])), ("runs", .array([])), ("limits", .array([])),
                    ("hub", .array([.object([("id", .string("hub")), ("tasks_allowed", .bool(false))])])),
                ])),
            ])
        }

        func answer(_ command: HubCommand, to message: Message, from pairing: PairingRecord) async
            -> (MessageType, JSONOut)? {
            (.reply, .object([("ok", .bool(false)), ("error", .object([("code", .string("not_allowed"))]))]))
        }
    }
}

/// The hub's WebSocket server on the local network (README «Same network»): `ws://<host:port>/v1`, text messages of
/// at most 96 KiB, announced over Bonjour as `_aihubbar._tcp` with `h=<hub id>`, `v=1`. Every frame is sealed end to
/// end, so plain `ws://` is enough. Network.framework does not give the request's path, so any path is served.
final class MobileLANServer: Sendable {
    enum Failure: Error {
        case notStarted(String)
    }

    let hub: MobileHub
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.demishev.claudepult.mobile-lan")
    private let connections = Connections()

    /// `port` 0 picks a free one. `loopbackOnly` for tests: nothing outside this Mac reaches it.
    init(hub: MobileHub, port: UInt16, loopbackOnly: Bool = false, bonjour: (name: String, hubID: String)? = nil) throws {
        self.hub = hub
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.maximumMessageSize = Mobile.maxFrameJSON
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.allowLocalEndpointReuse = true
        let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: nwPort)
        }
        if let bonjour {
            listener.service = NWListener.Service(
                name: bonjour.name, type: Mobile.bonjourType, domain: nil,
                txtRecord: NWTXTRecord(["h": bonjour.hubID, "v": "1"]).data)
        }
    }

    /// Starts listening; returns the port once it is ready.
    func start() async throws -> UInt16 {
        let connections = connections, hub = hub, queue = queue
        listener.newConnectionHandler = { connection in
            let host = LANConnection.host(of: connection.endpoint)
            guard connections.count < Mobile.maxLANConnections,
                  connections.count(from: host) < Mobile.maxLANConnectionsPerHost else {
                connection.cancel()
                return
            }
            let link = LANConnection(connection, host: host, hub: hub, connections: connections)
            connections.add(link)
            link.start(on: queue)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.first() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.first() { continuation.resume(throwing: Failure.notStarted("\(error)")) }
                    listener.cancel()
                case .cancelled:
                    if once.first() { continuation.resume(throwing: Failure.notStarted("cancelled")) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        connections.closeAll()
    }
}

/// One phone's WebSocket.
private final class LANConnection: MobileConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let hub: MobileHub
    private let connections: Connections
    let host: String
    private let heard = OSAllocatedUnfairLock(initialState: false)

    /// The other side's address without its port; scoped addresses lose their interface too.
    static func host(of endpoint: NWEndpoint) -> String {
        guard case let .hostPort(host, _) = endpoint else { return "\(endpoint)" }
        return String("\(host)".prefix { $0 != "%" })
    }

    init(_ connection: NWConnection, host: String, hub: MobileHub, connections: Connections) {
        self.host = host
        self.connection = connection
        self.hub = hub
        self.connections = connections
    }

    func start(on queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.receive()
            case .failed, .cancelled: self?.finished()
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + .seconds(Mobile.firstMessageSeconds)) { [weak self] in
            guard let self, !self.heard.withLock({ $0 }) else { return }
            self.connection.cancel()
        }
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            guard error == nil,
                  let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                  as? NWProtocolWebSocket.Metadata else {
                self.connection.cancel()
                return
            }
            switch metadata.opcode {
            case .text:
                self.heard.withLock { $0 = true }
                let bytes = Array(data ?? Data())
                Task {
                    await self.hub.received(bytes, from: self)
                    self.receive()
                }
            case .close:
                self.connection.cancel()
            case .binary:
                self.close(code: Mobile.CloseCode.notText.rawValue, reason: "text only")
            default:
                self.receive()
            }
        }
    }

    private func finished() {
        guard connections.remove(self) else { return }
        Task { await hub.closed(self) }
    }

    func send(_ text: String) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }

    func close(code: UInt16, reason: String) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .privateCode(code)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
        connection.send(content: Data(reason.utf8), contentContext: context, isComplete: true,
                        completion: .contentProcessed { [connection] _ in connection.cancel() })
    }

    func cancel() {
        connection.cancel()
    }
}

/// The open sockets, shared by the listener's queue and the hub's tasks.
private final class Connections: @unchecked Sendable {
    private let lock = NSLock()
    private var open: [ObjectIdentifier: LANConnection] = [:]

    var count: Int {
        lock.withLock { open.count }
    }

    func count(from host: String) -> Int {
        lock.withLock { open.values.filter { $0.host == host }.count }
    }

    func add(_ connection: LANConnection) {
        lock.withLock { open[ObjectIdentifier(connection)] = connection }
    }

    /// Whether it was still there.
    func remove(_ connection: LANConnection) -> Bool {
        lock.withLock { open.removeValue(forKey: ObjectIdentifier(connection)) != nil }
    }

    func closeAll() {
        let all = lock.withLock { Array(open.values) }
        all.forEach { $0.cancel() }
    }
}

/// Resumes a continuation once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func first() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}
