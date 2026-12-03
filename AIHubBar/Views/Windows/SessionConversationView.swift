import AppKit
import SwiftUI

/// What the conversation sheet shows: a local session and its transcript file.
struct ConversationTarget: Identifiable {
    let session: Session
    let url: URL
    var id: String { session.id }
}

/// A session's whole conversation, read from the agent's own file and followed live (docs/specs/SPEC-remote-sessions.md,
/// stage 1). Writing into it is stage 2: until then the session goes on in its terminal.
struct SessionConversationView: View {
    let target: ConversationTarget
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SessionTranscript.Entry] = []
    @State private var count = 0
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            if loaded, entries.isEmpty {
                ContentUnavailableView(String(localized: "В переписке пока ничего нет"), systemImage: "text.bubble")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ConversationList(entries: entries)
            }
        }
        .frame(minWidth: 620, idealWidth: 760, minHeight: 460, idealHeight: 700)
        .sectionBackground()
        .task(id: target.url) {
            while !Task.isCancelled {
                if let read = await SessionTranscriptCache.shared.entries(of: target.url, known: count) {
                    count = read.count
                    entries = read.entries
                }
                loaded = true
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Переписка").sectionCaption()
                Text(verbatim: target.session.displayProject)
                    .scaledFont(size: 17, weight: .semibold).tracking(-0.2).lineLimit(1)
                Text(verbatim: [target.session.worktreeName, target.session.agent.title].compactMap { $0 }.joined(separator: " · "))
                    .scaledFont(size: 12, design: .monospaced)
                    .foregroundStyle(Design.Base.secondary.color)
            }
            Spacer()
            Button("Открыть в Терминале") { SessionActions.show(target.session) }
                .help("Продолжить эту сессию там, где она идёт")
            Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

/// The conversation as a column of texts; it follows the end while it is scrolled there.
struct ConversationList: View {
    let entries: [SessionTranscript.Entry]
    @State private var followsEnd = true
    @State private var placed = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(entries) { entry in
                        ConversationRow(entry: entry).id(entry.id)
                    }
                    // On screen only while the conversation is scrolled to its end.
                    Color.clear.frame(height: 1)
                        .onAppear { followsEnd = true }
                        .onDisappear { followsEnd = false }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
            .onAppear {
                // Opened at its end: the latest is what one comes for.
                if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                placed = true
            }
            .onChange(of: entries.count) {
                if followsEnd || !placed, let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                placed = true
            }
        }
    }
}

/// One text of the conversation, drawn by who wrote it.
struct ConversationRow: View {
    let entry: SessionTranscript.Entry
    @State private var open = false

    var body: some View {
        switch entry.kind {
        case .user:
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Вы").sectionCaption()
                    if let at = entry.at { Text(verbatim: at.formatted(date: .omitted, time: .shortened)).sectionCaption() }
                }
                Text(verbatim: entry.text).scaledFont(size: 13.5).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Design.Base.action.color.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Design.Base.action.color.opacity(0.14)))
            .padding(.top, 6)
        case .assistant:
            Text(MarkdownText.attributed(entry.text))
                .scaledFont(size: 13.5)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        case .tool:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "chevron.right.2").imageScale(.small)
                Text(verbatim: entry.tool ?? "").fontWeight(.semibold)
                Text(verbatim: entry.text).lineLimit(3).truncationMode(.middle)
            }
            .scaledFont(size: 12, design: .monospaced)
            .foregroundStyle(Design.Base.secondary.color)
        case .result, .error:
            output
        case .note:
            HStack(spacing: 10) {
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
                Text(verbatim: entry.text).scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color).lineLimit(1).fixedSize()
                Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            }
        }
    }

    /// A tool's output: folded to its first line, an error in red; open shows all of it.
    private var output: some View {
        let failed = entry.kind == .error
        let tint = failed ? Color.failure : Design.Base.secondary.color
        let first = entry.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let more = entry.text.contains("\n") || first.count > 140
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: more ? (open ? "chevron.down" : "chevron.right") : (failed ? "xmark" : "checkmark"))
                        .imageScale(.small).frame(width: 12)
                    Text(verbatim: first.isEmpty ? String(localized: "пусто") : first).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!more)
            if open {
                Text(verbatim: entry.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.03)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .scaledFont(size: 12, design: .monospaced)
        .foregroundStyle(tint)
        .padding(.leading, 20)
    }
}
