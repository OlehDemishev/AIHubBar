import AppKit
import SwiftUI

/// «Добавить компьютер…»: the wizard that takes the person from «which computer» to its sessions in the panel
/// (`RemoteSetupModel`), one check at a time, with the one thing to do when a check fails.
struct RemoteSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: RemoteSetupModel
    @Environment(\.panelTextScale) private var scale

    init(model: RemoteSetupModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        // Design D, as the assistant: the page's ground, groups of rows, quiet buttons and one main one.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Добавить компьютер").scaledFont(.title2, weight: .semibold)
                BetaBadge()
            }
            .padding(.horizontal, Self.inset)
            .padding(.top, 20)
            .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.phase {
                    case .choose: choose
                    case .checks: checks
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 16)
            }
            .frame(minHeight: 300, maxHeight: 460)
            Rectangle().fill(Design.Base.text.color.opacity(0.08)).frame(height: 1)
            buttons
                .padding(.horizontal, Self.inset)
                .padding(.vertical, 14)
        }
        .foregroundStyle(Design.Base.text.color)
        .buttonStyle(QuietButtonStyle())
        // Wider with larger text, so the long button of the login keeps its name whole.
        .frame(width: 560 * scale)
        .background(Design.Base.background.color)
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
    }

    private static let inset: CGFloat = 24

    // MARK: - Which computer

    @ViewBuilder
    private var choose: some View {
        @Bindable var model = model
        Text("Выберите компьютер, сессии которого показывать в панели: другой Mac, сервер или виртуальную машину на Linux.")
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 8) {
            Text("В этой сети").sectionCaption().padding(.horizontal, 4)
            if model.discovery.found.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Ищу компьютеры с включённым «Удалённым входом»…").foregroundStyle(Design.Base.secondary.color)
                }
                // macOS asks once, and finds nothing until it is answered.
                Text("Если macOS спросит, можно ли AI Hub Bar находить устройства в локальной сети, нажмите «Разрешить»: без этого компьютеры в сети не найти.")
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = model.discovery.problem {
                    Text(verbatim: problem).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                }
            } else {
                DesignGroup {
                    ForEach(model.discovery.found) { found in
                        candidate(title: found.name, detail: found.host, selected: found.host.map { $0 == model.address } ?? false) {
                            model.pick(found)
                        }
                    }
                }
            }
        }

        if !model.configHosts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                // A file's name: as written, not in capitals.
                Text(verbatim: "~/.ssh/config")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(Design.Base.secondary.color)
                    .padding(.horizontal, 4)
                DesignGroup {
                    ForEach(model.configHosts, id: \.self) { host in
                        candidate(title: host, detail: nil, selected: model.address == host && model.user.isEmpty) {
                            model.pick(configHost: host)
                        }
                    }
                }
            }
        }

        DesignGroup(footer: String(localized: "Пользователь — имя учётной записи на том компьютере; на Mac его видно в Системных настройках → «Пользователи и группы».")) {
            DesignRow("Адрес") {
                TextField("Адрес", text: $model.address, prompt: Text(verbatim: "MacBook-Air.local"))
                    .autocorrectionDisabled()
                    .sheetField()
            }
            DesignRow("Пользователь там") {
                TextField("Пользователь там", text: $model.user, prompt: Text("из ~/.ssh/config"))
                    .autocorrectionDisabled()
                    .sheetField()
            }
            DesignRow("Название в панели") {
                TextField("Название в панели", text: $model.name, prompt: Text(verbatim: model.address))
                    .sheetField()
            }
        }

        if !model.address.isEmpty, !model.canCheck {
            Text("В адресе могут быть буквы, цифры, точка и дефис, без пробелов: host или user@host.")
                .scaledFont(.callout)
                .foregroundStyle(.attention)
        }

        DisclosureGroup("Нужного компьютера нет в списке?") {
            remoteLoginHelp.padding(.top, 4)
        }
    }

    private func candidate(title: String, detail: String?, selected: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer").foregroundStyle(Design.Base.secondary.color).frame(width: 20)
                Text(verbatim: title)
                if let detail {
                    Text(verbatim: detail).foregroundStyle(Design.Base.secondary.color).scaledFont(size: 12)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .scaledFont(size: 16)
                    .foregroundStyle(selected ? Design.Base.text.color : Design.Base.secondary.color.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .designRowFrame()
            .background(Design.Base.text.color.opacity(selected ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var remoteLoginHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("На том Mac: Системные настройки → Основные → Общий доступ → включите «Удалённый вход». Через несколько секунд он появится в списке.")
                .fixedSize(horizontal: false, vertical: true)
            Text("На Linux: установите и включите SSH-сервер:")
            CopyableCommand(text: "sudo apt install openssh-server && sudo systemctl enable --now ssh")
            Text("Компьютер должен быть включён, не спать и быть в той же сети — или доступен по адресу из интернета.")
                .foregroundStyle(Design.Base.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .scaledFont(.callout)
    }

    // MARK: - Checks

    @ViewBuilder
    private var checks: some View {
        HStack(spacing: 6) {
            Image(systemName: "desktopcomputer").foregroundStyle(Design.Base.secondary.color)
            let name = model.name.trimmingCharacters(in: .whitespaces)
            Text(verbatim: name.isEmpty ? model.target : name)
                .scaledFont(.headline)
            if !name.isEmpty, name != model.target {
                Text(verbatim: model.target).foregroundStyle(Design.Base.secondary.color)
            }
        }
        DesignGroup {
            ForEach(RemoteSetupModel.Row.allCases, id: \.self) { row in
                checkRow(row)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .designRowFrame()
            }
        }
        switch model.help {
        case .none:
            EmptyView()
        case .remoteLogin:
            helpCard { remoteLoginHelp }
        case .python:
            helpCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("На том Mac выполните в Терминале команду ниже (или нажмите «Установить» в окне, которое могло там появиться), дождитесь конца установки и проверьте снова:")
                        .fixedSize(horizontal: false, vertical: true)
                    CopyableCommand(text: "xcode-select --install")
                    Text("На Linux:")
                    CopyableCommand(text: "sudo apt install python3")
                }
                .scaledFont(.callout)
            }
        case let .hostKey(command):
            helpCard { CopyableCommand(text: command) }
        case .fingerprint:
            // Shown in the login row itself, above its button.
            EmptyView()
        case .reinstallClaude:
            helpCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Выполните на том компьютере в Терминале одну из команд — установщиком Claude Code или через npm, как он был установлен, — и проверьте снова:")
                        .fixedSize(horizontal: false, vertical: true)
                    CopyableCommand(text: "curl -fsSL https://claude.ai/install.sh | bash")
                    CopyableCommand(text: "npm install -g @anthropic-ai/claude-code")
                }
                .scaledFont(.callout)
            }
        }
    }

    /// What to do about a failed check: a card on the sheet's ground, as the cards of «Справка».
    private func helpCard(@ViewBuilder _ content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Design.Base.text.color.opacity(0.03)))
            .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.07)))
    }

    /// The key of a computer met for the first time: what to compare before the password is typed.
    private func fingerprintBox(_ key: SSHHostKey) -> some View {
        helpCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Сначала убедитесь, что отвечает именно тот компьютер. Отпечаток его ключа:")
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: key.fingerprint)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("На том компьютере выполните в Терминале команду ниже и сравните строку SHA256 — она должна совпасть целиком:")
                    .fixedSize(horizontal: false, vertical: true)
                CopyableCommand(text: key.checkCommand)
                Text("Не совпадает — не продолжайте: кто-то в сети выдаёт себя за этот компьютер.")
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scaledFont(.callout)
        }
    }

    @ViewBuilder
    private func checkRow(_ row: RemoteSetupModel.Row) -> some View {
        let state = model.state(row)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon(state).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).foregroundStyle(state == .waiting ? Design.Base.secondary.color : Design.Base.text.color)
                if let detail = Self.detail(state) {
                    Text(verbatim: detail)
                        .scaledFont(.callout)
                        .foregroundStyle(Self.isProblem(state) ? Design.Base.text.color : Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if row == .login, model.offersLogin, case let .fingerprint(key) = model.help {
                    fingerprintBox(key).padding(.top, 2)
                }
                if row == .login, model.offersLogin {
                    Group {
                        if model.hostKey == nil {
                            PrimaryBarButton(title: "Открыть Терминал и войти", keys: []) { model.openTerminal() }
                        } else {
                            PrimaryBarButton(title: "Отпечаток совпадает — открыть Терминал и войти", keys: []) { model.openTerminal() }
                        }
                    }
                    .padding(.top, 2)
                }
                if row == .login, model.waitingForTerminal {
                    Text("Когда вход в Терминале закончится, мастер продолжит сам.")
                        .scaledFont(.caption)
                        .foregroundStyle(Design.Base.secondary.color)
                }
            }
        }
    }

    @ViewBuilder
    private func icon(_ state: RemoteSetupModel.State) -> some View {
        switch state {
        case .waiting: Image(systemName: "circle.dotted").foregroundStyle(Design.Base.secondary.color.opacity(0.5))
        case .running: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.success)
        case .notice: Image(systemName: "info.circle.fill").foregroundStyle(.activity)
        case .action: Image(systemName: "hand.point.right.fill").foregroundStyle(.attention)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.failure)
        }
    }

    private static func detail(_ state: RemoteSetupModel.State) -> String? {
        switch state {
        case .waiting: nil
        case let .running(text), let .ok(text), let .notice(text), let .action(text), let .failed(text): text.isEmpty ? nil : text
        }
    }

    private static func isProblem(_ state: RemoteSetupModel.State) -> Bool {
        switch state {
        case .action, .failed: true
        default: false
        }
    }

    // MARK: - Buttons

    @ViewBuilder
    private var buttons: some View {
        HStack {
            switch model.phase {
            case .choose:
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                PrimaryBarButton(title: "Проверить", keys: ["↩"]) { model.check() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCheck)
                    .opacity(model.canCheck ? 1 : 0.45)
            case .checks:
                Button("Назад") { model.back() }
                    .disabled(model.isConnected)
                Spacer()
                if !model.isConnected {
                    Button("Проверить снова") { model.check() }
                        .disabled(model.isChecking)
                    Button("Закрыть") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    PrimaryBarButton(title: "Готово", keys: ["↩"]) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

/// A command to type somewhere else, with a button that copies it.
private struct CopyableCommand: View {
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: text)
                .scaledFont(.callout, design: .monospaced)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(copied ? String(localized: "Скопировано") : String(localized: "Скопировать")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
            }
            .buttonStyle(QuietButtonStyle())
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Design.Base.text.color.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Design.Base.text.color.opacity(0.08)))
    }
}

private extension View {
    /// A field on the right of its row: no box of its own, the row is its frame, as the name's field in the assistant.
    func sheetField() -> some View {
        labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .frame(width: 250)
    }
}
