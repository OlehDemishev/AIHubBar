import Foundation
import Security

/// AI Hub Bar's own SSH key, for a computer the person has no key for. Made once, kept in the app's folder (never
/// in `~/.ssh`), and put on another computer only by the one login with a password in Terminal (`RemoteSetup`).
/// There it is let in for the helper's `gate` only (`restrict`, a forced command): no terminal, no tunnels, no
/// other command, and it cannot replace the helper.
/// The key file is encrypted with a random passphrase kept in the login Keychain (Oleh, 2026-12-02): a copy of the
/// file taken off this Mac opens nothing. `ssh` gets the passphrase through `askpass`, a script that answers the
/// one question about this key and no other; a key made before that is given a passphrase by `protect()`.
enum AppSSHKey {
    static let askpass = directory.appending(path: "askpass.sh")
    /// The passphrase's account in AI Hub Bar's Keychain service (`APIKeyStore`).
    static let keychainAccount = "ssh-key"

    /// For every `ssh` the app starts. With `BatchMode` (the person's own keys) ssh never calls it.
    static var askpassEnvironment: [String: String] { ["SSH_ASKPASS": askpass.path, "SSH_ASKPASS_REQUIRE": "force"] }

    /// Answers ssh's and ssh-keygen's questions about this key's passphrase from the Keychain; anything else — a
    /// password, another key, a host key — gets no answer, so the passphrase can't be sent to another computer.
    /// The questions are OpenSSH's own words (10.5 on macOS 27; the form without a file name is the older one). ssh
    /// shortens a long key path in its question, so the path is not matched: the app's ssh is given this key alone.
    static func askpassScript(service: String = APIKeyStore.service, account: String = keychainAccount) -> String {
        let q = SSHCommand.quote
        return """
        #!/bin/sh
        # AI Hub Bar: the passphrase of its own SSH key, from the login Keychain. Written by the app; edits are lost.
        case "$1" in
          "Enter passphrase for key '"*|"Enter passphrase for \\""*"(empty for no passphrase)"*|"Enter passphrase (empty for no passphrase)"*|"Enter new passphrase (empty for no passphrase)"*|"Enter same passphrase again"*)
            exec /usr/bin/security find-generic-password -s \(q(service)) -a \(q(account)) -w ;;
        esac
        exit 1

        """
    }

    static func writeAskpass(to url: URL = askpass, text: String = askpassScript()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if (try? String(contentsOf: url, encoding: .utf8)) != text { try Data(text.utf8).write(to: url, options: .atomic) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// 32 random bytes in the characters the Keychain store takes.
    static func newPassphrase() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    /// Whether the key file opens with no passphrase (made before 2026-12-02).
    static func isOpen(_ key: URL = privateKey) async -> Bool {
        let result = try? await ProcessRunner.run("/usr/bin/ssh-keygen", ["-y", "-P", "", "-f", key.path], timeout: .seconds(20))
        return result?.exitCode == 0
    }

    /// Runs ssh-keygen with the questions about the passphrase answered by `askpass`.
    static func keygen(_ arguments: [String], askpass: URL) async throws -> ProcessResult {
        try await ProcessRunner.run("/usr/bin/ssh-keygen", arguments, input: Data(),
                                    environment: ["SSH_ASKPASS": askpass.path, "SSH_ASKPASS_REQUIRE": "force"], timeout: .seconds(30))
    }

    /// Gives an open key a passphrase; the public half, and so the other computers, stay as they are.
    static func encrypt(_ key: URL, askpass: URL) async throws {
        let result = try await keygen(["-p", "-q", "-P", "", "-f", key.path], askpass: askpass)
        guard result.exitCode == 0, !(await isOpen(key)) else {
            throw SetupError(text: SSHCommand.reason(stderr: result.stderrText, exitCode: result.exitCode))
        }
    }

    /// Once per launch: a key from before gets its passphrase, and the script ssh asks is in place.
    static func protect() async {
        guard exists, !DemoMode.isActive, !TestHost.isActive else { return }
        do {
            try writeAskpass()
            guard await isOpen() else { return }
            try await APIKeyStore.save(newPassphrase(), account: keychainAccount, label: "SSH")
            try await encrypt(privateKey, askpass: askpass)
            AppLog.info("SSH key: passphrase set, kept in the Keychain")
        } catch {
            AppLog.error("SSH key: no passphrase set — \(error.localizedDescription)")
        }
    }

    static let directory = SessionFiles.supportDirectory.appending(path: "ssh", directoryHint: .isDirectory)
    static let privateKey = directory.appending(path: "id_ed25519")
    static let publicKey = directory.appending(path: "id_ed25519.pub")

    static var exists: Bool {
        FileManager.default.fileExists(atPath: privateKey.path) && FileManager.default.fileExists(atPath: publicKey.path)
    }

    /// The public key line as the helper takes it: `ssh-ed25519 <key> aihubbar-key:<name>`.
    static func publicLine(at url: URL = publicKey) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidPublicLine(line) ? line : nil
    }

    /// Which Mac's key it is, as the helper finds its line in `authorized_keys`.
    static func token(at url: URL = publicKey) -> String? {
        publicLine(at: url).flatMap { $0.split(separator: " ").last.map(String.init) }
    }

    static func isValidPublicLine(_ line: String) -> Bool {
        line.wholeMatch(of: /ssh-ed25519 [A-Za-z0-9+\/]+={0,3} aihubbar-key:[A-Za-z0-9._-]{1,80}/) != nil
    }

    /// `aihubbar-key:<this Mac's name>-<random>`: the name helps the person read `authorized_keys` there; the random
    /// part keeps two Macs of the same name apart.
    static func comment(computerName: String, random: String = String(UUID().uuidString.prefix(6)).lowercased()) -> String {
        let name = computerName.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "-" }
            .joined().split(separator: "-").joined(separator: "-")
        return "aihubbar-key:\(name.isEmpty ? "mac" : String(name.prefix(40)))-\(random)"
    }

    /// The public key line, making the key first if there is none — or if its passphrase is gone from the Keychain
    /// (the file can't be opened then; the login that follows puts the new key on that computer).
    static func ensure(computerName: String) async throws -> String {
        if let line = publicLine() {
            if await isOpen() { await protect() }
            if await APIKeyStore.exists(account: keychainAccount) {
                try writeAskpass()
                return line
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.removeItem(at: privateKey)
        try? FileManager.default.removeItem(at: publicKey)
        try await APIKeyStore.save(newPassphrase(), account: keychainAccount, label: "SSH")
        try writeAskpass()
        let result = try await keygen(["-q", "-t", "ed25519", "-C", comment(computerName: computerName), "-f", privateKey.path], askpass: askpass)
        guard result.exitCode == 0, !(await isOpen()), let line = publicLine() else {
            throw SetupError(text: SSHCommand.reason(stderr: result.stderrText, exitCode: result.exitCode))
        }
        return line
    }

    struct SetupError: LocalizedError {
        var text: String
        var errorDescription: String? { text }
    }
}

/// Hosts named in `~/.ssh/config`, offered in the wizard beside the computers found in the network.
enum SSHConfigHosts {
    static func read(from url: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/config")) -> [String] {
        (try? String(contentsOf: url, encoding: .utf8)).map(parse) ?? []
    }

    /// Plain names of `Host` lines; patterns (`*`, `?`, `!`) are not computers.
    static func parse(_ text: String) -> [String] {
        var hosts: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard words.first?.lowercased() == "host" else { continue }
            for name in words.dropFirst() where !name.contains(where: { "*?!".contains($0) }) && RemoteMachine.isValidHost(name) {
                if !hosts.contains(name) { hosts.append(name) }
            }
        }
        return hosts
    }
}

/// What one `ssh` attempt says about a computer, in the order the wizard checks: is it there, does it let us in.
enum SSHProbe: Equatable {
    case loggedIn
    /// The computer answers but nothing listens for SSH: «Удалённый вход» is off.
    case refused
    case unknownName
    /// Asleep, off, another network.
    case unreachable
    /// It answers but wants a password, or its host key is not known yet: the login in Terminal settles both.
    case needsLogin
    /// Its host key is not the one this Mac saw before.
    case hostKeyChanged
    case other(String)

    static func classify(exitCode: Int32, stderr: String) -> SSHProbe {
        if exitCode == 0 { return .loggedIn }
        let text = stderr
        if text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || text.contains("POSSIBLE DNS SPOOFING") { return .hostKeyChanged }
        if text.contains("Connection refused") { return .refused }
        if text.contains("Could not resolve hostname") || text.contains("nodename nor servname") { return .unknownName }
        if ["timed out", "No route to host", "Network is unreachable", "Host is down"].contains(where: text.contains) { return .unreachable }
        if text.contains("Permission denied") || text.contains("Too many authentication failures")
            || text.contains("Host key verification failed") { return .needsLogin }
        return .other(SSHCommand.reason(stderr: stderr, exitCode: exitCode))
    }

    /// The probe reached sshd: the computer is there and «Удалённый вход» is on.
    var reachedSSH: Bool {
        switch self {
        case .loggedIn, .needsLogin, .hostKeyChanged: true
        case .refused, .unknownName, .unreachable, .other: false
        }
    }
}

/// What the helper's `check` and the bootstrap print, the parts the wizard needs.
struct RemoteReply: Decodable, Equatable {
    var format: Int?
    var system: String?
    var claude: Bool?
    /// Claude Code's command is there but can't run (a broken install); its path.
    var claudeBroken: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case format, system, claude, error
        case claudeBroken = "claude_broken"
    }

    static func parse(_ stdout: String) -> RemoteReply? {
        let line = stdout.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return try? JSONDecoder().decode(RemoteReply.self, from: Data(line.utf8))
    }
}

/// The one login with a password, typed by the person in Terminal: `ssh` there sends the bootstrap with AI Hub Bar's
/// key in it, and its output lands in files the wizard waits for. The password stays between Terminal and `ssh`.
struct TerminalLogin {
    let folder: URL
    var bootstrap: URL { folder.appending(path: "bootstrap.py") }
    var script: URL { folder.appending(path: "login.sh") }
    var output: URL { folder.appending(path: "out.json") }
    var errors: URL { folder.appending(path: "err.txt") }
    /// Written last, by `mv`: once it is there, the other two are whole.
    var exitCode: URL { folder.appending(path: "out.code") }

    static let base = SessionFiles.supportDirectory.appending(path: "remote-setup", directoryHint: .isDirectory)

    init(folder: URL = Self.base) { self.folder = folder }

    /// The script Terminal runs with `/bin/sh`, whatever the person's own shell. ssh asks its questions (the host
    /// key, the password) on the terminal itself, not on stderr, so its errors can go to a file for the wizard.
    func scriptText(host: String, intro: String, done: String, failed: String, ssh: String = SSHCommand.executable) -> String {
        let q = ShellQuote.quote
        return """
        #!/bin/sh
        printf '\\n%s\\n\\n' \(q(intro))
        \(q(ssh)) -o ConnectTimeout=15 -o ServerAliveInterval=15 -- \(q(host)) 'python3 -' < \(q(bootstrap.path)) > \(q(output.path)) 2> \(q(errors.path))
        code=$?
        echo "$code" > \(q(exitCode.path + ".tmp")) && mv \(q(exitCode.path + ".tmp")) \(q(exitCode.path))
        if [ "$code" -eq 0 ]; then printf '\\n%s\\n' \(q(done)); else cat \(q(errors.path)); printf '\\n%s\\n' \(q(failed)); fi

        """
    }

    func prepare(host: String, bootstrapText: String, intro: String, done: String, failed: String, ssh: String = SSHCommand.executable) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for url in [output, errors, exitCode] { try? fm.removeItem(at: url) }
        try Data(bootstrapText.utf8).write(to: bootstrap, options: .atomic)
        try Data(scriptText(host: host, intro: intro, done: done, failed: failed, ssh: ssh).utf8).write(to: script, options: .atomic)
    }

    /// The exit code once Terminal's `ssh` has finished; nil while it runs (or the window was closed).
    func finished() -> (code: Int32, stdout: String, stderr: String)? {
        guard let text = try? String(contentsOf: exitCode, encoding: .utf8),
              let code = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let stdout = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
        return (code, stdout, stderr)
    }

    func clean() {
        try? FileManager.default.removeItem(at: folder)
    }
}
