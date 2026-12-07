import SwiftUI

/// A session's files beside its conversation (SPEC-remote-sessions stage 4): on the left what it changed or the
/// project's folders, on the right the chosen file's diff or its text, edited by hand — never while the agent answers,
/// and never over a version changed there meanwhile.
struct SessionFilesPane: View {
    let session: Session
    let source: FilesSource
    @Environment(MobileLinks.self) private var links
    @Environment(SessionStore.self) private var sessions
    @State private var model = SessionFilesModel()

    /// The agent answers now: the editor waits.
    private var answering: Bool {
        sessions.items.first { $0.id == session.id }?.state == .running
    }

    var body: some View {
        SessionFilesView(model: model, answering: answering)
            .task(id: session.id) {
                await model.start(SessionFilesClient(session: session.id, source: source, links: links))
            }
    }
}

/// The pane drawn from its model.
struct SessionFilesView: View {
    @Bindable var model: SessionFilesModel
    let answering: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 260)
            Rectangle().fill(Design.Base.separator.color).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: The list

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Показать", selection: $model.tab) {
                Text("Изменения").tag(SessionFilesModel.Tab.changes)
                Text("Все файлы").tag(SessionFilesModel.Tab.all)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    switch model.tab {
                    case .changes: changesList
                    case .all: folderList
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder private var changesList: some View {
        if let changes = model.changes {
            if changes.isEmpty {
                Text("Сессия пока ничего не изменила")
                    .scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color)
                    .padding(8)
            }
            ForEach(changes, id: \.path) { change in
                row(selected: model.selection == change.path) {
                    Task { await model.showChange(change) }
                } content: {
                    Text(verbatim: Self.letter(change.status))
                        .scaledFont(size: 10.5, weight: .bold, design: .monospaced)
                        .foregroundStyle(Self.tint(change.status))
                        .frame(width: 14)
                    Text(verbatim: change.path)
                        .scaledFont(size: 12, design: .monospaced)
                        .lineLimit(1).truncationMode(.head)
                        .help(change.from.map { "\($0) → \(change.path)" } ?? change.path)
                    Spacer(minLength: 4)
                    if let added = change.added, let removed = change.removed {
                        (Text(verbatim: "+\(added)").foregroundColor(Design.State.done.tint.color)
                            + Text(verbatim: " −\(removed)").foregroundColor(Design.State.error.tint.color))
                            .scaledFont(size: 11, design: .monospaced).monospacedDigit()
                    }
                }
            }
            if model.changesMore {
                Text("Показаны первые 500 файлов").scaledFont(size: 11).foregroundStyle(Design.Base.secondary.color).padding(8)
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 20)
        }
    }

    @ViewBuilder private var folderList: some View {
        if !model.folder.isEmpty {
            row(selected: false) {
                Task { await model.open(folder: (model.folder as NSString).deletingLastPathComponent) }
            } content: {
                Image(systemName: "arrow.turn.left.up").frame(width: 14)
                Text(verbatim: model.folder).scaledFont(size: 12, design: .monospaced).lineLimit(1).truncationMode(.head)
                    .foregroundStyle(Design.Base.secondary.color)
            }
        }
        if let entries = model.entries {
            ForEach(entries, id: \.name) { entry in
                let path = model.folder.isEmpty ? entry.name : model.folder + "/" + entry.name
                row(selected: model.selection == path) {
                    Task {
                        if entry.kind == .dir { await model.open(folder: path) } else { await model.openFile(path) }
                    }
                } content: {
                    Image(systemName: entry.kind == .dir ? "folder" : entry.kind == .link ? "arrow.up.right.square" : "doc.text")
                        .foregroundStyle(Design.Base.secondary.color)
                        .frame(width: 14)
                    Text(verbatim: entry.name).scaledFont(size: 12.5).lineLimit(1)
                    Spacer(minLength: 4)
                    if let size = entry.size {
                        Text(verbatim: size.formatted(.byteCount(style: .file)))
                            .scaledFont(size: 11).foregroundStyle(Design.Base.secondary.color).monospacedDigit()
                    }
                }
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 20)
        }
    }

    private func row(selected: Bool, _ action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 7) { content() }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Design.Base.text.color.opacity(0.08) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func letter(_ status: SessionFolderFiles.Change.Status) -> String {
        switch status {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        }
    }

    static func tint(_ status: SessionFolderFiles.Change.Status) -> Color {
        switch status {
        case .added: Design.State.done.tint.color
        case .deleted: Design.State.error.tint.color
        case .modified, .renamed: Design.State.waiting.tint.color
        }
    }

    // MARK: The file

    @ViewBuilder private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let path = model.selection {
                detailHeader(path)
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            }
            if let problem = model.problem {
                problemBar(problem)
            }
            if model.loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let diff = model.diff {
                DiffText(text: diff.text, cut: diff.cut)
            } else if let file = model.file {
                fileBody(file)
            } else if model.selection == nil {
                ContentUnavailableView(String(localized: "Выберите файл"), systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
    }

    private func detailHeader(_ path: String) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: path).scaledFont(size: 12.5, weight: .semibold, design: .monospaced).lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
            if model.saved {
                Label("Сохранено", systemImage: "checkmark").scaledFont(size: 11.5).foregroundStyle(Design.State.done.tint.color)
            }
            Spacer()
            if model.diff != nil {
                Button("Файл целиком") { Task { await model.openFile(path) } }
            } else if model.editing {
                Button("Отмена") { model.cancel() }
                Button(model.saving ? String(localized: "Сохраняю…") : String(localized: "Сохранить")) { Task { await model.save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(model.saving || answering || model.theirs != nil)
                    .help(answering ? String(localized: "Агент сейчас отвечает: файл можно изменить, когда он закончит.") : "")
            } else if model.file?.editable == true {
                Button("Изменить") { model.edit() }
                    .help("Правка уйдёт на тот компьютер, если файл там не изменился")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func problemBar(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: text).scaledFont(size: 12).foregroundStyle(Design.State.waiting.chipText.color)
            if model.theirs != nil {
                HStack(spacing: 8) {
                    Button("Взять их версию") { model.takeTheirs() }
                    Button("Записать мою поверх") { Task { await model.keepMine() } }
                        .disabled(answering)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Design.State.waiting.chip.color.opacity(0.5))
    }

    @ViewBuilder private func fileBody(_ file: SessionFilesClient.File) -> some View {
        if let text = file.text {
            if model.editing {
                if let theirs = model.theirs?.text {
                    // Both, side by side: theirs as it is there now, the person's draft.
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Там сейчас").sectionCaption().padding(.horizontal, 12).padding(.vertical, 6)
                            ScrollView { plain(theirs, top: 8) }
                        }
                        Rectangle().fill(Design.Base.separator.color).frame(width: 1)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Ваша правка").sectionCaption().padding(.horizontal, 12).padding(.vertical, 6)
                            editor
                        }
                    }
                } else {
                    editor
                }
            } else {
                ScrollView([.vertical, .horizontal]) { plain(text) }
                if !file.editable {
                    Text("Больше 1 МБ: файл показан, но не изменяется отсюда")
                        .scaledFont(size: 11).foregroundStyle(Design.Base.secondary.color).padding(10)
                }
            }
        } else {
            ContentUnavailableView(String(localized: "Это не текстовый файл"), systemImage: "doc",
                                   description: Text(verbatim: file.size.formatted(.byteCount(style: .file))))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var editor: some View {
        TextEditor(text: $model.draft)
            .font(.system(size: 12.5, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(8)
            .overlay(alignment: .bottomLeading) {
                if answering {
                    Text("Агент сейчас отвечает: файл можно изменить, когда он закончит.")
                        .scaledFont(size: 11).foregroundStyle(Design.State.waiting.chipText.color)
                        .padding(8)
                }
            }
    }

    /// `top` lines a text up with the editor beside it.
    private func plain(_ text: String, top: CGFloat = 14) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12.5, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .padding(.top, top)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A unified diff with its lines tinted: added green, removed red, the `@@` lines grey.
struct DiffText: View {
    let text: String
    let cut: Bool

    var body: some View {
        GeometryReader { view in
            ScrollView([.vertical, .horizontal]) { lines(width: view.size.width) }
        }
    }

    /// Each line at least as wide as the view, so a tint runs to its edge.
    private func lines(width: CGFloat) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                if text.isEmpty {
                    Text("Дифф пуст: файл не текстовый или не изменился").scaledFont(size: 12)
                        .foregroundStyle(Design.Base.secondary.color).padding(14)
                }
                ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line.isEmpty ? " " : String(line))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Self.color(line))
                        .padding(.horizontal, 14)
                        .frame(minWidth: width, maxWidth: .infinity, alignment: .leading)
                        .background(Self.background(line))
                }
                if cut {
                    Text("Дифф длинный: показано начало").scaledFont(size: 11)
                        .foregroundStyle(Design.Base.secondary.color).padding(14)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 8)
    }

    private static func color(_ line: Substring) -> Color {
        if line.hasPrefix("@@") { return Design.Base.secondary.color }
        if line.hasPrefix("+") { return Design.State.done.tint.color }
        if line.hasPrefix("-") { return Design.State.error.tint.color }
        return Design.Base.text.color
    }

    private static func background(_ line: Substring) -> Color {
        if line.hasPrefix("+") { return Design.State.done.tint.color.opacity(0.08) }
        if line.hasPrefix("-") { return Design.State.error.tint.color.opacity(0.08) }
        return .clear
    }
}
