import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The full field's parts for a session this Mac runs (docs/specs/SPEC-session-window.md, stage 5): what
/// waits in line, the pictures to send, the menu of «/» and «@», and the model, the effort and the mode.

/// Messages written while the agent answers: each can go now, be changed or removed.
struct ComposerQueue: View {
    let messages: [HostedQueued]
    let answering: Bool
    var agent = AgentKind.claudeCode.assistant
    var send: (HostedQueued) -> Void
    var edit: (HostedQueued) -> Void
    var remove: (HostedQueued) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(Design.Base.separator.color).frame(height: 1)
            Text(answering ? "Уйдёт по очереди, когда \(agent) закончит ответ" : "Ждёт вас: ответ был остановлен")
                .scaledFont(size: 11.5, weight: .medium).foregroundStyle(Design.Base.secondary.color)
                .padding(.horizontal, 20)
            ForEach(messages) { message in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if !message.pictures.isEmpty {
                        Label { Text(verbatim: "\(message.pictures.count)").monospacedDigit() } icon: { Image(systemName: "photo") }
                            .scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color)
                            .accessibilityLabel(Text("Картинок: \(message.pictures.count)"))
                    }
                    Text(verbatim: message.text).scaledFont(size: 12.5).lineLimit(2).help(message.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Отправить сейчас") { send(message) }
                        .help("\(agent) прочтёт это после текущего шага")
                    Button("Изменить") { edit(message) }
                    Button { remove(message) } label: { Image(systemName: "xmark").accessibilityLabel(Text("Убрать")) }
                        .help("Убрать")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .padding(.horizontal, 20)
            }
        }
        .padding(.bottom, 6)
    }
}

/// The pictures that go with the message being written.
struct ComposerPictures: View {
    @Binding var pictures: [HostedPicture]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(pictures) { picture in
                    HStack(spacing: 6) {
                        icon(picture).resizable().scaledToFill().frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Text(verbatim: picture.name).scaledFont(size: 11.5).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140)
                        Button { pictures.removeAll { $0.id == picture.id } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Design.Base.secondary.color)
                                .accessibilityLabel(Text("Убрать картинку \(picture.name)"))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.never)
        .padding(.top, 8)
    }

    /// A dropped file is not read before it is sent: its own icon stands for it.
    private func icon(_ picture: HostedPicture) -> Image {
        switch picture.source {
        case .file(let url): Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
        case .data(let data): NSImage(data: data).map(Image.init(nsImage:)) ?? Image(systemName: "photo")
        }
    }
}

/// The commands or the files that fit what is being typed, over the field.
struct ComposerMenu: View {
    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let about: String
    }

    let rows: [Row]
    let chosen: Int
    var pick: (Row) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Button { pick(row) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: row.title).scaledFont(size: 12.5, weight: .medium, design: .monospaced).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: row.about).scaledFont(size: 11.5).foregroundStyle(Design.Base.secondary.color).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(index == chosen ? Color.accentColor.opacity(0.16) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Design.Base.card.color))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Design.Base.separator.color))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// The model, the effort and the mode, each a quiet menu under the field.
struct ComposerChoices: View {
    let field: HostedField
    var modes = HostedField.modes
    var agent = AgentKind.claudeCode.assistant
    var choose: (HostedSessions.FieldChoice) -> Void

    var body: some View {
        if !field.models.isEmpty {
            menu(field.current?.title ?? field.model ?? String(localized: "Модель"), help: String(localized: "Модель этой сессии")) {
                ForEach(field.models) { model in
                    item(model.title, on: model.id == field.current?.id) { choose(.model(model.id)) }
                }
            }
            if let efforts = field.current?.efforts, !efforts.isEmpty {
                menu(field.effort.map(HostedField.effortTitle) ?? String(localized: "Усилие"), help: String(localized: "Сколько \(agent) думает над ответом")) {
                    ForEach(efforts, id: \.self) { effort in
                        item(HostedField.effortTitle(effort), on: effort == field.effort) { choose(.effort(effort)) }
                    }
                }
            }
        }
        if let mode = field.mode {
            menu(field.modeNames[mode] ?? HostedField.modeTitle(mode), help: String(localized: "Что \(agent) делает без вопросов")) {
                ForEach(modes, id: \.self) { item in
                    self.item(HostedField.modeTitle(item), on: item == mode) { choose(.mode(item)) }
                }
            }
        }
    }

    private func menu(_ title: String, help: String, @ViewBuilder items: () -> some View) -> some View {
        Menu(content: items) { Text(verbatim: title).scaledFont(size: 12) }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(Design.Base.secondary.color)
            .help(help)
            .accessibilityLabel(Text(verbatim: "\(help): \(title)"))
    }

    private func item(_ title: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in act() })) { Text(verbatim: title) }
    }
}

/// What the agent is writing now, under the conversation, until its transcript has it.
struct ConversationWriting: View {
    let text: String
    var agent = AgentKind.claudeCode.assistant

    /// Nil once the conversation shows it: the newest lines have what was written.
    static func shown(_ text: String?, entries: [SessionTranscript.Entry]) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let there = entries.suffix(12).contains { $0.kind == .assistant && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(text) }
        return there ? nil : text
    }

    var body: some View {
        Text(MarkdownText.attributed(text))
            .scaledFont(size: 13.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Text("\(agent) пишет: \(text)"))
    }
}

/// ⌘V with a picture or files on the clipboard: a text field takes only text, so the key is looked at before it.
struct PictureDrop: ViewModifier {
    let active: Bool
    var take: ([URL], Data?) -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                for provider in providers {
                    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url else { return }
                            Task { @MainActor in take([url], nil) }
                        }
                    } else {
                        _ = provider.loadDataRepresentation(for: .image) { data, _ in
                            guard let data else { return }
                            Task { @MainActor in take([], data) }
                        }
                    }
                }
                return !providers.isEmpty
            }
            .onChange(of: active, initial: true) { active ? start() : stop() }
            .onDisappear(perform: stop)
    }

    private func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers?.lowercased() == "v"
            else { return event }
            return MainActor.assumeIsolated { paste() } ? nil : event
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func paste() -> Bool {
        let board = NSPasteboard.general
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            take(urls, nil)
            return true
        }
        guard board.string(forType: .string) == nil, let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return false }
        take([], data)
        return true
    }
}
