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
            guard await isOpen() else {
                // A passphrase kept before 1.0 under «ClaudePult API key» moves to the item `askpass` reads.
                _ = await APIKeyStore.read(account: keychainAccount)
                return
            }
            try await APIKeyStore.save(newPassphrase(), account: keychainAccount, label: "SSH")
            try await encrypt(privateKey, askpass: askpass)
            AppLog.action("SSH key: passphrase set, kept in the Keychain", says: String(localized: "Ключ SSH защищён паролем, пароль — в Связке ключей"))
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

/// Another computer's host key, read before the first login so the person can compare it with the one on that
/// computer. Answering «yes» to ssh's own question trusts whoever answered at that address — on a shared network that
/// can be another device under the same name, and the password typed next goes to it.
struct SSHHostKey: Equatable, Sendable {
    /// The line for `known_hosts`: `<name> <type> <key>`.
    var line: String
    /// `ed25519`, `ecdsa` or `rsa`: the file's name on that computer.
    var kind: String
    /// `SHA256:…`, as `ssh-keygen -l` prints it there.
    var fingerprint: String

    /// What prints the same fingerprint on that computer, a Mac or Linux.
    var checkCommand: String { "ssh-keygen -lf /etc/ssh/ssh_host_\(kind)_key.pub" }

    static let keyscan = "/usr/bin/ssh-keyscan"
    static let keygen = "/usr/bin/ssh-keygen"
    static let knownHosts = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/known_hosts")

    /// Where ssh would really go for a host and under which name it keeps its key: from `ssh -G <host>`.
    struct Target: Equatable, Sendable {
        var hostname: String
        var port: Int
        /// The name in `known_hosts`: `HostKeyAlias`, else the host name, with the port when it is not 22.
        var knownName: String

        static func parse(_ config: String) -> Target? {
            var values: [String: String] = [:]
            for line in config.split(whereSeparator: \.isNewline) {
                let words = line.split(separator: " ", maxSplits: 1).map(String.init)
                if words.count == 2, values[words[0]] == nil { values[words[0]] = words[1] }
            }
            guard let hostname = values["hostname"], RemoteMachine.isValidHost(hostname) else { return nil }
            let port = values["port"].flatMap(Int.init) ?? 22
            guard (1...65535).contains(port) else { return nil }
            let alias = values["hostkeyalias"].flatMap { RemoteMachine.isValidHost($0) ? $0 : nil }
            let name = alias ?? hostname
            return Target(hostname: hostname, port: port, knownName: port == 22 || alias != nil ? name : "[\(name)]:\(port)")
        }
    }

    /// The key to show from `ssh-keyscan`'s lines: the kind ssh itself prefers first. The name is the one ssh will
    /// look the key up by, not the one the scan printed.
    static func pick(scan: String, knownName: String) -> (line: String, kind: String)? {
        let kinds = [("ssh-ed25519", "ed25519"), ("ecdsa-sha2-nistp256", "ecdsa"), ("ecdsa-sha2-nistp384", "ecdsa"),
                     ("ecdsa-sha2-nistp521", "ecdsa"), ("ssh-rsa", "rsa")]
        let lines = scan.split(whereSeparator: \.isNewline).map { $0.split(separator: " ").map(String.init) }
            .filter { $0.count == 3 && !$0[0].hasPrefix("#") && $0[2].wholeMatch(of: /[A-Za-z0-9+\/]+={0,3}/) != nil }
        for (type, kind) in kinds {
            if let words = lines.first(where: { $0[1] == type }) { return ("\(knownName) \(type) \(words[2])", kind) }
        }
        return nil
    }

    /// `SHA256:…` from `ssh-keygen -lf`'s line (`256 SHA256:… name (ED25519)`).
    static func fingerprint(fromKeygen output: String) -> String? {
        output.split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init)
            .first { $0.wholeMatch(of: /SHA256:[A-Za-z0-9+\/]{43}/) != nil }
    }

    /// Whether this Mac already keeps a key for that name: then ssh checks it by itself.
    static func isKnown(_ target: Target) async -> Bool {
        let result = try? await ProcessRunner.run(keygen, ["-F", target.knownName], timeout: .seconds(10))
        return result?.exitCode == 0 && !(result?.stdoutText.isEmpty ?? true)
    }

    /// The key that computer answers with now. Nil when it can't be read: the wizard then goes on as ssh asks.
    static func read(host: String) async -> SSHHostKey? {
        guard !DemoMode.isActive,
              let config = try? await ProcessRunner.run("/usr/bin/ssh", ["-G", "--", host], timeout: .seconds(10)), config.exitCode == 0,
              let target = Target.parse(config.stdoutText), !(await isKnown(target)),
              let scan = try? await ProcessRunner.run(keyscan, ["-T", "8", "-p", String(target.port), "--", target.hostname], timeout: .seconds(15)),
              let picked = pick(scan: scan.stdoutText, knownName: target.knownName),
              let listed = try? await ProcessRunner.run(keygen, ["-l", "-f", "-"], input: Data((picked.line + "\n").utf8), timeout: .seconds(10)),
              let fingerprint = fingerprint(fromKeygen: listed.stdoutText) else { return nil }
        return SSHHostKey(line: picked.line, kind: picked.kind, fingerprint: fingerprint)
    }

    /// Keeps the key the person compared, as ssh's own «yes» would — but this key and no other.
    func remember(in file: URL = SSHHostKey.knownHosts) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !text.split(whereSeparator: \.isNewline).contains(where: { $0 == line }) else { return }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += line + "\n"
        try Data(text.utf8).write(to: file, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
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
    /// `strict`: the host key was compared and kept by the wizard — ssh must not ask about another one, only refuse it.
    func scriptText(host: String, intro: String, done: String, failed: String, strict: Bool = false, ssh: String = SSHCommand.executable) -> String {
        let q = ShellQuote.quote
        let checking = strict ? " -o StrictHostKeyChecking=yes" : ""
        return """
        #!/bin/sh
        printf '\\n%s\\n\\n' \(q(intro))
        \(q(ssh)) -o ConnectTimeout=15 -o ServerAliveInterval=15\(checking) -- \(q(host)) 'python3 -' < \(q(bootstrap.path)) > \(q(output.path)) 2> \(q(errors.path))
        code=$?
        echo "$code" > \(q(exitCode.path + ".tmp")) && mv \(q(exitCode.path + ".tmp")) \(q(exitCode.path))
        if [ "$code" -eq 0 ]; then printf '\\n%s\\n' \(q(done)); else cat \(q(errors.path)); printf '\\n%s\\n' \(q(failed)); fi

        """
    }

    func prepare(host: String, bootstrapText: String, intro: String, done: String, failed: String, strict: Bool = false,
                 ssh: String = SSHCommand.executable) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for url in [output, errors, exitCode] { try? fm.removeItem(at: url) }
        try Data(bootstrapText.utf8).write(to: bootstrap, options: .atomic)
        try Data(scriptText(host: host, intro: intro, done: done, failed: failed, strict: strict, ssh: ssh).utf8).write(to: script, options: .atomic)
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
