import Foundation

/// «В сети есть …» (docs/specs/SPEC-remote-tasks.md, stage 4): once a day, a while after launch, twenty seconds of the
/// wizard's own look at the network; a Mac that takes SSH and is not among the computers yet is named once, ever, in a
/// notification that opens «Компьютеры». Only for someone who has added a computer already — they have granted the
/// local network permission then, so the look never brings up macOS' question by itself.
@MainActor
final class NewComputerHint {
    private let settings: AppSettings
    private let isActive: () -> Bool
    private var discovery: SSHDiscovery?
    private let defaults: UserDefaults

    static let lastLookKey = "newComputerHintAt"
    static let shownKey = "newComputerHintShown"

    init(settings: AppSettings, isActive: @escaping () -> Bool, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.isActive = isActive
        self.defaults = defaults
    }

    func schedule() {
        Task {
            try? await Task.sleep(for: .seconds(90))
            await look()
        }
    }

    private func look() async {
        guard isActive(), !settings.remoteMachines.isEmpty else { return }
        if let last = defaults.object(forKey: Self.lastLookKey) as? Date, Date.now.timeIntervalSince(last) < 86_400 { return }
        defaults.set(Date.now, forKey: Self.lastLookKey)
        let discovery = SSHDiscovery()
        self.discovery = discovery
        discovery.start()
        try? await Task.sleep(for: .seconds(20))
        let found = discovery.found
        discovery.stop()
        self.discovery = nil
        var shown = Set(defaults.stringArray(forKey: Self.shownKey) ?? [])
        guard let new = Self.unknown(found, machines: settings.remoteMachines).first(where: { !shown.contains($0.name) }) else { return }
        shown.insert(new.name)
        defaults.set(shown.sorted(), forKey: Self.shownKey)
        AppLog.info("A computer in the network not added yet: \(new.name)")
        Notifier.post(id: "new-computer-\(new.name)",
                      title: String(localized: "В сети есть «\(new.name)»"),
                      body: String(localized: "Его можно добавить в AI Hub Bar: сессии того компьютера появятся в панели, туда можно отправлять задачи."),
                      target: .window(id: WindowID.computers.rawValue))
    }

    /// The computers found that are none of the added ones: by the address they announce, or by their name.
    nonisolated static func unknown(_ found: [SSHDiscovery.Found], machines: [RemoteMachine]) -> [SSHDiscovery.Found] {
        let hosts = Set(machines.map { ($0.host.split(separator: "@").last.map(String.init) ?? $0.host).lowercased() })
        let names = Set(machines.map { $0.name.lowercased() })
        return found.filter { item in
            guard let host = item.host?.lowercased() else { return false }
            let bare = host.hasSuffix(".") ? String(host.dropLast()) : host
            return !hosts.contains(bare) && !names.contains(item.name.lowercased())
        }
    }
}
