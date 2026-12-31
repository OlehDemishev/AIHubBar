import SwiftUI

/// What a session's menu asks of the window that shows it: a title to type, a deletion to confirm, a refusal to show.
/// These live in the window, not in the menu, which is gone once an item is chosen.
enum SessionManageAsk: Identifiable {
    case rename(SessionStore.Item)
    case delete(SessionStore.Item)
    case problem(String)

    var id: String {
        switch self {
        case .rename(let item): "rename-\(item.id)"
        case .delete(let item): "delete-\(item.id)"
        case .problem(let text): "problem-\(text)"
        }
    }
}

/// «Закрепить», «Переименовать…», «Завершить», «Скрыть», «Удалить переписку…» for one session (SPEC-remote-sessions stage 3): this
/// Mac's sessions here, a linked computer's through its hub. Deleting is only for this Mac's ended sessions.
struct SessionManageItems: View {
    let item: SessionStore.Item
    let ask: (SessionManageAsk) -> Void
    @Environment(SessionStore.self) private var sessions
    @Environment(HostedSessions.self) private var hosted
    @Environment(MobileLinks.self) private var links

    /// The linked computer a session is on; nil for this Mac's and for one seen over SSH.
    private var pairing: String? {
        item.session.machine.flatMap { links.pairing(forMachine: $0.id) }
    }

    private var canEnd: Bool {
        guard item.state != .ended else { return false }
        if item.session.machine == nil { return hosted.isHosted(item.id) }
        guard let pairing else { return false }
        return links.sessionRow(item.id, on: pairing)?.writable == true
    }

    static func manageable(_ item: SessionStore.Item, links: MobileLinks) -> Bool {
        item.session.machine.map { links.pairing(forMachine: $0.id) != nil } ?? true
    }

    var body: some View {
        if Self.manageable(item, links: links) {
            if item.session.pinned {
                Button("Открепить", systemImage: "pin.slash") { pin(false) }
            } else {
                Button("Закрепить", systemImage: "pin") { pin(true) }
            }
            Button("Переименовать…", systemImage: "pencil") { ask(.rename(item)) }
            if canEnd {
                Button("Завершить", systemImage: "stop.circle") { end() }
            }
            Button("Скрыть", systemImage: "eye.slash") { hide() }
            if item.session.machine == nil, item.state == .ended, !hosted.holds(item.id) {
                Divider()
                Button("Удалить переписку…", systemImage: "trash", role: .destructive) { ask(.delete(item)) }
            }
        }
    }

    private func end() {
        guard let pairing else { return hosted.end(item.id) }
        let id = item.id
        Task { if let problem = await links.manage(id, .end, on: pairing) { ask(.problem(problem)) } }
    }

    private func pin(_ pinned: Bool) {
        guard let pairing else {
            sessions.pin(item.id, pinned)
            return
        }
        let id = item.id
        Task { if let problem = await links.manage(id, .pin(pinned), on: pairing) { ask(.problem(problem)) } }
    }

    private func hide() {
        guard let pairing else {
            sessions.hide(item.id)
            return
        }
        let id = item.id
        Task { if let problem = await links.manage(id, .hide, on: pairing) { ask(.problem(problem)) } }
    }
}

/// The asks of `SessionManageItems` on a window: the title field, the confirmation, the refusal.
struct SessionManageSheets: ViewModifier {
    @Binding var ask: SessionManageAsk?
    @Environment(SessionStore.self) private var sessions
    @Environment(MobileLinks.self) private var links
    @State private var text = ""

    private var renaming: SessionStore.Item? { if case .rename(let item)? = ask { item } else { nil } }
    private var deleting: SessionStore.Item? { if case .delete(let item)? = ask { item } else { nil } }
    private var problem: String? { if case .problem(let text)? = ask { text } else { nil } }

    private func binding(_ shown: Bool) -> Binding<Bool> {
        Binding(get: { shown }, set: { if !$0 { ask = nil } })
    }

    func body(content: Content) -> some View {
        content
            .alert("Название сессии", isPresented: binding(renaming != nil), presenting: renaming) { item in
                TextField("Название", text: $text)
                Button("Сохранить") { rename(item, to: text) }
                    .keyboardShortcut(.defaultAction)
                if item.session.title != nil {
                    Button("Убрать название", role: .destructive) { rename(item, to: "") }
                }
                Button("Отмена", role: .cancel) {}
            } message: { item in
                Text("Видно в AI Hub Bar на всех устройствах; Claude Code узнает его с вашим следующим сообщением. Сессия: \(item.session.displayProject)")
            }
            .confirmationDialog("Удалить переписку?", isPresented: binding(deleting != nil), presenting: deleting) { item in
                Button("Удалить в Корзину", role: .destructive) {
                    do { try sessions.deleteConversation(item.id) } catch {
                        DispatchQueue.main.async { ask = .problem(error.localizedDescription) }
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: { item in
                Text("Переписка сессии «\(item.session.task ?? item.session.displayProject)» уйдёт в Корзину, а сессия — из списков. Продолжить её потом будет нельзя.")
            }
            .alert("Не получилось", isPresented: binding(problem != nil), presenting: problem) { _ in
                Button("OK") {}
            } message: { Text(verbatim: $0) }
            .onChange(of: renaming?.id) { text = renaming?.session.title ?? "" }
    }

    private func rename(_ item: SessionStore.Item, to title: String) {
        guard let pairing = item.session.machine.flatMap({ links.pairing(forMachine: $0.id) }) else {
            sessions.rename(item.id, to: title)
            return
        }
        Task { if let problem = await links.manage(item.id, .rename(title), on: pairing) { ask = .problem(problem) } }
    }
}

extension View {
    func sessionManageSheets(_ ask: Binding<SessionManageAsk?>) -> some View {
        modifier(SessionManageSheets(ask: ask))
    }
}
