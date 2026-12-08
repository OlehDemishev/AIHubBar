//! The «Добавить компьютер» wizard's parts that don't need a window: the Mac's `SSHProbe`, `RemoteReply`, `SSHHostKey`
//! (#846), `AppSSHKey` (#696, #849) and `TerminalLogin`. AI Hub Bar never sees the other computer's password: the one
//! login with it is typed by the person in a terminal, where `ssh` sends the bootstrap with AI Hub Bar's own key. That
//! key is let in there for the helper's `gate` only (the shared helper's `restrict`, forced command), and its file is
//! encrypted with a random passphrase kept in Credential Manager: a copy of the file taken off this computer opens
//! nothing. `ssh` gets the passphrase from this program itself (`SSH_ASKPASS`, `askpass_main`), which answers the
//! question about that key's passphrase and no other.

use crate::remote;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

// MARK: - OpenSSH's programs

/// `ssh-keygen` or `ssh-keyscan` beside the `ssh` the app uses: Windows' own OpenSSH, else from `PATH`.
pub fn openssh_tool(name: &str) -> PathBuf {
    let ssh = remote::ssh_program();
    if let Some(folder) = ssh.parent().filter(|f| !f.as_os_str().is_empty()) {
        let beside = folder.join(if cfg!(windows) { format!("{name}.exe") } else { name.to_owned() });
        if beside.is_file() {
            return beside;
        }
    }
    crate::command::find(name).unwrap_or_else(|| PathBuf::from(name))
}

/// One OpenSSH program to the end without a window, with `input` on stdin: (exit code, stdout, stderr).
fn run(program: &Path, arguments: &[&str], input: &[u8], environment: &[(&str, &str)], timeout: Duration) -> Option<(i32, String, String)> {
    use std::io::{Read, Write};
    let mut command = crate::command::command(program);
    command.args(arguments).envs(environment.iter().copied()).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = command.spawn().ok()?;
    let mut stdin = child.stdin.take();
    let input = input.to_vec();
    let writer = std::thread::spawn(move || {
        if let Some(stdin) = stdin.as_mut() {
            let _ = stdin.write_all(&input);
        }
    });
    let reader = |mut pipe: Box<dyn Read + Send>| {
        std::thread::spawn(move || {
            let mut bytes = Vec::new();
            let _ = pipe.by_ref().take(1024 * 1024).read_to_end(&mut bytes);
            String::from_utf8_lossy(&bytes).into_owned()
        })
    };
    let stdout = reader(Box::new(child.stdout.take()?));
    let stderr = reader(Box::new(child.stderr.take()?));
    let started = std::time::Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() < timeout => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    };
    let _ = writer.join();
    Some((status.code().unwrap_or(-1), stdout.join().unwrap_or_default(), stderr.join().unwrap_or_default()))
}

// MARK: - What one ssh attempt says

/// What one `ssh` attempt says about a computer, in the order the wizard checks: is it there, does it let us in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Probe {
    LoggedIn,
    /// The computer answers but nothing listens for SSH: «Удалённый вход» is off.
    Refused,
    UnknownName,
    /// Asleep, off, another network.
    Unreachable,
    /// It answers but wants a password, or its host key is not known yet: the login in the terminal settles both.
    NeedsLogin,
    /// Its host key is not the one this computer saw before.
    HostKeyChanged,
    Other(String),
}

impl Probe {
    pub fn classify(exit_code: i32, stderr: &str) -> Probe {
        if exit_code == 0 {
            return Probe::LoggedIn;
        }
        let has = |words: &str| stderr.contains(words);
        if has("REMOTE HOST IDENTIFICATION HAS CHANGED") || has("POSSIBLE DNS SPOOFING") {
            return Probe::HostKeyChanged;
        }
        if has("Connection refused") {
            return Probe::Refused;
        }
        if has("Could not resolve hostname") || has("nodename nor servname") || has("No such host is known") {
            return Probe::UnknownName;
        }
        if ["timed out", "No route to host", "Network is unreachable", "Host is down"].iter().any(|w| has(w)) {
            return Probe::Unreachable;
        }
        if has("Permission denied") || has("Too many authentication failures") || has("Host key verification failed") {
            return Probe::NeedsLogin;
        }
        Probe::Other(remote::reason(stderr, exit_code))
    }

    /// The probe reached sshd: the computer is there and «Удалённый вход» is on.
    pub fn reached_ssh(&self) -> bool {
        matches!(self, Probe::LoggedIn | Probe::NeedsLogin | Probe::HostKeyChanged)
    }
}

/// What the helper's `check` and the bootstrap print, the parts the wizard needs.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Reply {
    pub format: Option<u64>,
    pub system: Option<String>,
    pub claude: Option<bool>,
    /// Claude Code's command is there but can't run (a broken install); its path.
    pub claude_broken: Option<String>,
    pub error: Option<String>,
}

impl Reply {
    pub fn parse(stdout: &str) -> Option<Reply> {
        serde_json::from_str(stdout.lines().last()?.trim()).ok()
    }
}

// MARK: - The other computer's host key

/// Another computer's host key, read before the first login so the person can compare it with the one on that
/// computer. Answering «yes» to ssh's own question trusts whoever answered at that address — on a shared network that
/// can be another device under the same name, and the password typed next goes to it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostKey {
    /// The line for `known_hosts`: `<name> <type> <key>`.
    pub line: String,
    /// `ed25519`, `ecdsa` or `rsa`: the file's name on that computer.
    pub kind: String,
    /// `SHA256:…`, as `ssh-keygen -l` prints it there.
    pub fingerprint: String,
}

/// Where ssh would really go for a host and under which name it keeps its key: from `ssh -G <host>`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Target {
    pub hostname: String,
    pub port: u16,
    /// The name in `known_hosts`: `HostKeyAlias`, else the host name, with the port when it is not 22.
    pub known_name: String,
}

impl Target {
    pub fn parse(config: &str) -> Option<Target> {
        let mut values = std::collections::HashMap::new();
        for line in config.lines() {
            if let Some((key, value)) = line.trim_end_matches('\r').split_once(' ') {
                values.entry(key.to_owned()).or_insert_with(|| value.to_owned());
            }
        }
        let hostname = values.get("hostname").filter(|h| remote::is_valid_host(h))?.clone();
        let port: u16 = match values.get("port") {
            Some(port) => port.parse().ok().filter(|p| *p > 0)?,
            None => 22,
        };
        let alias = values.get("hostkeyalias").filter(|a| remote::is_valid_host(a)).cloned();
        let name = alias.clone().unwrap_or_else(|| hostname.clone());
        let known_name = if port == 22 || alias.is_some() { name } else { format!("[{name}]:{port}") };
        Some(Target { hostname, port, known_name })
    }
}

impl HostKey {
    /// What prints the same fingerprint on that computer, a Mac or Linux.
    pub fn check_command(&self) -> String {
        format!("ssh-keygen -lf /etc/ssh/ssh_host_{}_key.pub", self.kind)
    }

    /// The key to show from `ssh-keyscan`'s lines: the kind ssh itself prefers first. The name is the one ssh will look
    /// the key up by, not the one the scan printed.
    pub fn pick(scan: &str, known_name: &str) -> Option<(String, String)> {
        const KINDS: [(&str, &str); 5] = [
            ("ssh-ed25519", "ed25519"),
            ("ecdsa-sha2-nistp256", "ecdsa"),
            ("ecdsa-sha2-nistp384", "ecdsa"),
            ("ecdsa-sha2-nistp521", "ecdsa"),
            ("ssh-rsa", "rsa"),
        ];
        let base64 = regex::Regex::new(r"^[A-Za-z0-9+/]+={0,3}$").unwrap();
        let lines: Vec<Vec<&str>> = scan
            .lines()
            .map(|line| line.trim_end_matches('\r').split(' ').collect::<Vec<_>>())
            .filter(|words| words.len() == 3 && !words[0].starts_with('#') && base64.is_match(words[2]))
            .collect();
        KINDS.iter().find_map(|(kind, file)| lines.iter().find(|w| w[1] == *kind).map(|w| (format!("{known_name} {kind} {}", w[2]), (*file).to_owned())))
    }

    /// `SHA256:…` from `ssh-keygen -lf`'s line (`256 SHA256:… name (ED25519)`).
    pub fn fingerprint_from_keygen(output: &str) -> Option<String> {
        let print = regex::Regex::new(r"^SHA256:[A-Za-z0-9+/]{43}$").unwrap();
        output.split_whitespace().find(|word| print.is_match(word)).map(str::to_owned)
    }

    /// The key that computer answers with now, when this computer has none kept for it. None when it can't be read: the
    /// wizard then goes on as ssh asks.
    pub fn read(host: &str) -> Option<HostKey> {
        let (code, config, _) = run(&remote::ssh_program(), &["-G", "--", host], b"", &[], Duration::from_secs(10))?;
        let target = Target::parse(&config).filter(|_| code == 0)?;
        let (known, listed, _) = run(&openssh_tool("ssh-keygen"), &["-F", &target.known_name], b"", &[], Duration::from_secs(10))?;
        if known == 0 && !listed.trim().is_empty() {
            return None;
        }
        let port = target.port.to_string();
        remote::wait_for_name(&target.hostname, Duration::from_secs(10));
        let (_, scan, _) = run(&openssh_tool("ssh-keyscan"), &["-T", "8", "-p", &port, "--", &target.hostname], b"", &[], Duration::from_secs(15))?;
        let (line, kind) = Self::pick(&scan, &target.known_name).or_else(|| Self::pick(&Self::scan_with_ssh(host)?, &target.known_name))?;
        let (_, printed, _) = run(&openssh_tool("ssh-keygen"), &["-l", "-f", "-"], format!("{line}\n").as_bytes(), &[], Duration::from_secs(10))?;
        Some(HostKey { fingerprint: Self::fingerprint_from_keygen(&printed)?, line, kind })
    }

    /// The key as `ssh` itself takes it, kept in a file of its own and read back. Windows' `ssh-keyscan` 9.5 offers a
    /// key exchange it wasn't built with and a Mac's OpenSSH 10 picks it (`choose_kex: unsupported KEX method
    /// sntrup761x25519-sha512`), while `ssh` agrees on one. The file sits in `~/.ssh` and is named by `~`: ssh finds
    /// that folder itself, where a path with spaces or non-Latin letters would have to pass through its option parsing.
    fn scan_with_ssh(host: &str) -> Option<String> {
        const NAME: &str = "aihubbar-host-key-scan";
        let folder = dirs::home_dir()?.join(".ssh");
        std::fs::create_dir_all(&folder).ok()?;
        let file = folder.join(NAME);
        let _ = std::fs::remove_file(&file);
        let known = format!("UserKnownHostsFile=~/.ssh/{NAME}");
        let global = if cfg!(windows) { "GlobalKnownHostsFile=NUL" } else { "GlobalKnownHostsFile=/dev/null" };
        let arguments = [
            "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "StrictHostKeyChecking=accept-new", "-o", &known,
            "-o", global, "-o", "HashKnownHosts=no", "-o", "UpdateHostKeys=no", "-o", "PreferredAuthentications=none",
            "--", host, "exit",
        ];
        run(&remote::ssh_program(), &arguments, b"", &[], Duration::from_secs(15));
        let text = std::fs::read_to_string(&file).ok();
        let _ = std::fs::remove_file(&file);
        text
    }

    pub fn known_hosts() -> PathBuf {
        dirs::home_dir().unwrap_or_default().join(".ssh").join("known_hosts")
    }

    /// Keeps the key the person compared, as ssh's own «yes» would — but this key and no other.
    pub fn remember(&self, file: &Path) -> std::io::Result<()> {
        if let Some(folder) = file.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let mut text = std::fs::read_to_string(file).unwrap_or_default();
        if text.lines().any(|line| line.trim_end_matches('\r') == self.line) {
            return Ok(());
        }
        let newline = if text.contains("\r\n") { "\r\n" } else { "\n" };
        if !text.is_empty() && !text.ends_with('\n') {
            text.push_str(newline);
        }
        text.push_str(&self.line);
        text.push_str(newline);
        let temporary = file.with_extension("aihubbar.tmp");
        std::fs::write(&temporary, text.as_bytes())?;
        std::fs::rename(&temporary, file)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(file, std::fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }
}

// MARK: - AI Hub Bar's own key

/// AI Hub Bar's own SSH key, for a computer the person has no key for. Made once, kept in the app's folder (never in
/// `~/.ssh`), and put on another computer only by the one login with a password in a terminal.
pub mod app_key {
    use super::*;

    /// The passphrase's credential in Credential Manager.
    pub fn credential() -> &'static str {
        if cfg!(debug_assertions) { "ClaudePult SSH key (debug)" } else { "ClaudePult SSH key" }
    }

    pub fn directory() -> PathBuf {
        crate::paths::data_dir().join("ssh")
    }

    pub fn private_key() -> PathBuf {
        directory().join("id_ed25519")
    }

    fn public_key() -> PathBuf {
        directory().join("id_ed25519.pub")
    }

    pub fn exists() -> bool {
        private_key().is_file() && public_key().is_file()
    }

    pub fn is_valid_public_line(line: &str) -> bool {
        regex::Regex::new(r"^ssh-ed25519 [A-Za-z0-9+/]+={0,3} aihubbar-key:[A-Za-z0-9._-]{1,80}$").unwrap().is_match(line)
    }

    /// The public key line as the helper takes it: `ssh-ed25519 <key> aihubbar-key:<name>`.
    pub fn public_line_at(file: &Path) -> Option<String> {
        let text = std::fs::read_to_string(file).ok()?;
        Some(text.trim().to_owned()).filter(|line| is_valid_public_line(line))
    }

    pub fn public_line() -> Option<String> {
        public_line_at(&public_key())
    }

    /// Which computer's key it is, as the helper finds its line in `authorized_keys`.
    pub fn token() -> Option<String> {
        public_line().and_then(|line| line.rsplit(' ').next().map(str::to_owned))
    }

    /// `aihubbar-key:<this computer's name>-<random>`: the name helps the person read `authorized_keys` there; the
    /// random part keeps two computers of the same name apart.
    pub fn comment(computer_name: &str, random: &str) -> String {
        let name: String = computer_name.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
        let name = name.split('-').filter(|part| !part.is_empty()).collect::<Vec<_>>().join("-");
        let name: String = if name.is_empty() { "pc".into() } else { name.chars().take(40).collect() };
        format!("aihubbar-key:{name}-{random}")
    }

    /// 32 random bytes as URL-safe base64.
    fn new_passphrase() -> std::io::Result<String> {
        let mut bytes = [0u8; 32];
        getrandom::getrandom(&mut bytes).map_err(|e| std::io::Error::other(e.to_string()))?;
        Ok(crate::launch::base64(&bytes).replace('+', "-").replace('/', "_"))
    }

    /// For every `ssh` and `ssh-keygen` the app starts: the program asked for the passphrase is this one
    /// (`askpass_main`). With `BatchMode` (the person's own keys) ssh never calls it.
    pub fn askpass_environment() -> Vec<(String, String)> {
        let Ok(program) = std::env::current_exe() else { return Vec::new() };
        vec![
            ("SSH_ASKPASS".into(), program.to_string_lossy().into_owned()),
            ("SSH_ASKPASS_REQUIRE".into(), "force".into()),
            (ASKPASS_VARIABLE.into(), "1".into()),
            // ssh on Linux asks only with a display; any value will do, the program is this one.
            ("DISPLAY".into(), std::env::var("DISPLAY").unwrap_or_else(|_| ":0".into())),
        ]
    }

    pub const ASKPASS_VARIABLE: &str = "AIHUBBAR_ASKPASS";

    /// Whether `prompt` is ssh's or ssh-keygen's question about a key's passphrase (OpenSSH's own words; the form
    /// without a file name is the older one). A password, another key's question, a host key: not answered, so the
    /// passphrase can't be sent to another computer.
    pub fn asks_for_passphrase(prompt: &str, key: &Path) -> bool {
        let prompt = prompt.trim_start();
        // ssh and `ssh-keygen -y` name the key: it must be this one, not one of the person's own that ssh tries first.
        let named = |opening: &str, closing: char| {
            prompt.strip_prefix(opening).and_then(|rest| rest.split(closing).next()).is_some_and(|path| same_path(path, key))
        };
        named("Enter passphrase for key '", '\'')
            || (named("Enter passphrase for \"", '"') && prompt.contains("(empty for no passphrase)"))
            || prompt.starts_with("Enter passphrase (empty for no passphrase)")
            || prompt.starts_with("Enter new passphrase (empty for no passphrase)")
            || prompt.starts_with("Enter same passphrase again")
    }

    fn same_path(named: &str, key: &Path) -> bool {
        let tidy = |text: &str| {
            let text = text.trim();
            if cfg!(windows) { text.replace('/', "\\").to_lowercase() } else { text.to_owned() }
        };
        tidy(named) == tidy(&key.to_string_lossy())
    }

    /// Run first by `main` of every program of the app: when ssh started this one as its askpass, it answers and the
    /// program ends with that code.
    pub fn askpass_main() -> Option<i32> {
        if std::env::var(ASKPASS_VARIABLE).ok().as_deref() != Some("1") {
            return None;
        }
        let prompt = std::env::args().nth(1).unwrap_or_default();
        if !asks_for_passphrase(&prompt, &private_key()) {
            return Some(1);
        }
        match crate::keys::read_credential(credential()) {
            Some(passphrase) => {
                println!("{passphrase}");
                Some(0)
            }
            None => Some(1),
        }
    }

    fn keygen(arguments: &[&str]) -> Option<(i32, String, String)> {
        let environment = askpass_environment();
        let pairs: Vec<(&str, &str)> = environment.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
        run(&openssh_tool("ssh-keygen"), arguments, b"", &pairs, Duration::from_secs(30))
    }

    /// Whether the key file opens with no passphrase.
    pub fn is_open(key: &Path) -> bool {
        let path = key.to_string_lossy();
        run(&openssh_tool("ssh-keygen"), &["-y", "-P", "", "-f", &path], b"", &[], Duration::from_secs(20)).is_some_and(|(code, _, _)| code == 0)
    }

    /// Keeps the files to this user: Windows lets other users of the computer read nothing under `%LOCALAPPDATA%`, and
    /// ssh itself refuses a key others may read.
    fn make_folder() -> std::io::Result<()> {
        let folder = directory();
        std::fs::create_dir_all(&folder)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(0o700))?;
        }
        Ok(())
    }

    /// The public key line, making the key first if there is none — or if its passphrase is gone from Credential
    /// Manager (the file can't be opened then; the login that follows puts the new key on that computer). Where the
    /// system has no store for secrets (Linux for now) the key has no passphrase and only the file's rights keep it.
    pub fn ensure(computer_name: &str) -> Result<String, String> {
        let protected = crate::keys::available();
        if let Some(line) = public_line() {
            let open = is_open(&private_key());
            if !protected && open {
                return Ok(line);
            }
            if protected && !open && crate::keys::read_credential(credential()).is_some() {
                return Ok(line);
            }
        }
        make_folder().map_err(|e| e.to_string())?;
        let _ = std::fs::remove_file(private_key());
        let _ = std::fs::remove_file(public_key());
        let mut random = [0u8; 3];
        let _ = getrandom::getrandom(&mut random);
        let comment = comment(computer_name, &random.iter().map(|b| format!("{b:02x}")).collect::<String>());
        let key = private_key().to_string_lossy().into_owned();
        let made = if protected {
            crate::keys::save_credential(credential(), &new_passphrase().map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
            // The passphrase comes through askpass, never on a command line another process could read.
            keygen(&["-q", "-t", "ed25519", "-C", &comment, "-f", &key])
        } else {
            keygen(&["-q", "-t", "ed25519", "-N", "", "-C", &comment, "-f", &key])
        };
        let (code, _, stderr) = made.ok_or("ssh-keygen: timeout")?;
        match public_line() {
            Some(line) if code == 0 && protected != is_open(&private_key()) => Ok(line),
            _ => Err(remote::reason(&stderr, code)),
        }
    }
}

// MARK: - The login in a terminal

/// The one login with a password, typed by the person in a terminal: `ssh` there sends the bootstrap with AI Hub Bar's
/// key in it, and its output lands in files the wizard waits for. The password stays between the terminal and `ssh`.
pub struct TerminalLogin {
    pub folder: PathBuf,
}

impl Default for TerminalLogin {
    fn default() -> Self {
        TerminalLogin { folder: crate::paths::data_dir().join("remote-setup") }
    }
}

impl TerminalLogin {
    pub fn bootstrap(&self) -> PathBuf {
        self.folder.join("bootstrap.py")
    }
    fn output(&self) -> PathBuf {
        self.folder.join("out.json")
    }
    fn errors(&self) -> PathBuf {
        self.folder.join("err.txt")
    }
    /// Written last, by a rename: once it is there, the other two are whole.
    fn exit_code(&self) -> PathBuf {
        self.folder.join("out.code")
    }
    fn text(&self, name: &str) -> PathBuf {
        self.folder.join(format!("{name}.txt"))
    }

    /// The PowerShell lines the terminal runs. ssh asks its questions (the host key, the password) on the console
    /// itself, not on stdin, so its input and output can be files for the wizard. The texts are read from files: no
    /// word of them is PowerShell. `strict`: the host key was compared and kept by the wizard — ssh must not ask about
    /// another one, only refuse it.
    pub fn script_text(&self, host: &str, strict: bool, ssh: &Path) -> String {
        let q = |path: PathBuf| crate::agent_hooks::ps_quote(&path.to_string_lossy());
        let checking = if strict { " -o StrictHostKeyChecking=yes" } else { "" };
        let arguments = format!("-o ConnectTimeout=15 -o ServerAliveInterval=15{checking} -- {host} \"python3 -\"");
        let temporary = self.folder.join("out.code.tmp");
        format!(
            "$ErrorActionPreference = 'Continue'\n\
             [Console]::OutputEncoding = [Text.Encoding]::UTF8\n\
             Write-Host ''; Write-Host (Get-Content -LiteralPath {intro} -Raw -Encoding UTF8); Write-Host ''\n\
             $p = Start-Process -FilePath {ssh} -ArgumentList {arguments} -NoNewWindow -Wait -PassThru -RedirectStandardInput {bootstrap} -RedirectStandardOutput {output} -RedirectStandardError {errors}\n\
             $code = if ($null -eq $p.ExitCode) {{ 1 }} else {{ $p.ExitCode }}\n\
             Set-Content -LiteralPath {temporary} -Value $code -Encoding ASCII\n\
             Move-Item -LiteralPath {temporary} -Destination {exit_code} -Force\n\
             Write-Host ''\n\
             if ($code -eq 0) {{ Write-Host (Get-Content -LiteralPath {done} -Raw -Encoding UTF8) }} else {{ Get-Content -LiteralPath {errors} -Encoding UTF8 | Write-Host; Write-Host (Get-Content -LiteralPath {failed} -Raw -Encoding UTF8) }}\n",
            intro = q(self.text("intro")),
            ssh = crate::agent_hooks::ps_quote(&ssh.to_string_lossy()),
            arguments = crate::agent_hooks::ps_quote(&arguments),
            bootstrap = q(self.bootstrap()),
            output = q(self.output()),
            errors = q(self.errors()),
            temporary = q(temporary),
            exit_code = q(self.exit_code()),
            done = q(self.text("done")),
            failed = q(self.text("failed")),
        )
    }

    /// The files the script reads, written fresh; the old answer gone.
    pub fn prepare(&self, bootstrap: &str, intro: &str, done: &str, failed: &str) -> std::io::Result<()> {
        std::fs::create_dir_all(&self.folder)?;
        for file in [self.output(), self.errors(), self.exit_code()] {
            let _ = std::fs::remove_file(file);
        }
        std::fs::write(self.bootstrap(), bootstrap)?;
        for (name, text) in [("intro", intro), ("done", done), ("failed", failed)] {
            std::fs::write(self.text(name), text)?;
        }
        Ok(())
    }

    /// The exit code once the terminal's `ssh` has finished; None while it runs (or the window was closed).
    pub fn finished(&self) -> Option<(i32, String, String)> {
        let code = std::fs::read_to_string(self.exit_code()).ok()?.trim().trim_start_matches('\u{feff}').parse().ok()?;
        let read = |file: PathBuf| std::fs::read(file).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default();
        Some((code, read(self.output()), read(self.errors())))
    }

    pub fn clean(&self) {
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_ssh_said() {
        assert_eq!(Probe::classify(0, ""), Probe::LoggedIn);
        assert_eq!(Probe::classify(255, "ssh: connect to host air port 22: Connection refused"), Probe::Refused);
        assert_eq!(Probe::classify(255, "ssh: Could not resolve hostname air: No such host is known."), Probe::UnknownName);
        assert_eq!(Probe::classify(255, "ssh: connect to host 10.0.0.9 port 22: Connection timed out"), Probe::Unreachable);
        assert_eq!(Probe::classify(255, "oleh@air: Permission denied (publickey,password,keyboard-interactive)."), Probe::NeedsLogin);
        assert_eq!(Probe::classify(255, "Host key verification failed."), Probe::NeedsLogin);
        assert_eq!(Probe::classify(255, "@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@"), Probe::HostKeyChanged);
        assert_eq!(Probe::classify(1, "ssh: something else"), Probe::Other("something else".into()));
        assert!(Probe::NeedsLogin.reached_ssh() && !Probe::Refused.reached_ssh());
        let reply = Reply::parse("noise\n{\"format\": 17, \"claude\": false, \"claude_broken\": \"/x/claude\"}\n").unwrap();
        assert_eq!((reply.format, reply.claude, reply.claude_broken.as_deref()), (Some(17), Some(false), Some("/x/claude")));
        assert_eq!(Reply::parse("not json"), None);
    }

    // The host key (the Mac's security pass of 2026-12-02, «Left» 4).

    #[test]
    fn the_key_is_kept_under_the_name_ssh_looks_it_up_by() {
        let plain = Target::parse("user oleh\r\nhostname air.local\r\nport 22\r\n");
        assert_eq!(plain, Some(Target { hostname: "air.local".into(), port: 22, known_name: "air.local".into() }));
        assert_eq!(Target::parse("hostname 10.0.0.9\nport 2222\n").unwrap().known_name, "[10.0.0.9]:2222");
        assert_eq!(Target::parse("hostname 10.0.0.9\nport 2222\nhostkeyalias air\n").unwrap().known_name, "air");
        assert_eq!(Target::parse("hostname -oProxyCommand=x\nport 22\n"), None);
        assert_eq!(Target::parse("port 22\n"), None);
    }

    #[test]
    fn the_scans_key_is_picked_as_ssh_prefers_and_nothing_else_is_taken() {
        let scan = "# air.local:22 SSH-2.0-OpenSSH_9.9\r\nair.local ssh-rsa AAAAB3NzaC1yc2E=\nair.local ecdsa-sha2-nistp256 AAAAE2VjZHNh\nair.local ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGjJ\nair.local ssh-ed25519 AAAA; rm -rf ~\n";
        let picked = HostKey::pick(scan, "[air.local]:2222").unwrap();
        assert_eq!(picked, ("[air.local]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGjJ".into(), "ed25519".into()));
        assert_eq!(HostKey::pick("air.local ssh-rsa AAAAB3NzaC1yc2E=\n", "air.local").unwrap().1, "rsa");
        assert_eq!(HostKey::pick("air.local ssh-dss AAAA\nnoise\n", "air.local"), None);
        // The file `ssh` itself writes (`scan_with_ssh`, Windows' keyscan can't agree with OpenSSH 10): same lines.
        let written = "[air.local]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGjJ\r\n";
        assert_eq!(HostKey::pick(written, "[air.local]:2222").unwrap().0, "[air.local]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGjJ");
        let print = format!("SHA256:{}", "a".repeat(43));
        assert_eq!(HostKey::fingerprint_from_keygen(&format!("256 {print} air.local (ED25519)\r\n")), Some(print));
        assert_eq!(HostKey::fingerprint_from_keygen("- is not a public key file."), None);
        let key = HostKey { line: String::new(), kind: "ecdsa".into(), fingerprint: String::new() };
        assert_eq!(key.check_command(), "ssh-keygen -lf /etc/ssh/ssh_host_ecdsa_key.pub");
    }

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aihubbar-{name}-{}", crate::runs::new_id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// A real key through the real `ssh-keygen`: the fingerprint shown is the one that computer would print, and the
    /// kept line is found by ssh.
    #[test]
    fn a_compared_key_is_kept_once_and_ssh_finds_it() {
        let keygen = openssh_tool("ssh-keygen");
        if !keygen.is_file() && crate::command::find("ssh-keygen").is_none() {
            return;
        }
        let dir = scratch("hostkey");
        let host = dir.join("host").to_string_lossy().into_owned();
        let made = run(&keygen, &["-q", "-t", "ed25519", "-N", "", "-f", &host], b"", &[], Duration::from_secs(20)).unwrap();
        assert_eq!(made.0, 0, "{}", made.2);
        let public = std::fs::read_to_string(dir.join("host.pub")).unwrap();
        let words: Vec<&str> = public.split(' ').collect();
        let line = format!("air.local {} {}", words[0], words[1]);
        let pub_path = dir.join("host.pub").to_string_lossy().into_owned();
        let there = run(&keygen, &["-l", "-f", &pub_path], b"", &[], Duration::from_secs(10)).unwrap();
        let here = run(&keygen, &["-l", "-f", "-"], format!("{line}\n").as_bytes(), &[], Duration::from_secs(10)).unwrap();
        let fingerprint = HostKey::fingerprint_from_keygen(&here.1).unwrap();
        assert_eq!(Some(fingerprint.clone()), HostKey::fingerprint_from_keygen(&there.1));

        let known = dir.join("ssh").join("known_hosts");
        let key = HostKey { line: line.clone(), kind: "ed25519".into(), fingerprint };
        key.remember(&known).unwrap();
        key.remember(&known).unwrap();
        assert_eq!(std::fs::read_to_string(&known).unwrap(), format!("{line}\n"));
        let known_path = known.to_string_lossy().into_owned();
        let found = run(&keygen, &["-F", "air.local", "-f", &known_path], b"", &[], Duration::from_secs(10)).unwrap();
        assert!(found.0 == 0 && found.1.contains(words[1]), "{found:?}");
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn after_a_compared_key_the_login_takes_no_other() {
        let login = TerminalLogin { folder: PathBuf::from(r"C:\Users\Олег Д\AppData\Local\ClaudePult\remote-setup") };
        let strict = login.script_text("oleh@air.local", true, Path::new(r"C:\Windows\System32\OpenSSH\ssh.exe"));
        assert!(strict.contains("-o StrictHostKeyChecking=yes -- oleh@air.local \"python3 -\""), "{strict}");
        // The folder's own separator before the file: `\` on Windows, `/` on Linux, where the tests also run.
        let bootstrap = login.folder.join("bootstrap.py").to_string_lossy().into_owned();
        assert!(bootstrap.starts_with(r"C:\Users\Олег Д\AppData\Local\ClaudePult\remote-setup") && strict.contains(&format!("'{bootstrap}'")), "{strict}");
        assert!(!login.script_text("air", false, Path::new("ssh")).contains("StrictHostKeyChecking"));
    }

    #[test]
    fn the_login_leaves_its_answer_in_files() {
        let login = TerminalLogin { folder: scratch("login") };
        login.prepare("print(1)", "intro", "done", "failed").unwrap();
        assert_eq!(login.finished(), None);
        std::fs::write(login.folder.join("out.json"), "{\"format\": 17}\n").unwrap();
        std::fs::write(login.folder.join("out.code"), "\u{feff}255\r\n").unwrap();
        assert_eq!(login.finished(), Some((255, "{\"format\": 17}\n".into(), String::new())));
        login.prepare("print(1)", "intro", "done", "failed").unwrap();
        assert_eq!(login.finished(), None);
        login.clean();
        assert!(!login.folder.exists());
    }

    #[test]
    fn the_app_key_and_its_passphrase() {
        assert_eq!(app_key::comment("DESKTOP-ÖLEG 7", "a1b2c3"), "aihubbar-key:DESKTOP-LEG-7-a1b2c3");
        assert_eq!(app_key::comment("Олег", "a1b2c3"), "aihubbar-key:pc-a1b2c3");
        assert!(app_key::is_valid_public_line("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGjJ aihubbar-key:pc-a1b2c3"));
        assert!(!app_key::is_valid_public_line("ssh-ed25519 AAAA aihubbar-key:pc x"));
        assert!(!app_key::is_valid_public_line("ssh-rsa AAAA aihubbar-key:pc"));
        // ssh's question about the key is answered; a password or a host key never.
        let key = Path::new(if cfg!(windows) { r"C:\Users\x\AppData\Local\ClaudePult\ssh\id_ed25519" } else { "/home/x/.local/share/claudepult/ssh/id_ed25519" });
        let shown = key.to_string_lossy();
        assert!(app_key::asks_for_passphrase(&format!("Enter passphrase for key '{shown}': "), key));
        assert!(app_key::asks_for_passphrase(&format!("Enter passphrase for \"{shown}\" (empty for no passphrase): "), key));
        // The person's own key, tried first by ssh, gets no answer from the app.
        assert!(!app_key::asks_for_passphrase(r"Enter passphrase for key 'C:\Users\x/.ssh/id_ed25519': ", key));
        assert!(!app_key::asks_for_passphrase("Enter passphrase for key '/home/x/.ssh/id_ed25519': ", key));
        assert!(app_key::asks_for_passphrase("Enter passphrase (empty for no passphrase): ", key));
        assert!(app_key::asks_for_passphrase("Enter same passphrase again: ", key));
        assert!(!app_key::asks_for_passphrase("oleh@air.local's password: ", key));
        assert!(!app_key::asks_for_passphrase("Are you sure you want to continue connecting (yes/no/[fingerprint])? ", key));
        assert!(!app_key::asks_for_passphrase("(oleh@air) Password: ", key));
    }
}
