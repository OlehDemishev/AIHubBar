//! Other computers' agent sessions over SSH, the Mac's `RemoteMachine`, `SSHCommand`, `RemoteScript` and
//! `RemoteSnapshot` (SPEC-windows §11, «Сессии на других компьютерах»). The person's own `ssh` reaches them (their keys,
//! their `~/.ssh/config`): AI Hub Bar keeps no password and opens no port. There it puts the Mac's own helper and hook
//! (`core/remote/*.py`, copied from the Mac's sources by `scripts/remote_sources.py`), so a computer watched from a Mac
//! and from Windows runs the very same programs.

use crate::approvals::{self, Request};
use crate::i18n::Strings;
use crate::session_changes::{Changes, FileChange};
use crate::sessions::Session;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::path::PathBuf;

/// The helper's `FORMAT`: a computer answering with another one gets this helper again, once.
pub const FORMAT: u64 = 15;
/// Where the helper lives there, from the home folder.
pub const HELPER_PATH: &str = ".aihubbar/remote.py";
pub const HELPER: &str = include_str!("../remote/helper.py");
pub const HOOK: &str = include_str!("../remote/hook.py");

/// The Mac's `RemoteMachine`, field for field (its JSON is the same, so an imported list keeps working).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Machine {
    #[serde(default)]
    pub id: String,
    /// Shown beside its sessions; empty — the host.
    #[serde(default)]
    pub name: String,
    /// What `ssh` is given: a host from `~/.ssh/config`, or `user@host`.
    #[serde(default)]
    pub host: String,
    #[serde(default = "yes")]
    pub is_on: bool,
    /// Reached with the Mac's own AI Hub Bar key (its setup wizard): that key is on the Mac only, so here such a
    /// computer is reached with the person's keys like any other.
    #[serde(default)]
    pub uses_app_key: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<i64>,
}

fn yes() -> bool {
    true
}

impl Machine {
    pub fn new() -> Machine {
        Machine { id: crate::runs::new_id(), name: String::new(), host: String::new(), is_on: true, uses_app_key: false, color: None }
    }

    pub fn title(&self) -> String {
        let name = self.name.trim();
        if name.is_empty() { self.host.clone() } else { name.to_owned() }
    }
}

impl Default for Machine {
    fn default() -> Self {
        Machine::new()
    }
}

/// The list in `settings.json`: broken entries are dropped, a missing or repeated id gets a new one.
pub fn machines(value: Option<&Value>) -> Vec<Machine> {
    let mut seen = std::collections::HashSet::new();
    value
        .and_then(Value::as_array)
        .map(|list| list.iter().filter_map(|v| serde_json::from_value::<Machine>(v.clone()).ok()).collect::<Vec<_>>())
        .unwrap_or_default()
        .into_iter()
        .map(|mut machine| {
            if machine.id.is_empty() || !seen.insert(machine.id.clone()) {
                machine.id = crate::runs::new_id();
                seen.insert(machine.id.clone());
            }
            machine
        })
        .collect()
}

/// A host `ssh` can take as one plain word: nothing that reads as an option, a space or shell syntax.
pub fn is_valid_host(host: &str) -> bool {
    use std::sync::OnceLock;
    static PATTERNS: OnceLock<[regex::Regex; 2]> = OnceLock::new();
    let [with_user, plain] = PATTERNS.get_or_init(|| {
        [
            regex::Regex::new(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}(@[A-Za-z0-9][A-Za-z0-9_.:-]{0,252})?$").unwrap(),
            regex::Regex::new(r"^[A-Za-z0-9][A-Za-z0-9_.:-]{0,252}$").unwrap(),
        ]
    });
    with_user.is_match(host) || plain.is_match(host)
}

/// Windows' own OpenSSH client (in every Windows 10 and 11), else `ssh` from `PATH` (Git's, Linux's).
pub fn ssh_program() -> PathBuf {
    if cfg!(windows) {
        let root = std::env::var_os("SystemRoot").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(r"C:\Windows"));
        let system = root.join("System32").join("OpenSSH").join("ssh.exe");
        if system.is_file() {
            return system;
        }
    }
    crate::command::find("ssh").unwrap_or_else(|| PathBuf::from("ssh"))
}

/// `ssh <options> -- <host> <remote command>`. Never a password prompt (`BatchMode`): a computer that needs one, or
/// whose key this computer has not seen, fails with ssh's own words and the person connects once in a terminal.
pub fn ssh_arguments(host: &str, remote: &str, keep_alive: bool) -> Vec<String> {
    let mut arguments: Vec<String> = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"].map(str::to_owned).to_vec();
    if keep_alive {
        arguments.extend(["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2"].map(str::to_owned));
    }
    arguments.extend(["--".to_owned(), host.to_owned(), remote.to_owned()]);
    arguments
}

/// The helper's command line there.
pub fn helper(command: &str) -> String {
    format!("python3 {HELPER_PATH} {command}")
}

/// Single quotes for the other computer's shell (sh, bash, zsh, fish alike).
pub fn quote(word: &str) -> String {
    format!("'{}'", word.replace('\'', r"'\''"))
}

/// What `ssh -t` runs there: the person's login shell in `folder`, optionally running `command` through it (so `claude`
/// is on the PATH their own terminal has). No double quotes: an argument with them reaches `ssh` broken from Windows
/// PowerShell 5.
pub fn terminal_remote(folder: &str, command: Option<&str>) -> String {
    let shell = match command {
        Some(command) => format!("exec ${{SHELL:-sh}} -lic {}", quote(command)),
        None => "exec ${SHELL:-sh} -l".to_owned(),
    };
    if folder.is_empty() { shell } else { format!("cd {} && {shell}", quote(folder)) }
}

/// An agent started over ssh on a Mac: Claude Code keeps its sign-in in the login keychain, which an ssh session finds
/// locked («Not logged in»). It is unlocked first — the person types that Mac's password in the terminal, once per login
/// session there — and the step is skipped where it is unlocked already or there is no `security` (Linux).
pub fn with_keychain(texts: &Strings, command: &str) -> String {
    // In single quotes for the shell there: a straight quote in a translation would end them.
    let note = texts.t("AI Hub Bar: агенту нужна Связка ключей этого Mac — введите его пароль, чтобы открыть её.").replace('\'', "’");
    format!(
        "if command -v security >/dev/null 2>&1 && ! security show-keychain-info login.keychain-db >/dev/null 2>&1; then echo; echo '{note}'; security unlock-keychain login.keychain-db; fi; {command}"
    )
}

/// The agents that can be started there from the panel.
pub const STARTABLE: [&str; 2] = ["claude", "codex"];

/// The Python program `ssh <host> python3 -` reads: the hook and the helper as data, then the helper's `install`, which
/// answers with one JSON line. The Mac's `RemoteScript.bootstrap`, with the same events and timeouts.
pub fn bootstrap() -> String {
    let events: Map<String, Value> = crate::hooks::EVENTS.iter().map(|e| ((*e).to_owned(), json!(crate::hooks::timeout_for(e)))).collect();
    let codex: Map<String, Value> = crate::agent_hooks::CODEX_EVENTS.iter().map(|e| ((*e).to_owned(), json!(crate::agent_hooks::codex_timeout(e)))).collect();
    let payload = json!({
        "hook": HOOK,
        "helper": HELPER,
        "events": events,
        "codex_events": codex,
        "copilot_events": crate::agent_hooks::COPILOT_EVENTS,
        "copilot_timeout": crate::hooks::TIMEOUT_SECONDS,
    });
    let data = crate::launch::base64(payload.to_string().as_bytes());
    format!(
        "import base64, json\nP = json.loads(base64.b64decode(\"{data}\").decode(\"utf-8\"))\nns = {{\"__name__\": \"aihubbar_bootstrap\"}}\nexec(P[\"helper\"], ns)\nns[\"install\"](P)\n"
    )
}

/// What ssh said, as one line for the person: its last line, without the «ssh: » prefix.
pub fn reason(stderr: &str, exit_code: i32) -> String {
    let line = stderr.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with("Warning: Permanently added")).last().unwrap_or("");
    let text = line.strip_prefix("ssh: ").unwrap_or(line);
    if text.is_empty() { format!("ssh: {exit_code}") } else { text.chars().take(200).collect() }
}

/// No python3 there: a shell that cannot find it, or a Mac whose python3 waits for the Command Line Tools.
pub fn lacks_python(stderr: &str) -> bool {
    stderr.contains("python3") && (stderr.contains("not found") || stderr.contains("No such file"))
        || stderr.contains("xcode-select")
        || stderr.contains("No developer tools")
}

/// The helper is not on the other computer (yet, or any more).
pub fn is_missing_helper(stderr: &str) -> bool {
    stderr.contains("remote.py") && (stderr.contains("No such file") || stderr.contains("can't open file"))
}

/// What the last install did, for Settings.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SetupResult {
    pub is_error: bool,
    pub text: String,
}

/// The bootstrap's one JSON line, in words (the Mac's `setupResult`).
pub fn setup_result(texts: &Strings, exit_code: i32, stdout: &str, stderr: &str) -> SetupResult {
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<Value>(line).ok()).filter(Value::is_object);
    let Some(reply) = reply.filter(|_| exit_code == 0) else {
        let reason = reason(stderr, exit_code);
        let text = if lacks_python(&format!("{stderr}{reason}")) { texts.t("На том компьютере нет python3: без него AI Hub Bar там не работает.").to_owned() } else { reason };
        return SetupResult { is_error: true, text };
    };
    let field = |key: &str| reply.get(key).and_then(Value::as_str);
    if let Some(error) = field("error") {
        return SetupResult { is_error: true, text: error.to_owned() };
    }
    let mut parts = vec![if field("hook") == Some("kept") {
        texts.t("Там уже есть отслеживание AI Hub Bar — оставлено как есть.").to_owned()
    } else {
        texts.t("Отслеживание установлено на том компьютере (записи в ~/.claude/settings.json).").to_owned()
    }];
    if let Some(backup) = field("backup") {
        parts.push(texts.format("Резервная копия: ~/.claude/%@", &[backup]));
    }
    if reply.get("claude").and_then(Value::as_bool) == Some(false) {
        parts.push(texts.t("Claude Code там не найден: сессии появятся, когда он будет установлен.").to_owned());
    }
    if field("codex_hook") == Some("installed") {
        parts.push(texts.t("Codex там тоже отслеживается (~/.codex/hooks.json): один раз доверьте хук в Codex командой /hooks.").to_owned());
    }
    if field("copilot_hook") == Some("installed") {
        parts.push(texts.t("Copilot CLI там тоже отслеживается (~/.copilot/hooks).").to_owned());
    }
    SetupResult { is_error: false, text: parts.join(" ") }
}

/// One session of the other computer, as its helper saw it.
#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub session: Session,
    /// Whether the agent's process is still there; None when the hook recorded none.
    pub alive: Option<bool>,
    /// How full the session's context is (0…1), from its journal there.
    pub context: Option<f64>,
    /// The agent waits for a command of its own there: not «stuck», however quiet.
    pub busy: Option<bool>,
    /// What the session changed in its folder there (git, read by the helper); None once it is over.
    pub changes: Option<Changes>,
}

/// A folder on that computer to start an agent in.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub struct Project {
    pub path: String,
    pub name: String,
}

/// Which agents can be started there; what a helper leaves out is «not there».
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Agents {
    pub claude: bool,
    pub codex: bool,
    /// Claude Code can run there unattended (a Mac with `claude setup-token`, or Linux).
    pub background: bool,
}

/// Shown as text only: one line each, a sane length, no absolute paths (git gives them relative).
fn changes(value: &Value) -> Option<Changes> {
    let files = value.as_array()?;
    let count = |file: &Value, key: &str| file.get(key).and_then(Value::as_i64).map(|n| n.clamp(0, u32::MAX as i64) as u32);
    Some(Changes {
        files: files
            .iter()
            .take(300)
            .filter_map(|file| {
                let path = file.get("path")?.as_str()?;
                if path.is_empty() || path.chars().count() > 500 || path.starts_with('/') || path.contains(['\n', '\r']) {
                    return None;
                }
                Some(FileChange { path: path.to_owned(), added: count(file, "added"), removed: count(file, "removed"), is_new: file.get("new").and_then(Value::as_bool) == Some(true) })
            })
            .collect(),
    })
}

/// One line of the helper's `watch`: everything the other computer has to show right now. A record the helper could
/// not have written well (a half-written file, a newer hook) is skipped, not fatal.
#[derive(Debug, Clone, PartialEq)]
pub struct Snapshot {
    pub format: u64,
    pub sessions: Vec<Entry>,
    pub requests: Vec<Request>,
    pub projects: Vec<Project>,
    pub agents: Agents,
}

impl Snapshot {
    pub fn parse(line: &str) -> Option<Snapshot> {
        let value: Value = serde_json::from_str(line).ok()?;
        let format = value.get("format")?.as_u64()?;
        let list = |key: &str| value.get(key).and_then(Value::as_array).cloned().unwrap_or_default();
        let sessions = list("sessions")
            .iter()
            .filter_map(|record| {
                Some(Entry {
                    session: Session::from_value(record)?,
                    alive: record.get("alive").and_then(Value::as_bool),
                    // A share, so anything outside 0…1.5 is not one.
                    context: record.get("context").and_then(Value::as_f64).filter(|part| (0.0..=1.5).contains(part)),
                    busy: record.get("busy").and_then(Value::as_bool),
                    changes: record.get("changes").and_then(changes),
                })
            })
            .collect();
        let requests = list("requests")
            .into_iter()
            .filter_map(|record| serde_json::from_value::<Request>(record).ok())
            .filter(|request| approvals::is_valid_id(&request.id))
            .collect();
        // Only plain absolute folders: a path is put into a shell command there, quoted, but never an option or a URL.
        let projects = list("projects")
            .into_iter()
            .filter_map(|record| serde_json::from_value::<Project>(record).ok())
            .filter(|project| project.path.starts_with('/') && !project.path.contains('\n') && !project.name.is_empty())
            .take(40)
            .collect();
        let agent = |key: &str| value.get("agents").and_then(|agents| agents.get(key)).and_then(Value::as_bool) == Some(true);
        let agents = Agents { claude: agent("claude"), codex: agent("codex"), background: agent("background") };
        Some(Snapshot { format, sessions, requests, projects, agents })
    }

    /// Only for sessions this same computer reported: it cannot ask in the name of another one's session.
    pub fn own_requests(&self) -> Vec<Request> {
        self.requests.iter().filter(|request| self.sessions.iter().any(|entry| entry.session.id == request.session_id)).cloned().collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hosts() {
        for good in ["mini", "oleh@mac-mini.local", "user@192.168.1.20", "fe80::1", "box_2"] {
            assert!(is_valid_host(good), "{good}");
        }
        for bad in ["", "-oProxyCommand=x", "a b", "user@", "host;rm", "@host", "a$(x)", "x\ny"] {
            assert!(!is_valid_host(bad), "{bad:?}");
        }
    }

    #[test]
    fn ssh_command_lines() {
        assert_eq!(
            ssh_arguments("mini", &helper("watch --approvals"), true),
            ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2", "--", "mini", "python3 .aihubbar/remote.py watch --approvals"]
        );
        assert_eq!(ssh_arguments("mini", "python3 -", false).len(), 8);
        assert_eq!(quote("it's"), r"'it'\''s'");
        assert_eq!(terminal_remote("/home/o/My 'App'", None), r"cd '/home/o/My '\''App'\''' && exec ${SHELL:-sh} -l");
        assert_eq!(terminal_remote("/p", Some("claude")), "cd '/p' && exec ${SHELL:-sh} -lic 'claude'");
        assert_eq!(terminal_remote("", None), "exec ${SHELL:-sh} -l");
        let started = terminal_remote("/p", Some(&with_keychain(&Strings::default(), "codex")));
        assert!(!started.contains('"'), "{started}");
        assert!(started.contains("security unlock-keychain login.keychain-db; fi; codex"), "{started}");
    }

    #[test]
    fn the_programs_are_the_macs() {
        assert!(HELPER.contains(&format!("\nFORMAT = {FORMAT}\n")));
        assert!(HELPER.contains("\ndef install(payload):"));
        assert!(HOOK.starts_with("#!/usr/bin/python3\n# AI Hub Bar hook"));
        let program = bootstrap();
        let encoded = program.split('"').nth(1).unwrap();
        assert!(encoded.len() > HELPER.len(), "the payload carries both programs");
        assert!(program.ends_with("ns[\"install\"](P)\n"));
    }

    /// The bootstrap run by a real Python in a made-up home: the helper installs, and its `snapshot` reads back.
    #[test]
    fn bootstrap_installs_with_the_real_helper() {
        // Windows has a `python3` that only offers the Store: the first that says its version.
        let works = |path: &std::path::PathBuf| std::process::Command::new(path).arg("--version").output().is_ok_and(|o| o.status.success() && String::from_utf8_lossy(&o.stdout).starts_with("Python 3"));
        let Some(python) = ["python3", "python"].into_iter().filter_map(crate::command::find).find(works) else { return };
        let home = std::env::temp_dir().join(format!("claudepult-remote-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        std::fs::create_dir_all(home.join(".claude")).unwrap();
        std::fs::write(home.join(".claude").join("settings.json"), "{\"model\": \"opus\"}\n").unwrap();
        let run = |args: &[&str], input: &str| {
            use std::io::Write;
            let mut command = std::process::Command::new(&python);
            command.args(args).env("HOME", &home).env("USERPROFILE", &home).env("AIHUBBAR_CLAUDE_DIRS", home.join("none"));
            command.stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
            let mut child = command.spawn().unwrap();
            child.stdin.take().unwrap().write_all(input.as_bytes()).unwrap();
            let output = child.wait_with_output().unwrap();
            assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
            String::from_utf8_lossy(&output.stdout).into_owned()
        };
        let reply = run(&["-"], &bootstrap());
        let result = setup_result(&Strings::default(), 0, &reply, "");
        assert!(!result.is_error && result.text.contains("~/.claude/settings.json"), "{reply}");
        let settings = std::fs::read_to_string(home.join(".claude").join("settings.json")).unwrap();
        assert!(settings.contains("claudepult-hook") && settings.contains("\"opus\""), "{settings}");
        // Python on Windows writes text with CRLF; the computers it is for are Macs and Linux.
        assert_eq!(std::fs::read_to_string(home.join(HELPER_PATH)).unwrap().replace("\r\n", "\n"), HELPER);
        let line = run(&[&home.join(HELPER_PATH).to_string_lossy(), "snapshot"], "");
        let snapshot = Snapshot::parse(line.trim()).expect(&line);
        assert_eq!(snapshot.format, FORMAT);
        assert!(snapshot.sessions.is_empty());
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn reasons() {
        assert_eq!(reason("Warning: Permanently added 'x' to the list.\nssh: connect to host x port 22: Connection refused\n", 255), "connect to host x port 22: Connection refused");
        assert_eq!(reason("", 255), "ssh: 255");
        assert!(lacks_python("bash: python3: command not found"));
        assert!(is_missing_helper("python3: can't open file '/home/o/.aihubbar/remote.py': [Errno 2] No such file or directory"));
        assert!(!is_missing_helper("Permission denied (publickey)."));
    }

    #[test]
    fn install_replies() {
        let texts = Strings::default();
        let done = setup_result(&texts, 0, "noise\n{\"hook\": \"installed\", \"backup\": \"settings.json.bak\", \"claude\": false, \"codex_hook\": \"installed\"}\n", "");
        assert!(!done.is_error);
        assert!(done.text.contains("settings.json.bak") && done.text.contains("Codex"), "{}", done.text);
        let kept = setup_result(&texts, 0, "{\"hook\": \"kept\", \"claude\": true}", "");
        assert!(kept.text.starts_with("Там уже есть"), "{}", kept.text);
        assert_eq!(setup_result(&texts, 0, "{\"error\": \"disk full\"}", ""), SetupResult { is_error: true, text: "disk full".into() });
        assert!(setup_result(&texts, 127, "", "sh: python3: not found").text.contains("python3"));
        assert_eq!(setup_result(&texts, 255, "", "ssh: Could not resolve hostname x").text, "Could not resolve hostname x");
    }

    #[test]
    fn snapshots() {
        let line = r#"{"format": 15, "sessions": [
            {"session_id": "s1", "cwd": "/home/o/app", "state": "waiting", "updated_at": "2026-11-30T10:00:00Z", "alive": true, "context": 0.8, "busy": false, "message": "Bash",
             "changes": [{"path": "src/a.rs", "added": 3, "removed": -2}, {"path": "/etc/passwd"}, {"path": "new.txt", "new": true}, {"path": "a\nb"}]},
            {"session_id": "s2", "cwd": "/home/o/web", "state": "running", "context": 7},
            {"no": "id"}, 5],
            "requests": [
            {"id": "r-1", "session_id": "s1", "tool": "Bash", "summary": "npm test", "created": 1.0},
            {"id": "r-2", "session_id": "elsewhere", "tool": "Bash", "created": 1.0},
            {"id": "../bad", "session_id": "s1", "tool": "Bash", "created": 1.0},
            {"id": "r-3"}],
            "projects": [{"path": "/home/o/app", "name": "app"}, {"path": "-oProxy", "name": "x"}, {"path": "/a\nb", "name": "y"}, {"path": "/home/o", "name": ""}],
            "agents": {"claude": true, "background": "yes"}, "runs": []}"#;
        let snapshot = Snapshot::parse(&line.replace('\n', " ")).unwrap();
        assert_eq!(snapshot.format, 15);
        assert_eq!(snapshot.sessions.len(), 2);
        assert_eq!(snapshot.sessions[0].alive, Some(true));
        assert_eq!(snapshot.sessions[0].context, Some(0.8));
        assert_eq!(snapshot.sessions[1].context, None, "not a share");
        let changed = snapshot.sessions[0].changes.as_ref().unwrap();
        assert_eq!(changed.files.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["src/a.rs", "new.txt"]);
        assert_eq!((changed.files[0].added, changed.files[0].removed, changed.files[1].is_new), (Some(3), Some(0), true));
        assert!(snapshot.sessions[1].changes.is_none());
        assert_eq!(snapshot.projects, [Project { path: "/home/o/app".into(), name: "app".into() }]);
        assert_eq!(snapshot.agents, Agents { claude: true, codex: false, background: false });
        assert_eq!(snapshot.requests.len(), 2);
        assert_eq!(snapshot.own_requests().iter().map(|r| r.id.as_str()).collect::<Vec<_>>(), ["r-1"]);
        assert!(Snapshot::parse("{\"sessions\": []}").is_none(), "no format");
        assert!(Snapshot::parse("not json").is_none());
    }

    #[test]
    fn machines_from_settings() {
        let list = machines(Some(&json!([
            {"id": "a", "name": "Mini", "host": "mini"},
            {"id": "a", "host": "air", "isOn": false, "usesAppKey": true, "color": 2},
            "broken"
        ])));
        assert_eq!(list.len(), 2);
        assert!(list[0].is_on);
        assert_ne!(list[1].id, "a", "a repeated id gets a new one");
        assert!(!list[1].is_on && list[1].uses_app_key);
        assert_eq!(list[1].title(), "air");
        let saved = serde_json::to_value(&list[0]).unwrap();
        assert_eq!(saved, json!({"id": "a", "name": "Mini", "host": "mini", "isOn": true, "usesAppKey": false}));
    }
}
