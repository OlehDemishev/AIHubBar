import AppKit
import SwiftUI

/// «Сравнение»: the two runs of a pair side by side — the outcome, the answer and the files each one changed.
struct PairCompareWindow: View {
    @Environment(RunStore.self) private var runs
    @Environment(\.openWindow) private var openWindow
    @State private var changes: [String: SessionChanges] = [:]
    @State private var copied = false
    @State private var shown: ShownDiff?
    @State private var keepError: String?
    /// The branch the project's folder is on: where «Влить в …» merges.
    @State private var target: String?

    /// The diff in the sheet: one side's file, or one variant against the other.
    private struct ShownDiff: Identifiable {
        var id = UUID()
        var title: String
        var lines: [PairCompare.DiffLine]
        var cut: Bool
    }

    private var sides: [BackgroundRun]? { runs.selectedPair.flatMap { PairCompare.sides($0, runs: runs.runs) } }

    var body: some View {
        Group {
            if let sides {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(sides[0].project): \(sides[0].task)")
                        .scaledFont(.headline)
                        .lineLimit(2)
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(sides) { run in
                            side(run, common: PairCompare.common(changes[sides[0].id], changes[sides[1].id]))
                        }
                    }
                    if let keepError {
                        // On its own row: next to the footer's buttons it was cut after two lines (seen live 2026-11-20).
                        Label { Text(verbatim: keepError) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .scaledFont(.caption)
                            .foregroundStyle(.attention)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    footer(sides)
                }
                .padding(16)
            } else {
                Text("Нет пары задач для сравнения")
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, minHeight: 380)
        .sheet(item: $shown) { diff in diffSheet(diff) }
        .task(id: runs.selectedPair) {
            changes = [:]
            target = nil
            keepError = nil
            while !Task.isCancelled {
                guard let sides else { return }
                target = await GitService.currentBranch(in: sides[0].projectPath)
                for run in sides {
                    if let read = await SessionChangesStore.read(folder: run.folder, since: run.startedAt) { changes[run.id] = read }
                }
                if sides.allSatisfy(\.state.isFinished) { return }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func side(_ run: BackgroundRun, common: Set<String>) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if run.discarded == true, let merged = run.mergedInto {
                        Text("влит в \(merged), папка убрана").foregroundStyle(.success)
                    } else if run.discarded == true {
                        Text("удалён").foregroundStyle(.attention)
                    } else if let merged = run.mergedInto {
                        Text("влит в \(merged)").foregroundStyle(.success)
                    } else {
                        Text(run.state.title).foregroundStyle(run.state.color)
                    }
                    if let branch = run.worktreeBranch { Text(branch).monospaced().lineLimit(1).truncationMode(.middle) }
                    Spacer(minLength: 0)
                    if let changes = changes[run.id], !changes.isEmpty { Text(changes.summary).monospacedDigit() }
                }
                .scaledFont(.caption)
                .foregroundStyle(Design.Base.secondary.color)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(RunMessage.outcomeText(run))
                            .scaledFont(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let changes = changes[run.id] {
                            if changes.isEmpty {
                                Text("Изменений в файлах нет").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                            }
                            ForEach(changes.files) { file in
                                Button {
                                    Task {
                                        let parsed = PairCompare.diffLines(await PairCompare.fileDiff(run, path: file.path))
                                        shown = ShownDiff(title: "\(run.agentTitle): \(file.path)", lines: parsed.lines, cut: parsed.cut)
                                    }
                                } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: common.contains(file.path) ? "arrow.left.arrow.right" : "doc")
                                        .foregroundStyle(common.contains(file.path) ? Color.accentColor : Design.Base.secondary.color)
                                        .help(common.contains(file.path) ? Text("Этот файл изменили оба") : Text(verbatim: ""))
                                        .accessibilityLabel(common.contains(file.path) ? Text("Этот файл изменили оба") : Text(verbatim: ""))
                                    Text(file.path).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    if let added = file.added, added > 0 { Text(verbatim: "+\(added)").foregroundStyle(.success) }
                                    if let removed = file.removed, removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(.failure) }
                                }
                                .scaledFont(.caption, design: .monospaced)
                                .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Показать изменения в файле")
                            }
                        }
                    }
                }
                HStack {
                    Button("Журнал") {
                        runs.selectedLogRunID = run.id
                        openWindow(.runLog)
                    }
                    Button("Открыть папку") { NSWorkspace.shared.open(URL(fileURLWithPath: run.folder)) }
                        .disabled(run.discarded == true)
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                // A row of their own: beside «Журнал» and «Открыть папку» three of them were cut to «Убрать папку…»
                // (seen live 2026-11-20).
                HStack {
                    Spacer(minLength: 0)
                    if let sides, let target, PairCompare.canMerge(run, sides: sides, target: target) {
                        ConfirmedButton(title: "Влить этот вариант?", message: PairCompare.mergeWarning(run, target: target), confirm: "Влить", role: nil) {
                            Task {
                                do {
                                    try await runs.mergeVariant(run, into: target)
                                    keepError = nil
                                } catch {
                                    keepError = error.localizedDescription
                                }
                            }
                        } label: { Text("Влить в \(target)") }
                    }
                    if PairCompare.canTidy(run) {
                        ConfirmedButton(title: "Убрать папку и ветку?", message: PairCompare.tidyWarning(run), confirm: "Убрать", role: nil) {
                            Task {
                                do {
                                    try await runs.tidyVariant(run)
                                    keepError = nil
                                } catch {
                                    keepError = error.localizedDescription
                                }
                            }
                        } label: { Text("Убрать папку и ветку") }
                    }
                    if let sides, PairCompare.canKeep(run, sides: sides), let other = sides.first(where: { $0.id != run.id }) {
                        ConfirmedButton(title: "Оставить этот вариант?", message: PairCompare.removalWarning(other), confirm: "Удалить другой вариант", role: nil) {
                            Task {
                                do {
                                    try await runs.keepVariant(run)
                                    keepError = nil
                                } catch {
                                    keepError = error.localizedDescription
                                }
                            }
                        } label: { Text("Оставить этот вариант") }
                    }
                }
                .controlSize(.small)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(4)
        } label: {
            Text(run.agentTitle).scaledFont(.subheadline, weight: .semibold)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func footer(_ sides: [BackgroundRun]) -> some View {
        let common = PairCompare.common(changes[sides[0].id], changes[sides[1].id])
        HStack {
            if !common.isEmpty {
                Label("Оба изменили файлов: \(common.count)", systemImage: "arrow.left.arrow.right")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            Spacer()
            if PairCompare.diffCommand(sides) != nil, sides.allSatisfy(\.state.isFinished), sides.allSatisfy({ $0.discarded != true }) {
                Button("Различия между вариантами") {
                    Task {
                        let parsed = PairCompare.diffLines(await PairCompare.betweenDiff(sides))
                        shown = ShownDiff(title: "\(sides[0].agentTitle) → \(sides[1].agentTitle)", lines: parsed.lines, cut: parsed.cut)
                    }
                }
                .fixedSize()
                .help("Чем вариант второго сервиса отличается от варианта первого: то, что закоммичено в обеих ветках")
            }
            if let command = PairCompare.diffCommand(sides), sides.allSatisfy({ $0.discarded != true }) {
                Button(copied ? "Скопировано" : "Скопировать команду сравнения") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                }
                .fixedSize()
                .help(Text(verbatim: command))
            }
        }
    }

    private func diffSheet(_ diff: ShownDiff) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: diff.title).scaledFont(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Закрыть") { shown = nil }.keyboardShortcut(.cancelAction)
            }
            if diff.lines.isEmpty {
                Text("Различий нет")
                    .foregroundStyle(Design.Base.secondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(diff.lines) { line in
                            Text(verbatim: line.text.isEmpty ? " " : line.text)
                                .scaledFont(.caption, weight: line.kind == .file ? .semibold : .regular, design: .monospaced)
                                .foregroundStyle(color(line.kind))
                                .padding(.top, line.kind == .file ? 6 : 0)
                                // Its own width: in a two-way scroll view a line is otherwise wrapped into a
                                // narrow column (seen live 2026-11-19).
                                .fixedSize(horizontal: true, vertical: false)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if diff.cut {
                    Text("Показано начало: строк \(PairCompare.diffLimit). Целиком — командой сравнения в терминале.")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 620, idealWidth: 760, minHeight: 360, idealHeight: 520)
    }

    private func color(_ kind: PairCompare.DiffLine.Kind) -> Color {
        switch kind {
        case .added: .success
        case .removed: .failure
        case .hunk: .secondary
        case .file, .context: .primary
        }
    }
}
