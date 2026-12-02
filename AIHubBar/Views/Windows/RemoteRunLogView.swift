import SwiftUI

/// «Журнал задачи на другом компьютере»: a background run's log read from that computer (`run-log`), a piece at a time,
/// while it runs and once after it ends.
struct RemoteRunLogView: View {
    @Environment(RemoteMachines.self) private var remote
    @Environment(AppSettings.self) private var settings
    @State private var text = ""
    @State private var entries: [StreamJSON.Entry] = []
    @State private var unreadable = false

    private var run: RemoteSnapshot.Run? { remote.logTarget.flatMap { remote.run($0.runID, on: $0.machineID) } }

    private var computer: String {
        guard let id = remote.logTarget?.machineID, let machine = settings.remoteMachines.first(where: { $0.id == id }) else { return "" }
        return machine.name.isEmpty ? machine.host : machine.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let run {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(run.project): \(run.task ?? "")")
                        .scaledFont(.headline)
                        .lineLimit(2)
                    Text([computer, run.branch.map { String(localized: "ветка \($0)") }, run.cost.map { "≈ \(ModelPriceRow.money($0))" }]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .scaledFont(.callout)
                        .foregroundStyle(Design.Base.secondary.color)
                }
                .padding(12)
                Divider()
                if unreadable, entries.isEmpty {
                    Text("Журнал не читается: тот компьютер не на связи.")
                        .foregroundStyle(Design.Base.secondary.color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    StreamLogList(entries: entries)
                }
            } else {
                Text("Нет выбранной задачи")
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .task(id: remote.logTarget) {
            text = ""
            entries = []
            unreadable = false
            guard let target = remote.logTarget else { return }
            var offset = 0
            while !Task.isCancelled {
                if let piece = await remote.readLog(target, from: offset) {
                    unreadable = false
                    if !piece.text.isEmpty {
                        text += piece.text
                        entries = StreamJSON.entries(fromLog: text)
                    }
                    let more = piece.offset > offset
                    offset = piece.offset
                    // A big log comes in pieces: the next one at once; a finished run's log is read to its end.
                    if more, piece.text.utf8.count >= 200 * 1024 { continue }
                    if let run = remote.run(target.runID, on: target.machineID), run.state != .running, offset >= run.logSize { break }
                } else {
                    unreadable = true
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
