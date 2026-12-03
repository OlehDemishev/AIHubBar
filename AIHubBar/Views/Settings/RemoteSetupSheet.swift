import AppKit
import SwiftUI

/// «Добавить компьютер…»: the wizard that takes the person from «which computer» to its sessions in the panel
/// (`RemoteSetupModel`), one check at a time, with the one thing to do when a check fails.
struct RemoteSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: RemoteSetupModel

    init(model: RemoteSetupModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("Добавить компьютер").scaledFont(.title2, weight: .semibold)
                BetaBadge()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.phase {
                    case .choose: choose
                    case .checks: checks
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 300, maxHeight: 460)
            Divider()
            buttons
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
    }

    // MARK: - Which computer

    @ViewBuilder
    private var choose: some View {
        @Bindable var model = model
        Text("Выберите компьютер, сессии которого показывать в панели: другой Mac, сервер или виртуальную машину на Linux.")
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 4) {
            Text("В этой сети").scaledFont(.headline)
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
            }
            ForEach(model.discovery.found) { found in
                candidate(title: found.name, detail: found.host, selected: found.host.map { $0 == model.address } ?? false) {
                    model.pick(found)
                }
            }
        }

        if !model.configHosts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "~/.ssh/config").scaledFont(.headline)
                ForEach(model.configHosts, id: \.self) { host in
                    candidate(title: host, detail: nil, selected: model.address == host && model.user.isEmpty) {
                        model.pick(configHost: host)
                    }
                }
            }
        }

        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Адрес")
                TextField("Адрес", text: $model.address, prompt: Text(verbatim: "MacBook-Air.local"))
                    .labelsHidden()
                    .autocorrectionDisabled()
            }
            GridRow {
                Text("Пользователь там")
                TextField("Пользователь там", text: $model.user, prompt: Text("из ~/.ssh/config"))
                    .labelsHidden()
                    .autocorrectionDisabled()
            }
            GridRow {
                Text("Название в панели")
                TextField("Название в панели", text: $model.name, prompt: Text(verbatim: model.address))
                    .labelsHidden()
            }
        }
        .textFieldStyle(.roundedBorder)
        Footnote(text: String(localized: "Пользователь — имя учётной записи на том компьютере; на Mac его видно в Системных настройках → «Пользователи и группы»."))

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
            HStack(spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Image(systemName: "desktopcomputer").foregroundStyle(Design.Base.secondary.color)
                Text(verbatim: title)
                if let detail {
                    Text(verbatim: detail).foregroundStyle(Design.Base.secondary.color).scaledFont(.callout)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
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
        VStack(alignment: .leading, spacing: 10) {
            ForEach(RemoteSetupModel.Row.allCases, id: \.self) { row in
                checkRow(row)
            }
        }
        switch model.help {
        case .none:
            EmptyView()
        case .remoteLogin:
            GroupBox { remoteLoginHelp.frame(maxWidth: .infinity, alignment: .leading) }
        case .python:
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("На том Mac выполните в Терминале команду ниже (или нажмите «Установить» в окне, которое могло там появиться), дождитесь конца установки и проверьте снова:")
                        .fixedSize(horizontal: false, vertical: true)
                    CopyableCommand(text: "xcode-select --install")
                    Text("На Linux:")
                    CopyableCommand(text: "sudo apt install python3")
                }
                .scaledFont(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case let .hostKey(command):
            GroupBox { CopyableCommand(text: command).frame(maxWidth: .infinity, alignment: .leading) }
        case .fingerprint:
            // Shown in the login row itself, above its button.
            EmptyView()
        case .reinstallClaude:
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Выполните на том компьютере в Терминале одну из команд — установщиком Claude Code или через npm, как он был установлен, — и проверьте снова:")
                        .fixedSize(horizontal: false, vertical: true)
                    CopyableCommand(text: "curl -fsSL https://claude.ai/install.sh | bash")
                    CopyableCommand(text: "npm install -g @anthropic-ai/claude-code")
                }
                .scaledFont(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The key of a computer met for the first time: what to compare before the password is typed.
    private func fingerprintBox(_ key: SSHHostKey) -> some View {
        GroupBox {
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func checkRow(_ row: RemoteSetupModel.Row) -> some View {
        let state = model.state(row)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon(state).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).foregroundStyle(state == .waiting ? .secondary : .primary)
                if let detail = Self.detail(state) {
                    Text(verbatim: detail)
                        .scaledFont(.callout)
                        .foregroundStyle(Self.isProblem(state) ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if row == .login, model.offersLogin, case let .fingerprint(key) = model.help {
                    fingerprintBox(key).padding(.top, 2)
                }
                if row == .login, model.offersLogin {
                    Group {
                        if model.hostKey == nil {
                            Button("Открыть Терминал и войти") { model.openTerminal() }
                        } else {
                            Button("Отпечаток совпадает — открыть Терминал и войти") { model.openTerminal() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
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
        case .waiting: Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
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
                Button("Проверить") { model.check() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCheck)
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
                    Button("Готово") { dismiss() }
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
            .controlSize(.small)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}
