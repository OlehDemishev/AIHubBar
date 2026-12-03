import AppKit
import SwiftUI

/// The computers this one sees through the relay, in the stand-alone «Компьютеры» window (SPEC-computers-relay).
struct LinksSection: View {
    @Environment(MobileLinks.self) private var links
    @State private var unlinking: MobileLinks.Link?

    var body: some View {
        if MobileFeature.isOn, !links.links.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Через интернет").scaledFont(.headline)
                ForEach(links.links) { link in
                    HStack(spacing: 10) {
                        Image(systemName: "network")
                            .scaledFont(.title3)
                            .foregroundStyle(Design.Base.secondary.color)
                            .frame(width: 22)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: link.name).fontWeight(.medium)
                            Text(verbatim: LinkText.state(link))
                                .scaledFont(.callout)
                                .foregroundStyle(Design.Base.secondary.color)
                        }
                        Spacer()
                        Button("Отвязать…") { unlinking = link }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
            .modifier(UnlinkDialog(unlinking: $unlinking))
        }
    }
}

/// «Отвязать «MacBook Air»?»: this computer stops seeing that one.
struct UnlinkDialog: ViewModifier {
    @Environment(MobileLinks.self) private var links
    @Binding var unlinking: MobileLinks.Link?
    var done: () -> Void = {}

    func body(content: Content) -> some View {
        content.confirmationDialog(
            unlinking.map { String(localized: "Отвязать «\($0.name)»?") } ?? "",
            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } })
        ) {
            Button("Отвязать", role: .destructive) {
                if let unlinking { links.unlink(unlinking.id) }
                unlinking = nil
                done()
            }
            Button("Отмена", role: .cancel) { unlinking = nil }
        } message: {
            Text("Этот Mac перестанет видеть сессии того компьютера. Чтобы вернуть, свяжите их снова.")
        }
    }
}

enum LinkText {
    /// «на связи · через интернет», «не на связи · был 12 мин назад».
    static func state(_ link: MobileLinks.Link, now: Date = .now) -> String {
        let route = switch link.route {
        case .lan?: String(localized: "напрямую")
        case .relay?: String(localized: "через интернет")
        case nil: nil as String?
        }
        if link.viaSSH { return String(localized: "на связи по SSH") }
        if link.online { return [String(localized: "на связи"), route].compactMap { $0 }.joined(separator: " · ") }
        guard let seen = link.lastSeen else { return String(localized: "не на связи") }
        return String(localized: "не на связи · был \(seen.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))")
    }
}

/// «Связать через интернет…»: the code copied on the other computer («Привязать компьютер» → «Скопировать код»),
/// then the six digits to compare there, where «Привязать» is pressed.
struct LinkSheet: View {
    @Environment(MobileLinks.self) private var links
    @Environment(MobileAccount.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    /// A computer of the person's account: asked for its code through the account as the sheet opens.
    var knocking: Mobile.AccountDevice?
    /// A computer added over SSH with AI Hub Bar's key: its code comes over SSH as the sheet opens, no digits.
    var overSSH: RemoteMachine?

    var body: some View {
        VStack(spacing: 16) {
            Text("Связать через интернет").scaledFont(.title2, weight: .semibold)
            content.frame(maxWidth: .infinity, minHeight: 220)
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            if let overSSH {
                links.link(overSSH: overSSH)
            } else if let knocking {
                links.link(knocking: knocking, account: account)
            } else if let copied = MobileLinks.codeOnClipboard(NSPasteboard.general.string(forType: .string)) {
                code = copied
            }
        }
        .onDisappear { links.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch links.step {
        case .idle, .failed:
            VStack(alignment: .leading, spacing: 12) {
                Text("На другом компьютере откройте «Компьютеры» → «Привязать компьютер» и нажмите «Скопировать код». Потом вставьте код сюда.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField(text: $code, prompt: Text(verbatim: "aihubbar://pair?…"), axis: .vertical) {
                    Text("Код привязки")
                }
                    .lineLimit(3...5)
                    .textFieldStyle(.roundedBorder)
                    .scaledFont(size: 12, design: .monospaced)
                Toggle(isOn: Binding(get: { links.alsoBack }, set: { links.alsoBack = $0 })) {
                    Text("И наоборот: тот компьютер тоже будет видеть этот Mac")
                }
                if case .failed(let text) = links.step {
                    Label(text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Вставить") {
                        if let copied = NSPasteboard.general.string(forType: .string) {
                            code = copied.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    Spacer()
                    Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Связать") { links.link(code: code) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(MobileLinks.codeOnClipboard(code) == nil)
                }
            }
        case .connecting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Ищу тот компьютер…").foregroundStyle(Design.Base.secondary.color)
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        case .digits(let digits):
            VStack(spacing: 14) {
                Text(verbatim: "\(digits.prefix(3)) \(digits.suffix(3))")
                    .scaledFont(size: 44, weight: .semibold, design: .monospaced)
                    .textSelection(.enabled)
                Text("Сверьте шесть цифр с тем компьютером и нажмите там «Привязать».")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                ProgressView().controlSize(.small)
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        case .linked(let name):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").scaledFont(size: 44).foregroundStyle(.success)
                Text("Этот Mac видит «\(name)». Его сессии — в панели, в разделе «На других компьютерах».")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        case .linkedBothWays(let name):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").scaledFont(size: 44).foregroundStyle(.success)
                Text("Этот Mac и «\(name)» видят друг друга. Сессии — в панели, в разделе «На других компьютерах».")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
