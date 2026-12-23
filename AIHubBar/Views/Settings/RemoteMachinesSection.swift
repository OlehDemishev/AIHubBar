import SwiftUI

/// «Сессии агентов» → «Сессии на других компьютерах»: the computers reached over SSH whose Claude Code sessions the
/// panel shows beside this Mac's (`RemoteMachines`).
struct RemoteMachinesSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RemoteMachines.self) private var remote
    @Environment(\.openWindow) private var openWindow
    /// The wizard, for a new computer (nil) or to set one up again.
    @State private var wizard: WizardTarget?

    private struct WizardTarget: Identifiable {
        let id = UUID()
        var editing: RemoteMachine?
    }

    var body: some View {
        @Bindable var settings = settings
        Section {
            ForEach($settings.remoteMachines) { $machine in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        // No labels: in the grouped form they took the row's width — the name above a cut field, the
                        // address pushed right. The prompts and the help say what each field is.
                        TextField("Название", text: $machine.name)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .help("Название")
                            .frame(minWidth: 150, idealWidth: 190, maxWidth: 220)
                        TextField("Адрес для ssh", text: $machine.host, prompt: Text(verbatim: "user@host"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .help("Адрес для ssh")
                            .autocorrectionDisabled()
                        Toggle("Показывать сессии", isOn: $machine.isOn)
                            .labelsHidden()
                            .help("Показывать сессии")
                        ConfirmedButton(title: "Убрать компьютер", message: removeMessage(machine), confirm: "Убрать", role: nil) {
                            // The value is read first: read inside the closure, it goes through the binding into the
                            // array being changed (see «Убрать аккаунт»).
                            let removed = machine
                            settings.remoteMachines.removeAll { $0.id == removed.id }
                            Task { await remote.uninstall(removed) }
                        } label: {
                            Label("Убрать компьютер", systemImage: "minus.circle").labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help("Убрать компьютер")
                    }
                    status(machine)
                }
                .padding(.vertical, 2)
            }
            HStack {
                Button("Добавить компьютер…") { wizard = WizardTarget() }
                if !settings.remoteMachines.isEmpty {
                    Button("Окно «Компьютеры»…") { openWindow(.computers) }
                }
            }
                .onAppear { if DemoMode.shownState?.hasPrefix("remote") == true, wizard == nil { wizard = WizardTarget() } }
                .sheet(item: $wizard) { target in
                    RemoteSetupSheet(model: RemoteSetupModel(settings: settings, remote: remote, editing: target.editing))
                }
            if !settings.remoteMachines.isEmpty {
                Picker("Задачи от агентов (MCP)", selection: $settings.agentTaskCheck) {
                    ForEach(AgentTaskCheck.allCases) { check in
                        Text(check.title).tag(check)
                    }
                }
                .help(String(localized: "Когда агент сам запускает задачу на другом компьютере (run_task), AI Hub Bar показывает её вам: 15 секунд на «Отменить», вопрос «Запустить?» или ничего."))
            }
        } header: {
            HStack(spacing: 6) {
                Text("Сессии на других компьютерах")
                BetaBadge()
            }
        } footer: {
            Footnote(text: String(localized: "Другой Mac, сервер или виртуальная машина на Linux, куда этот Mac входит по SSH. «Добавить компьютер…» ведёт по шагам: находит компьютеры в сети, проверяет вход и, если нужно, просит один раз ввести пароль в Терминале. Туда кладётся отслеживание AI Hub Bar (записи в ~/.claude/settings.json, с резервной копией рядом) и маленький скрипт; там нужен python3. Сессии Claude Code с того компьютера появятся в панели, с «Разрешить» и «Отклонить»."))
        }
    }

    @ViewBuilder
    private func status(_ machine: RemoteMachine) -> some View {
        let host = machine.host.trimmingCharacters(in: .whitespaces)
        if host.isEmpty {
            EmptyView()
        } else if !RemoteMachine.isValidHost(host) || host != machine.host {
            Text("В адресе могут быть буквы, цифры, точка и дефис, без пробелов: host или user@host.")
                .scaledFont(.callout)
                .foregroundStyle(.attention)
        } else {
            let link = remote.links[machine.id]
            HStack(spacing: 8) {
                if remote.settingUp.contains(machine.id) {
                    ProgressView().controlSize(.small)
                } else if let link {
                    Text(link.title)
                        .scaledFont(.callout)
                        .foregroundStyle(link == .connected ? .success : link == .connecting ? .secondary : .attention)
                }
                Spacer(minLength: 4)
                if link != .connected, machine.isOn {
                    Button("Подключиться снова") { remote.reconnect(machine) }
                }
                if link == .connected, let allowed = remote.places[machine.id]?.agents.background {
                    // Once allowed it stays here: a token that stopped working (revoked, expired) is replaced the same way.
                    Button(allowed ? "Обновить вход для фоновых задач…" : "Разрешить фоновые задачи…") { SessionActions.allowBackground(on: machine) }
                        .help(String(localized: "Откроет Терминал на том компьютере: claude setup-token и вход в браузере там, затем вставьте показанный токен. Он хранится только на том компьютере."))
                }
                if machine.usesAppKey {
                    // AI Hub Bar's key there runs only the helper: setting up again goes through the login in Terminal.
                    Button("Настроить заново…") { wizard = WizardTarget(editing: machine) }
                } else {
                    Button("Установить") { remote.install(machine) }
                        .disabled(remote.settingUp.contains(machine.id))
                }
            }
            .controlSize(.small)
            if case let .offline(reason) = link {
                Text(verbatim: reason)
                    .scaledFont(.caption)
                    .foregroundStyle(Design.Base.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let result = remote.setup[machine.id] {
                Text(verbatim: result.text)
                    .scaledFont(.callout)
                    .foregroundStyle(result.isError ? .failure : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func removeMessage(_ machine: RemoteMachine) -> String {
        String(localized: "\(machine.title): отслеживание AI Hub Bar с того компьютера тоже снимается, если он на связи.")
    }
}
