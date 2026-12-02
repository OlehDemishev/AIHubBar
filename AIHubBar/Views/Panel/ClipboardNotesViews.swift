import SwiftUI

/// «История буфера» in the panel: search, a click copies the entry back, pin, remove, clear.
struct ClipboardView: View {
    @Environment(ClipboardHistory.self) private var history
    @AppStorage(StorageKey.collapsedBlocks) private var collapsedRaw = ""
    @State private var query = ""
    @State private var copied: String?
    @State private var confirmingClear = false

    private var shown: [ClipItem] {
        let found = query.isEmpty ? history.items : history.items.filter { $0.text.localizedCaseInsensitiveContains(query) }
        return Array((found.filter(\.pinned) + found.filter { !$0.pinned }).prefix(8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                BlockTitle(block: .clipboard, title: "История буфера")
                if !history.items.isEmpty {
                    Text(verbatim: "\(history.items.count)").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                }
                Spacer()
                if !history.items.isEmpty {
                    Button("Очистить") { confirmingClear = true }
                        .buttonStyle(.link)
                        .scaledFont(.caption)
                        .help("Удалить всё, кроме закреплённого")
                }
            }
            if confirmingClear {
                HStack(spacing: 6) {
                    Text("Удалить всё, кроме закреплённого").scaledFont(.caption)
                    Spacer()
                    Button("Отмена") { confirmingClear = false }
                    Button("Очистить") {
                        confirmingClear = false
                        history.clear()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
            if !PanelBlock.collapsed(in: collapsedRaw).contains(.clipboard) {
                if history.items.isEmpty {
                    Text("Пока пусто: скопируйте что-нибудь. Пароли из менеджеров паролей не запоминаются.")
                        .scaledFont(.caption).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
                } else {
                    // Design D: a quiet field on the row colour instead of a bordered box.
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Design.Base.secondary.color)
                        TextField("Поиск", text: $query).textFieldStyle(.plain)
                    }
                    .scaledFont(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                    ForEach(shown) { item in row(item) }
                    if shown.isEmpty {
                        Text("Ничего не найдено").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func row(_ item: ClipItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.kind == .files ? "doc" : (item.pinned ? "pin.fill" : "doc.on.clipboard"))
                .foregroundStyle(item.pinned ? Design.State.waiting.tint.color : .secondary)
                .frame(width: 14)
                .help(item.pinned ? String(localized: "Закреплено") : item.kind == .files ? String(localized: "Скопированные файлы") : String(localized: "Скопированный текст"))
            Button {
                history.copy(item)
                copied = item.id
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if copied == item.id { copied = nil }
                }
            } label: {
                Text(item.text.replacingOccurrences(of: "\n", with: " ⏎ "))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Скопировать") + (item.sourceApp.map { " · \($0)" } ?? ""))
            if copied == item.id {
                Text("скопировано").foregroundStyle(Design.State.done.tint.color)
            } else {
                Text(RelativeTime.ago(item.date, now: .now)).foregroundStyle(Design.Base.secondary.color)
            }
            let pinTitle = item.pinned ? String(localized: "Открепить") : String(localized: "Закрепить")
            Button { history.togglePin(item) } label: {
                Label(pinTitle, systemImage: item.pinned ? "pin.slash" : "pin").labelStyle(.iconOnly)
            }
            .help(pinTitle)
            Button { history.remove(item) } label: { Label("Удалить", systemImage: "xmark").labelStyle(.iconOnly) }
                .help("Удалить")
        }
        .buttonStyle(.borderless)
        .scaledFont(.caption)
    }
}

/// «Заметки» in the panel: tabs over Markdown files, an editor, a new note, open in an editor, to the Trash.
struct NotesView: View {
    @Environment(NotesStore.self) private var notes
    @AppStorage(StorageKey.collapsedBlocks) private var collapsedRaw = ""
    @State private var confirmingTrash = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BlockTitle(block: .notes, title: "Заметки")
                Spacer()
                Button { notes.create() } label: { Label("Новая заметка", systemImage: "plus").labelStyle(.iconOnly) }
                    .help("Новая заметка")
                Button { notes.openInEditor() } label: { Label("Открыть в редакторе", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly) }
                    .help("Открыть в редакторе")
                Button { confirmingTrash = true } label: { Label("В корзину", systemImage: "trash").labelStyle(.iconOnly) }
                    .help("В корзину")
                    // Folded, the question under the note would not be seen.
                    .disabled(notes.selected == nil || PanelBlock.collapsed(in: collapsedRaw).contains(.notes))
            }
            .buttonStyle(.borderless)
            if !PanelBlock.collapsed(in: collapsedRaw).contains(.notes) {
                if notes.names.count > 1 {
                    Picker("Заметки", selection: Binding(get: { notes.selected ?? "" }, set: { notes.select($0) })) {
                        ForEach(notes.names, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
                TextEditor(text: Binding(get: { notes.text }, set: { notes.edit($0) }))
                    .scaledFont(.callout, design: .monospaced)
                    .frame(height: 140)
                    .scrollContentBackground(.hidden)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                if let error = notes.lastError {
                    Label("Не сохранено: \(error)", systemImage: "exclamationmark.triangle")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.State.waiting.tint.color)
                }
                if confirmingTrash, let name = notes.selected {
                    HStack(spacing: 6) {
                        Text("«\(name)» — в корзину?").scaledFont(.caption)
                        Spacer()
                        Button("Отмена") { confirmingTrash = false }
                        Button("В корзину") {
                            confirmingTrash = false
                            notes.trashSelected()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onAppear { notes.reload() }
        .onDisappear { notes.flush() }
    }
}
