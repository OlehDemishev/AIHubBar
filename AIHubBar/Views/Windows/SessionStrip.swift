import SwiftUI

/// One line over the field: how far the agent's task list is and what runs beside the conversation; a click opens the
/// details (docs/specs/SPEC-session-window.md, stage 6).
struct SessionStrip: View {
    let todos: [SessionTodo]
    let work: [SessionWork.Item]
    let open: () -> Void

    /// Not for a list that is done: it says nothing about what goes on now.
    static func shows(todos: [SessionTodo], work: [SessionWork.Item]) -> Bool {
        !work.isEmpty || todos.contains { $0.status != .completed }
    }

    /// The step under way, else the next one.
    static func current(_ todos: [SessionTodo]) -> SessionTodo? {
        todos.first { $0.status == .inProgress } ?? todos.first { $0.status == .pending }
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            Button(action: open) {
                HStack(spacing: 10) {
                    if let current = Self.current(todos) {
                        Text("\(todos.count { $0.status == .completed }) из \(todos.count)")
                            .monospacedDigit().fontWeight(.semibold).foregroundStyle(Design.State.running.chipText.color)
                        Text(verbatim: current.status == .inProgress ? current.activeForm ?? current.content : current.content)
                            .lineLimit(1).truncationMode(.tail)
                    } else if let first = work.first {
                        Text(verbatim: first.title).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
                    if !work.isEmpty {
                        HStack(spacing: 6) {
                            Circle().fill(Design.State.running.tint.color).frame(width: 6, height: 6)
                            Text("в фоне: \(work.count)").monospacedDigit()
                        }
                        .foregroundStyle(Design.Base.secondary.color).fixedSize()
                    }
                }
                .scaledFont(size: 12)
                .padding(.horizontal, 20).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("План, изменения и контекст")
        }
    }
}

/// The session's subagents and background commands, with «Остановить» where AI Hub Bar runs the session.
struct SessionWorkList: View {
    let work: [SessionWork.Item]
    var stop: ((SessionWork.Item) -> Void)?
    /// Asked to stop: the button waits for the transcript to say so.
    @State private var asked: Set<String> = []

    var body: some View {
        if !work.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Агенты и команды").sectionCaption()
                ForEach(work) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: item.kind == .agent ? "person.crop.circle" : "terminal")
                            .scaledFont(size: 11).foregroundStyle(Design.Base.secondary.color).frame(width: 14)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.title).scaledFont(size: 12.5).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                                .help(item.title)
                            if let since = item.since {
                                Text(since, style: .relative).scaledFont(size: 11).monospacedDigit().foregroundStyle(Design.Base.secondary.color)
                            }
                        }
                        Spacer(minLength: 4)
                        if let stop, item.stoppable {
                            Button("Остановить") {
                                asked.insert(item.id)
                                stop(item)
                            }
                            .controlSize(.small)
                            .disabled(asked.contains(item.id))
                        }
                    }
                }
            }
        }
    }
}
