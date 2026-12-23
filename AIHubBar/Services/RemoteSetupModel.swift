import Foundation
import Observation

/// The «Добавить компьютер» wizard: pick a computer, then each check in turn, with the one thing to do when one fails.
/// The only step that needs the person at the other computer's password is a login in Terminal; AI Hub Bar never
/// sees the password.
@MainActor
@Observable
final class RemoteSetupModel {
    enum Phase { case choose, checks }

    enum Row: CaseIterable {
        case reach, login, install, claude, connect

        var title: String {
            switch self {
            case .reach: String(localized: "Компьютер отвечает по SSH")
            case .login: String(localized: "Вход без пароля")
            case .install: String(localized: "Отслеживание на том компьютере")
            case .claude: String(localized: "Claude Code там")
            case .connect: String(localized: "Сессии в панели")
            }
        }
    }

    enum State: Equatable {
        case waiting
        case running(String)
        case ok(String)
        /// Fine to go on: something to know, not to fix.
        case notice(String)
        /// The person's step, with the wizard's button for it.
        case action(String)
        case failed(String)
    }

    /// What the failed or waiting step offers beside the text.
    enum Help: Equatable {
        case none
        /// «Удалённый вход» is off, or the computer is not there: how to turn it on, on a Mac and on Linux.
        case remoteLogin
        case python
        case hostKey(String)
        /// A computer this Mac has not met: its key, to compare with the one on that computer before the password.
        case fingerprint(SSHHostKey)
        /// Claude Code's command is there but doesn't run: install it again.
        case reinstallClaude
    }

    var phase: Phase = .choose
    /// A name or an address; `user@host` also works.
    var address = ""
    /// The account on the other computer; empty — ssh's own (`~/.ssh/config`, or this Mac's user name).
    var user = NSUserName()
    var name = ""

    private(set) var states: [Row: State] = [:]
    private(set) var help: Help = .none
    /// The login row's button: open Terminal for the one login with a password.
    private(set) var offersLogin = false
    /// The key of a computer met for the first time, shown for comparing; the login keeps it and takes no other.
    private(set) var hostKey: SSHHostKey?
    private(set) var waitingForTerminal = false
    private(set) var isConnected = false
    private(set) var isChecking = false

    let discovery = SSHDiscovery()
    let configHosts = SSHConfigHosts.read()

    private let settings: AppSettings
    private let remote: RemoteMachines
    /// Set up again: the computer the wizard was opened for.
    private let editing: RemoteMachine?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(settings: AppSettings, remote: RemoteMachines, editing: RemoteMachine? = nil) {
        self.settings = settings
        self.remote = remote
        self.editing = editing
        if let editing {
            let parts = editing.host.split(separator: "@", maxSplits: 1).map(String.init)
            address = parts.last ?? editing.host
            user = parts.count == 2 ? parts[0] : ""
            name = editing.name
        }
        if DemoMode.shownState == "remote-checks" { showSample() }
    }

    /// The demo copy's picture of the checks: a computer met for the first time, waiting for the login.
    private func showSample() {
        let key = SSHHostKey(line: "", kind: "ed25519", fingerprint: "SHA256:u1Yq0mXb7cJ4sT9eKfWn2RzLp8HdVaGo3iNxEyC5tQk")
        address = "MacBook-Air.local"
        name = "MacBook Air"
        phase = .checks
        states = [.reach: .ok(""), .login: .action("")]
        hostKey = key
        help = .fingerprint(key)
        offersLogin = true
    }

    /// What `ssh` is given.
    var target: String {
        let address = address.trimmingCharacters(in: .whitespaces)
        let user = user.trimmingCharacters(in: .whitespaces)
        return address.contains("@") || user.isEmpty ? address : "\(user)@\(address)"
    }

    var canCheck: Bool { RemoteMachine.isValidHost(target) }

    func pick(_ found: SSHDiscovery.Found) {
        address = found.host ?? found.name
        if name.isEmpty || discovery.found.contains(where: { $0.name == name }) { name = found.name }
        if user.isEmpty { user = NSUserName() }
    }

    /// A host from `~/.ssh/config` brings its own user.
    func pick(configHost host: String) {
        address = host
        user = ""
        if name.isEmpty || configHosts.contains(name) { name = host }
    }

    /// The demo copy looks for nothing in the network.
    func appear() { if !DemoMode.isActive { discovery.start() } }

    func disappear() {
        discovery.stop()
        task?.cancel()
    }

    func back() {
        task?.cancel()
        phase = .choose
        if !DemoMode.isActive { discovery.start() }
    }

    func check() {
        guard canCheck else { return }
        phase = .checks
        discovery.stop()
        task?.cancel()
        task = Task { await runChecks() }
    }

    func openTerminal() {
        task?.cancel()
        task = Task { await loginInTerminal() }
    }

    func state(_ row: Row) -> State { states[row] ?? .waiting }

    // MARK: - Checks

    private func reset() {
        hostKey = nil
        states = [:]
        help = .none
        offersLogin = false
        waitingForTerminal = false
        isConnected = false
    }

    private func runChecks() async {
        reset()
        isChecking = true
        defer { isChecking = false }
        let host = target
        states[.reach] = .running(String(localized: "подключаюсь…"))

        // AI Hub Bar's own key first: a computer set up by the wizard before answers through its gate.
        if AppSSHKey.exists {
            let result = await ssh(SSHCommand.arguments(host: host, remote: SSHCommand.helper("check"), identity: AppSSHKey.privateKey.path))
            guard !Task.isCancelled else { return }
            let probe = SSHProbe.classify(exitCode: result.exitCode, stderr: result.stderr)
            if [.refused, .unknownName, .unreachable].contains(probe) {
                _ = reached(probe)
                return
            }
            if probe == .hostKeyChanged {
                _ = reached(probe)
                return hostKeyChanged(host)
            }
            if SSHCommand.isMissingHelper(stderr: result.stderr) {
                // The key is let in, but the helper it runs is gone (removed by hand): the login puts it back.
                _ = reached(.loggedIn)
                return needsLogin(String(localized: "Помощник AI Hub Bar на том компьютере удалён. Войдите один раз с паролем — он установится снова."))
            }
            if probe == .loggedIn {
                _ = reached(probe)
                let reply = RemoteReply.parse(result.stdout)
                if reply?.format == RemoteScript.format {
                    states[.login] = .ok(String(localized: "по ключу AI Hub Bar"))
                    states[.install] = .ok(String(localized: "уже установлено"))
                    claude(reply)
                    await connect(host, usesAppKey: true)
                } else {
                    needsLogin(String(localized: "Там стоит прежняя версия помощника AI Hub Bar. Войдите один раз с паролем — она обновится."))
                }
                return
            }
        }

        // The person's own keys, `~/.ssh/config` and the agent, as plain `ssh` would use them.
        let result = await ssh(SSHCommand.arguments(host: host, remote: "true"))
        guard !Task.isCancelled else { return }
        let probe = SSHProbe.classify(exitCode: result.exitCode, stderr: result.stderr)
        guard reached(probe) else { return }
        switch probe {
        case .loggedIn:
            states[.login] = .ok(String(localized: "по вашему ключу"))
            await install(host)
        case .hostKeyChanged:
            hostKeyChanged(host)
        default:
            states[.login] = .running(String(localized: "читаю ключ компьютера…"))
            let key = await SSHHostKey.read(host: host)
            guard !Task.isCancelled else { return }
            needsLogin(String(localized: "Нужно один раз войти с паролем от учётной записи на том компьютере. AI Hub Bar откроет Терминал — введите пароль там (при вводе он не виден). Пароль не попадает в AI Hub Bar; после входа там останется ключ AI Hub Bar, который может только показывать сессии и передавать ваши ответы."))
            if let key {
                hostKey = key
                help = .fingerprint(key)
            }
        }
    }

    /// The reach row from a probe; false when the wizard stops here.
    private func reached(_ probe: SSHProbe) -> Bool {
        if probe.reachedSSH {
            states[.reach] = .ok(String(localized: "«Удалённый вход» включён"))
            return true
        }
        switch probe {
        case .refused:
            states[.reach] = .failed(String(localized: "Компьютер в сети, но «Удалённый вход» на нём выключен."))
            help = .remoteLogin
        case .unknownName:
            states[.reach] = .failed(String(localized: "Такого имени в сети нет. Проверьте адрес: у Mac он обычно вида «имя.local», его видно на том Mac в «Общий доступ» → «Удалённый вход»."))
            help = .remoteLogin
        case .unreachable:
            states[.reach] = .failed(String(localized: "Компьютер не отвечает: проверьте, что он включён, не спит и в той же сети. Если macOS спрашивала, можно ли AI Hub Bar искать устройства в локальной сети, — разрешите: Системные настройки → Конфиденциальность и безопасность → Локальная сеть."))
            help = .remoteLogin
        case let .other(reason):
            states[.reach] = .failed(reason)
        default:
            break
        }
        return false
    }

    private func hostKeyChanged(_ host: String) {
        states[.login] = .failed(String(localized: "Ключ того компьютера не тот, что этот Mac видел раньше. Если его переустанавливали или сменили адрес, уберите старую запись командой ниже и проверьте снова. Если нет — не продолжайте: кто-то может подменять компьютер."))
        let bare = host.split(separator: "@").last.map(String.init) ?? host
        help = .hostKey("ssh-keygen -R \(bare)")
    }

    private func needsLogin(_ text: String) {
        states[.login] = .action(text)
        offersLogin = true
    }

    private func install(_ host: String) async {
        states[.install] = .running(String(localized: "устанавливаю…"))
        let result = await ssh(SSHCommand.arguments(host: host, remote: "python3 -"), input: RemoteScript.bootstrap(), timeout: 60)
        guard !Task.isCancelled else { return }
        guard installed(code: result.exitCode, stdout: result.stdout, stderr: result.stderr) else { return }
        await connect(host, usesAppKey: false)
    }

    /// The install and Claude rows from the bootstrap's output; false when it failed.
    private func installed(code: Int32, stdout: String, stderr: String) -> Bool {
        let setup = RemoteMachines.setupResult(exitCode: code, stdout: stdout, stderr: stderr)
        if setup.isError {
            states[.install] = .failed(setup.text)
            if SSHCommand.lacksPython(stderr: stderr) { help = .python }
            return false
        }
        states[.install] = .ok(setup.text)
        claude(RemoteReply.parse(stdout))
        return true
    }

    private func claude(_ reply: RemoteReply?) {
        // A runnable command anywhere wins: the helper reports a broken one only when it found none that runs.
        if let broken = reply?.claudeBroken, !broken.isEmpty {
            states[.claude] = .action(String(localized: "Установлен не полностью: \(broken) есть, но не запускается. Установите Claude Code там заново и проверьте снова."))
            help = .reinstallClaude
            return
        }
        switch reply?.claude {
        case true?: states[.claude] = .ok(String(localized: "найден"))
        case false?: states[.claude] = .notice(String(localized: "Не найден. Сессии появятся, когда Claude Code будет установлен и запущен там."))
        case nil: states[.claude] = .notice(String(localized: "Не удалось узнать: сессии появятся, когда Claude Code там запустят."))
        }
    }

    // MARK: - The login in Terminal

    private func loginInTerminal() async {
        let host = target
        help = .none
        offersLogin = false
        states[.login] = .running(String(localized: "открываю Терминал…"))
        for row in [Row.install, .claude, .connect] { states[row] = nil }
        let login = TerminalLogin()
        let compared = hostKey
        hostKey = nil
        do {
            let key = try await AppSSHKey.ensure(computerName: SSHDiscovery.computerName())
            try compared?.remember()
            if let compared { ActionJournal.record(.hostKeyTrusted, computer: host, detail: compared.fingerprint) }
            try login.prepare(
                host: host, bootstrapText: RemoteScript.bootstrap(key: key),
                intro: compared == nil
                    ? String(localized: "AI Hub Bar: вход на \(host). Если ssh покажет отпечаток ключа и спросит, продолжать ли, — сравните его с тем, что печатает на том компьютере команда ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub, и только при совпадении ответьте yes. Затем введите пароль от этой учётной записи (при вводе он не виден).")
                    : String(localized: "AI Hub Bar: вход на \(host). Введите пароль от этой учётной записи (при вводе он не виден)."),
                done: String(localized: "Готово. Это окно можно закрыть и вернуться в AI Hub Bar."),
                failed: String(localized: "Не получилось — подробности в AI Hub Bar. Это окно можно закрыть."),
                strict: compared != nil
            )
            try await TerminalLauncher.run("/bin/sh \(ShellQuote.quote(login.script.path))")
        } catch {
            needsLogin(error.localizedDescription)
            return
        }
        waitingForTerminal = true
        states[.login] = .running(String(localized: "ждём вход в окне Терминала…"))
        defer { waitingForTerminal = false }
        // Up to fifteen minutes: the person may first walk to the other computer to turn something on.
        var outcome: (code: Int32, stdout: String, stderr: String)?
        for _ in 0..<900 {
            if let done = login.finished() {
                outcome = done
                break
            }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }
        guard let outcome else {
            needsLogin(String(localized: "Терминал так и не ответил. Откройте его снова."))
            return
        }
        login.clean()
        if outcome.code == 0 {
            states[.login] = .ok(String(localized: "по ключу AI Hub Bar"))
            guard installed(code: outcome.code, stdout: outcome.stdout, stderr: outcome.stderr) else { return }
            await connect(host, usesAppKey: true)
            return
        }
        if SSHCommand.lacksPython(stderr: outcome.stderr) {
            states[.login] = .ok(String(localized: "пароль подошёл"))
            states[.install] = .failed(String(localized: "На том компьютере нет python3: без него AI Hub Bar там не работает."))
            help = .python
            return
        }
        let probe = SSHProbe.classify(exitCode: outcome.code, stderr: outcome.stderr)
        switch probe {
        case .needsLogin:
            needsLogin(String(localized: "Пароль не подошёл или вход отменён. Нужен пароль от учётной записи на том компьютере — попробуйте ещё раз."))
        case .hostKeyChanged:
            hostKeyChanged(host)
        case .refused, .unknownName, .unreachable:
            states[.login] = nil
            _ = reached(probe)
        case let .other(reason):
            needsLogin(reason)
        case .loggedIn:
            break
        }
    }

    // MARK: - Connect

    private func connect(_ host: String, usesAppKey: Bool) async {
        states[.connect] = .running(String(localized: "подключаюсь…"))
        let title = name.trimmingCharacters(in: .whitespaces)
        var machine = editing.flatMap { edited in settings.remoteMachines.first { $0.id == edited.id } }
            ?? settings.remoteMachines.first { $0.host == host }
            ?? RemoteMachine(name: title, host: host)
        machine.host = host
        machine.usesAppKey = usesAppKey
        machine.isOn = true
        if !title.isEmpty { machine.name = title }
        if let index = settings.remoteMachines.firstIndex(where: { $0.id == machine.id }) {
            settings.remoteMachines[index] = machine
        } else {
            settings.remoteMachines.append(machine)
        }
        remote.reconnect(machine)
        // The helper's first line comes within a second or two; a link that fails says why.
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            switch remote.links[machine.id] {
            case .connected?:
                states[.connect] = .ok(String(localized: "подключено — сессии того компьютера уже в панели"))
                isConnected = true
                return
            case let .offline(reason)?:
                states[.connect] = .failed(reason)
                return
            case .needsSetup?:
                states[.connect] = .failed(String(localized: "Помощник AI Hub Bar там не найден. Проверьте снова."))
                return
            default:
                continue
            }
        }
        states[.connect] = .failed(String(localized: "Нет ответа за 30 секунд. Включён ли модуль «Сессии агентов»?"))
    }

    // MARK: - ssh

    private struct Output {
        var exitCode: Int32
        var stdout: String
        var stderr: String
    }

    private func ssh(_ arguments: [String], input: String? = nil, timeout: Int = 20) async -> Output {
        do {
            let result = try await ProcessRunner.run(SSHCommand.executable, arguments, input: input.map { Data($0.utf8) }, timeout: .seconds(timeout))
            return Output(exitCode: result.exitCode, stdout: result.stdoutText, stderr: result.stderrText)
        } catch {
            return Output(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
    }
}
