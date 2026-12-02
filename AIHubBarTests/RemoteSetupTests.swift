import Foundation
import Testing
@testable import AIHubBar

struct RemoteSetupTests {
    @Test func sshsWordsBecomeTheWizardsSteps() {
        #expect(SSHProbe.classify(exitCode: 0, stderr: "") == .loggedIn)
        #expect(SSHProbe.classify(exitCode: 255, stderr: "ssh: connect to host air.local port 22: Connection refused") == .refused)
        #expect(SSHProbe.classify(exitCode: 255, stderr: "ssh: Could not resolve hostname nope.local: nodename nor servname provided, or not known") == .unknownName)
        #expect(SSHProbe.classify(exitCode: 255, stderr: "ssh: connect to host 10.0.0.9 port 22: Operation timed out") == .unreachable)
        #expect(SSHProbe.classify(exitCode: 255, stderr: "ssh: connect to host 10.0.0.9 port 22: No route to host") == .unreachable)
        #expect(SSHProbe.classify(exitCode: 255, stderr: "oleh@air.local: Permission denied (publickey,password,keyboard-interactive).") == .needsLogin)
        // Not seen before: the login in Terminal shows the key and asks.
        #expect(SSHProbe.classify(exitCode: 255, stderr: "Host key verification failed.") == .needsLogin)
        let changed = "@@@@@@@@\n@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\n@@@@@@@@\nHost key verification failed."
        #expect(SSHProbe.classify(exitCode: 255, stderr: changed) == .hostKeyChanged)
        #expect(SSHProbe.classify(exitCode: 1, stderr: "something else") == .other("something else"))
        #expect(SSHProbe.loggedIn.reachedSSH && SSHProbe.needsLogin.reachedSSH)
        #expect(!SSHProbe.refused.reachedSSH && !SSHProbe.unreachable.reachedSSH)
    }

    // MARK: The key's passphrase (Oleh, 2026-12-02)

    /// A stand-in for the Keychain script: the same questions, a fixed answer.
    private func fakeAskpass(in dir: URL, passphrase: String) throws -> URL {
        let url = dir.appending(path: "askpass.sh")
        let text = AppSSHKey.askpassScript(service: "s", account: "a")
            .replacingOccurrences(of: "exec /usr/bin/security find-generic-password -s 's' -a 'a' -w", with: "echo \(passphrase); exit 0")
        #expect(text.contains("echo \(passphrase); exit 0"))
        try AppSSHKey.writeAskpass(to: url, text: text)
        return url
    }

    @Test func theScriptAnswersOnlyAboutAKeysPassphrase() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "askpass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = try fakeAskpass(in: dir, passphrase: "secret-123")
        func answer(_ question: String) async throws -> ProcessResult {
            try await ProcessRunner.run(script.path, [question], timeout: .seconds(10))
        }
        for question in ["Enter passphrase for key '/Users/me/Library/Application Support/ClaudePult/ssh/id_ed25519': ",
                         "Enter passphrase for \"/Users/me/x/id_ed25519\" (empty for no passphrase): ",
                         "Enter new passphrase (empty for no passphrase): ", "Enter same passphrase again: "] {
            #expect(try await answer(question).stdoutText == "secret-123\n", "\(question)")
        }
        // What another computer or ssh itself may ask: the passphrase must not go there.
        for question in ["oleh@air.local's password: ", "(oleh@air.local) Password: ", "Enter your passphrase to continue: ",
                         "Are you sure you want to continue connecting (yes/no/[fingerprint])? ", "Verification code: ", ""] {
            let result = try await answer(question)
            #expect(result.exitCode == 1 && result.stdoutText.isEmpty, "\(question)")
        }
        let mode = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(AppSSHKey.askpassScript().contains("find-generic-password -s 'ClaudePult API key' -a 'ssh-key' -w"))
    }

    @Test func anOpenKeyGetsAPassphraseAndStaysTheSameKey() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "keypass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let passphrase = AppSSHKey.newPassphrase()
        let script = try fakeAskpass(in: dir, passphrase: passphrase)
        let key = dir.appending(path: "id_ed25519")
        let made = try await ProcessRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "aihubbar-key:x", "-f", key.path], timeout: .seconds(20))
        #expect(made.exitCode == 0)
        #expect(await AppSSHKey.isOpen(key))
        let before = try String(contentsOf: dir.appending(path: "id_ed25519.pub"), encoding: .utf8)

        try await AppSSHKey.encrypt(key, askpass: script)
        #expect(!(await AppSSHKey.isOpen(key)), "a copy of the file opens nothing without the Keychain")
        #expect(try String(contentsOf: dir.appending(path: "id_ed25519.pub"), encoding: .utf8) == before, "other computers need no new key")
        let opened = try await ProcessRunner.run("/usr/bin/ssh-keygen", ["-y", "-P", passphrase, "-f", key.path], timeout: .seconds(20))
        #expect(opened.exitCode == 0 && before.hasPrefix(opened.stdoutText.split(separator: " ").prefix(2).joined(separator: " ")))

        // A new key is made with a passphrase from the start.
        let fresh = dir.appending(path: "fresh")
        let result = try await AppSSHKey.keygen(["-q", "-t", "ed25519", "-C", "aihubbar-key:y", "-f", fresh.path], askpass: script)
        #expect(result.exitCode == 0)
        #expect(!(await AppSSHKey.isOpen(fresh)))
        #expect(APIKeyStore.isValid(AppSSHKey.newPassphrase()) && AppSSHKey.newPassphrase() != AppSSHKey.newPassphrase())
    }

    @Test func noPythonInAnyOfItsForms() {
        #expect(SSHCommand.lacksPython(stderr: "bash: python3: command not found"))
        #expect(SSHCommand.lacksPython(stderr: "zsh:1: command not found: python3"))
        #expect(SSHCommand.lacksPython(stderr: "xcode-select: note: No developer tools were found, requesting install."))
        #expect(!SSHCommand.lacksPython(stderr: "Permission denied (publickey)."))
    }

    @Test func hostsFromSSHConfigWithoutPatterns() {
        let config = """
        Host *
          ServerAliveInterval 30
        Host air air-wifi
          HostName MacBook-Air.local
        Host=devbox
        Host !bad *.corp web?
        host server-1 -oProxyCommand
        """
        #expect(SSHConfigHosts.parse(config) == ["air", "air-wifi", "devbox", "server-1"])
    }

    @Test func theKeysNameSaysWhichMac() {
        #expect(AppSSHKey.comment(computerName: "Mac mini (Олег)", random: "ab12cd") == "aihubbar-key:Mac-mini-ab12cd")
        #expect(AppSSHKey.comment(computerName: "Олег", random: "x1") == "aihubbar-key:mac-x1")
        #expect(AppSSHKey.isValidPublicLine("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOdQ aihubbar-key:Mac-mini-ab12cd"))
        #expect(!AppSSHKey.isValidPublicLine("ssh-rsa AAAAB3 aihubbar-key:x"))
        #expect(!AppSSHKey.isValidPublicLine("ssh-ed25519 AAAA me@laptop"))
        #expect(!AppSSHKey.isValidPublicLine("ssh-ed25519 AAAA aihubbar-key:x\nssh-ed25519 BBBB evil"))
    }

    @Test func sshKeygensKeyIsOneTheHelperTakes() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aihubbar-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = dir.appending(path: "id_ed25519")
        let result = try await ProcessRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", AppSSHKey.comment(computerName: "Mac mini"), "-f", key.path], timeout: .seconds(20))
        #expect(result.exitCode == 0, "\(result.stderrText)")
        let line = try #require(AppSSHKey.publicLine(at: dir.appending(path: "id_ed25519.pub")))
        #expect(AppSSHKey.token(at: dir.appending(path: "id_ed25519.pub"))?.hasPrefix("aihubbar-key:Mac-mini-") == true)
        #expect(line.hasPrefix("ssh-ed25519 "))
    }

    @Test func aComputerSavedBeforeTheKeyStillLoads() throws {
        let old = #"[{"id": "m1", "name": "Air", "host": "oleh@air.local", "isOn": false}]"#
        let machines = try JSONDecoder().decode([RemoteMachine].self, from: Data(old.utf8))
        #expect(machines == [RemoteMachine(id: "m1", name: "Air", host: "oleh@air.local", isOn: false, usesAppKey: false)])
        let again = try JSONDecoder().decode([RemoteMachine].self, from: JSONEncoder().encode(machines))
        #expect(again == machines)
    }

    @Test func onlyAComputerSetUpWithTheAppsKeyUsesIt() {
        var machine = RemoteMachine(name: "", host: "air")
        #expect(!machine.sshArguments(remote: "x").contains("-i"))
        machine.usesAppKey = true
        let arguments = machine.sshArguments(remote: "x")
        #expect(arguments.contains(AppSSHKey.privateKey.path))
        #expect(arguments.contains("IdentitiesOnly=yes"))
        #expect(Array(arguments.suffix(3)) == ["--", "air", "x"])
    }

    @Test func theLoginInTerminalLeavesItsOutputForTheWizard() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aihubbar-login-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let login = TerminalLogin(folder: dir.appending(path: "remote setup"))
        // A stand-in for ssh: checks its host argument and answers like the bootstrap.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fake = dir.appending(path: "fake-ssh")
        try Data(#"""
        #!/bin/sh
        for a in "$@"; do last2="$last"; last="$a"; done
        [ "$last2" = "o'leh@air.local" ] || { echo "wrong host: $last2" >&2; exit 9; }
        cat > /dev/null
        echo '{"format": 2, "hook": "installed", "claude": true, "key": "added"}'
        echo 'Warning: Permanently added' >&2
        """#.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        try login.prepare(host: "o'leh@air.local", bootstrapText: "print(1)", intro: "Вход 'на' air", done: "Готово", failed: "Нет", ssh: fake.path)
        #expect(login.finished().map { $0.code } == nil)
        let run = try await ProcessRunner.run("/bin/sh", [login.script.path], timeout: .seconds(20))
        #expect(run.exitCode == 0, "\(run.stderrText)")
        #expect(run.stdoutText.contains("Вход 'на' air"))
        #expect(run.stdoutText.contains("Готово"))
        let done = try #require(login.finished())
        #expect(done.code == 0)
        #expect(RemoteReply.parse(done.stdout)?.claude == true)
        #expect(!RemoteMachines.setupResult(exitCode: done.code, stdout: done.stdout, stderr: done.stderr).isError)

        // A failed login: the wizard reads why, Terminal shows it too.
        try Data("#!/bin/sh\necho 'oleh@air.local: Permission denied (publickey,password).' >&2\nexit 255\n".utf8).write(to: fake)
        try login.prepare(host: "o'leh@air.local", bootstrapText: "print(1)", intro: "", done: "Готово", failed: "Нет", ssh: fake.path)
        let failed = try await ProcessRunner.run("/bin/sh", [login.script.path], timeout: .seconds(20))
        #expect(failed.stdoutText.contains("Permission denied"))
        let result = try #require(login.finished())
        #expect(result.code == 255)
        #expect(SSHProbe.classify(exitCode: result.code, stderr: result.stderr) == .needsLogin)
        login.clean()
        #expect(!FileManager.default.fileExists(atPath: login.folder.path))
    }

    @Test func aResolvedServiceIsAPlainHost() {
        #expect(SSHDiscovery.host(fromTarget: "MacBook-Air.local.") == "MacBook-Air.local")
        #expect(SSHDiscovery.host(fromTarget: "-oProxyCommand=x.") == nil)
        #expect(SSHDiscovery.host(fromTarget: "a@b.local.") == nil)
    }
}
