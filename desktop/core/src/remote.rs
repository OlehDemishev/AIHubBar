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
pub const FORMAT: u64 = 18;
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
    /// Reached with AI Hub Bar's own key (`ssh_setup::app_key`, put there by the wizard's login). Each computer has its
    /// own such key: one brought from a Mac's settings is refused here, and the wizard's login puts this one there.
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

    /// `ssh` there: with AI Hub Bar's key when the wizard put it there, else the person's own keys.
    pub fn ssh_arguments(&self, remote: &str, keep_alive: bool) -> Vec<String> {
        let key = self.uses_app_key.then(crate::ssh_setup::app_key::private_key);
        ssh_arguments_with(&self.host, remote, keep_alive, key.as_deref())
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

/// A `.local` name (a computer found in the network announces one) is looked up by multicast, and Windows' first look
/// after a while often comes back empty while the next finds it: ssh then says «Could not resolve hostname». Asked
/// here first, for about a second and a half, the system keeps the answer for ssh. A name already known answers at once.
pub fn warm_up(host: &str) {
    wait_for_name(host, std::time::Duration::from_millis(1400));
}

/// The same for up to `patience`: Windows' multicast lookup also loses a `.local` name that answered a moment ago, for
/// up to ten seconds at a time, in every program at once (seen live with a Mac mini). The wizard, where the person
/// waits for the check anyway, waits that out; the background polls only warm up. False when the name never answered.
pub fn wait_for_name(host: &str, patience: std::time::Duration) -> bool {
    use std::net::ToSocketAddrs;
    let name = host.rsplit('@').next().unwrap_or(host).trim_end_matches('.');
    if !name.to_ascii_lowercase().ends_with(".local") {
        return true;
    }
    let deadline = std::time::Instant::now() + patience;
    loop {
        if (name, 22).to_socket_addrs().is_ok_and(|mut found| found.next().is_some()) {
            return true;
        }
        if std::time::Instant::now() + std::time::Duration::from_millis(700) > deadline {
            return false;
        }
        std::thread::sleep(std::time::Duration::from_millis(700));
    }
}

/// `ssh <options> -- <host> <remote command>`. Never a password prompt (`BatchMode`): a computer that needs one, or
/// whose key this computer has not seen, fails with ssh's own words and the person connects once in a terminal.
pub fn ssh_arguments(host: &str, remote: &str, keep_alive: bool) -> Vec<String> {
    ssh_arguments_with(host, remote, keep_alive, None)
}

/// The same with AI Hub Bar's own key: `BatchMode` is spelled out instead, since it would also forbid the one question
/// the app does answer, the key's passphrase (`ssh_setup::app_key::askpass_main`). Only the key signs in, and an unknown
/// host key is refused.
pub fn ssh_arguments_with(host: &str, remote: &str, keep_alive: bool, identity: Option<&std::path::Path>) -> Vec<String> {
    let mut arguments: Vec<String> = ["-T", "-o", "ConnectTimeout=10"].map(str::to_owned).to_vec();
    match identity {
        Some(key) => {
            arguments.extend(["-i".to_owned(), key.to_string_lossy().into_owned()]);
            for option in ["IdentitiesOnly=yes", "PreferredAuthentications=publickey", "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "StrictHostKeyChecking=yes", "NumberOfPasswordPrompts=1"] {
                arguments.extend(["-o".to_owned(), option.to_owned()]);
            }
        }
        None => arguments.extend(["-o", "BatchMode=yes"].map(str::to_owned)),
    }
    if keep_alive {
        arguments.extend(["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2"].map(str::to_owned));
    }
    arguments.extend(["--".to_owned(), host.to_owned(), remote.to_owned()]);
    arguments
}

/// One `ssh` to the end with `input` on its stdin, no console window: (exit code, stdout, stderr). An error when it could
/// not start or ran past `timeout` (then it is killed).
pub fn ssh_run(arguments: &[String], input: &[u8], timeout: std::time::Duration) -> Result<(i32, Vec<u8>, String), String> {
    use std::io::{Read, Write};
    use std::process::Stdio;
    if let Some(host) = arguments.iter().position(|a| a == "--").and_then(|i| arguments.get(i + 1)) {
        warm_up(host);
    }
    let mut command = std::process::Command::new(ssh_program());
    command.args(arguments).envs(crate::ssh_setup::app_key::askpass_environment());
    crate::command::hide_window(&mut command);
    let mut child = command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
    let stdin = child.stdin.take();
    let input = input.to_vec();
    std::thread::spawn(move || {
        if let Some(mut stdin) = stdin {
            let _ = stdin.write_all(&input);
        }
    });
    let reader = |mut pipe: Box<dyn Read + Send>, limit: u64| std::thread::spawn(move || read_limited(&mut pipe, limit));
    let stdout = reader(Box::new(child.stdout.take().ok_or("no stdout")?), OUTPUT_LIMIT);
    let stderr = reader(Box::new(child.stderr.take().ok_or("no stderr")?), ERROR_LIMIT);
    let started = std::time::Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() < timeout => std::thread::sleep(std::time::Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("ssh: timeout".into());
            }
        }
    };
    Ok((status.code().unwrap_or(-1), stdout.join().unwrap_or_default(), String::from_utf8_lossy(&stderr.join().unwrap_or_default()).into_owned()))
}

/// One look at a computer (the helper's `snapshot`): None when it doesn't answer.
pub fn look(machine: &Machine) -> Option<Snapshot> {
    let (code, stdout, _) = ssh_run(&machine.ssh_arguments(&helper("snapshot"), false), b"", std::time::Duration::from_secs(20)).ok()?;
    let stdout = String::from_utf8_lossy(&stdout);
    Snapshot::parse(stdout.lines().last()?).filter(|_| code == 0)
}

/// A background task to a computer, without the app (for `claudepult --mcp`): the run's id, and why it didn't start.
pub fn send_run(texts: &Strings, machine: &Machine, folder: &str, task: &str) -> (String, Option<String>) {
    let id = new_run_id();
    let payload = json!({"args": run_arguments(task, &id)}).to_string();
    let command = helper(&format!("run {id} {} claude", quote(folder)));
    let failure = match ssh_run(&machine.ssh_arguments(&command, false), payload.as_bytes(), std::time::Duration::from_secs(60)) {
        Ok((code, stdout, stderr)) => run_failure(texts, code, &String::from_utf8_lossy(&stdout), &stderr),
        Err(error) => Some(error),
    };
    journal_sent(&id, &machine.title(), folder, task, failure.as_deref());
    (id, failure)
}

/// «Журнал»: a task sent to another computer, or why it did not start there (the Mac's `journalSent`).
pub fn journal_sent(id: &str, computer: &str, folder: &str, task: &str, failure: Option<&str>) {
    use crate::journal::{self, Entry, Kind, Outcome};
    let mut entry = Entry::new().key(journal::session_key(id)).folder(folder).computer(Some(computer)).title(task);
    if let Some(failure) = failure {
        entry = entry.detail(failure).result(Outcome::Failed);
    }
    journal::record(Kind::TaskStarted, entry);
}

/// A computer by what a person or an agent calls it (the Mac's `machine(named:)`): its name, its address or its id, any
/// case; else one word of its name («Air» for «Oleh's MacBook Air») when only one computer has that word.
pub fn machine_named<'a>(query: &str, machines: &'a [Machine]) -> Option<&'a Machine> {
    let query = query.trim().to_lowercase();
    if query.is_empty() {
        return None;
    }
    if let Some(exact) = machines.iter().find(|m| [&m.name, &m.host, &m.id].iter().any(|v| v.to_lowercase() == query)) {
        return Some(exact);
    }
    let owners: Vec<&Machine> = machines.iter().filter(|m| m.name.to_lowercase().split(|c: char| !c.is_alphanumeric()).any(|word| word == query)).collect();
    (owners.len() == 1).then(|| owners[0])
}

/// What `/run …` in Telegram asks for (the Mac's `RunRequest`).
#[derive(Debug, Clone, PartialEq)]
pub enum RunRequest {
    Run { machine_id: String, project: Project, task: String },
    Refused(String),
}

/// `/run <computer> <project> <task>`: a computer by its name, its address or one word of its name, then one of its
/// projects by name, then the task. Names may have spaces; the longest match wins. `projects` — the connected
/// computers' folders, by id.
pub fn run_request(texts: &Strings, text: &str, machines: &[Machine], projects: &std::collections::HashMap<String, Vec<Project>>) -> RunRequest {
    let names = machines.iter().map(Machine::title).collect::<Vec<_>>().join(", ");
    let example = texts.t("Пример: /run Air ClaudePult прогони тесты").to_owned();
    let text = text.trim();
    if text.is_empty() {
        return RunRequest::Refused(if names.is_empty() { example } else { format!("{example}. {}", texts.format("Компьютеры: %@.", &[&names])) });
    }
    // The longest of `candidates` that `text` starts with as whole words, and what is left after it.
    fn prefix<'t>(text: &'t str, candidates: &[&str]) -> Option<(usize, &'t str)> {
        let mut sorted: Vec<&str> = candidates.iter().copied().filter(|c| !c.is_empty()).collect();
        sorted.sort_by_key(|c| std::cmp::Reverse(c.chars().count()));
        for candidate in sorted {
            let Some(head) = text.get(..candidate.len()) else { continue };
            if !head.eq_ignore_ascii_case(candidate) && head.to_lowercase() != candidate.to_lowercase() {
                continue;
            }
            let rest = &text[candidate.len()..];
            if rest.is_empty() || rest.starts_with(char::is_whitespace) {
                return Some((candidate.len(), rest.trim()));
            }
        }
        None
    }
    let mut found: Option<(&Machine, usize, &str)> = None;
    for machine in machines {
        if let Some((length, rest)) = prefix(text, &[&machine.name, &machine.host]) {
            if found.is_none_or(|(_, best, _)| length > best) {
                found = Some((machine, length, rest));
            }
        }
    }
    let word = text.split_whitespace().next().unwrap_or("");
    let (machine, rest) = match found {
        Some((machine, _, rest)) => (machine, rest),
        None => match machine_named(word, machines) {
            Some(owner) => (owner, text[word.len()..].trim()),
            None => return RunRequest::Refused(texts.format("Не нашёл компьютер «%@». Есть: %@.", &[word, &names])),
        },
    };
    let computer = machine.title();
    let Some(list) = projects.get(&machine.id) else { return RunRequest::Refused(texts.format("«%@» сейчас не на связи.", &[&computer])) };
    let project_names: Vec<&str> = list.iter().map(|p| p.name.as_str()).collect();
    let Some((length, task)) = prefix(rest, &project_names) else {
        let word = rest.split_whitespace().next().unwrap_or("");
        return RunRequest::Refused(texts.format("На «%@» нет проекта «%@». Есть: %@. Проект с этого компьютера переносится из «Быстрого запроса».", &[&computer, word, &project_names.join(", ")]));
    };
    let Some(project) = list.iter().find(|p| rest[..length].eq_ignore_ascii_case(&p.name) || rest[..length].to_lowercase() == p.name.to_lowercase()) else {
        return RunRequest::Refused(example);
    };
    if task.is_empty() {
        return RunRequest::Refused(texts.format("Что сделать? %@", &[&example]));
    }
    RunRequest::Run { machine_id: machine.id.clone(), project: project.clone(), task: task.to_owned() }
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

/// A background run's id there (also its Claude session's id): what the helper's `RUN_ID` takes.
pub fn is_valid_run_id(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
}

/// A new run's id, in the shape of a UUID as the Mac makes them (lower case).
pub fn new_run_id() -> String {
    let hex: String = (0..2).map(|_| crate::runs::new_id()).collect::<String>().chars().filter(char::is_ascii_hexdigit).take(32).collect();
    let hex = format!("{hex:0<32}");
    format!("{}-{}-{}-{}-{}", &hex[0..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..32])
}

/// `claude -p` there, as the Mac sends it (`BackgroundPermissions.arguments`): the «код» rules for a Mac or Linux (Bash,
/// no PowerShell), the task as an argument the helper passes on, never through a shell.
pub fn run_arguments(prompt: &str, session_id: &str) -> Vec<String> {
    let settings = crate::runs::settings_json("code", false).to_string();
    ["-p", prompt, "--session-id", session_id, "--output-format", "stream-json", "--verbose", "--permission-mode", "dontAsk", "--permission-prompts", "none", "--settings", &settings]
        .map(str::to_owned)
        .to_vec()
}

/// The helper's answer to `run`, in words: None when it started.
pub fn run_failure(texts: &Strings, exit_code: i32, stdout: &str, stderr: &str) -> Option<String> {
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<Value>(line).ok());
    if exit_code == 0 && reply.as_ref().and_then(|r| r.get("ok")).and_then(Value::as_bool) == Some(true) {
        return None;
    }
    if let Some(error) = reply.as_ref().and_then(|r| r.get("error")).and_then(Value::as_str) {
        if error == "claude not found" {
            return Some(texts.t("Claude Code на том компьютере не найден.").to_owned());
        }
        return Some(texts.format("Задача не запустилась: %@", &[error]));
    }
    if is_missing_helper(stderr) {
        return Some(texts.t("Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.").to_owned());
    }
    Some(reason(stderr, exit_code))
}

/// «Разрешить фоновые задачи…» (the Mac's `allowBackgroundScript`): `claude setup-token` there (the sign-in in that
/// computer's browser), then the person pastes the token it shows and the helper keeps it there only (`save-token`).
/// This computer never sees it. Claude's screen leaves the terminal in bracketed paste: switched off, and the markers
/// dropped from what was read all the same; only the first copy of a pasted-twice token is kept.
pub fn allow_background_script(texts: &Strings) -> String {
    // In single quotes for the shell there: a straight quote in a translation would end them.
    let note = |key: &str| format!("'{}'", texts.t(key).replace('\'', "’"));
    let ask = note("AI Hub Bar: скопируйте токен, который показал Claude, вставьте его сюда и нажмите Enter. Он останется только на этом компьютере.");
    let done = note("Готово: фоновые задачи на этом компьютере разрешены. Окно можно закрыть.");
    let failed = note("Токен не подошёл: нажмите «Разрешить фоновые задачи…» ещё раз.");
    format!(
        "claude setup-token; printf '\\033[?2004l'; echo; echo {ask}; IFS= read -r token; \
         while IFS= read -r -t 1 more; do token=\"$token$more\"; done; \
         if printf '%s\\n' \"$token\" | tr -d ' \\r\\033' | sed -e 's/\\[20[01]~//g' -e 's/\\(.\\)sk-ant-.*/\\1/' \
         | python3 ~/{HELPER_PATH} save-token >/dev/null; \
         then echo; echo {done}; else echo; echo {failed}; fi"
    )
}

/// The state of a background run there.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RunState {
    Running,
    Succeeded,
    Failed,
    Stopped,
}

/// A background task sent there (the helper's `runs`, the Mac's `RemoteSnapshot.Run`). Its texts are untrusted: shown,
/// never run.
#[derive(Debug, Clone, PartialEq)]
pub struct RemoteRun {
    pub id: String,
    pub folder: String,
    pub branch: Option<String>,
    /// Seconds since 1970.
    pub started: Option<f64>,
    pub finished: Option<f64>,
    pub state: RunState,
    /// The agent's last answer, 400 characters at most.
    pub summary: Option<String>,
    pub cost: Option<f64>,
    pub log_size: u64,
    /// What it was asked: one line, 200 characters at most.
    pub task: Option<String>,
    /// Its worktree there is gone: nothing left to fetch.
    pub tidied: bool,
    /// It changed something never fetched; its worktree goes at `expires`.
    pub pending: bool,
    pub expires: Option<f64>,
    /// The folder it worked in while it is there: its session resumes there.
    pub workdir: Option<String>,
}

impl RemoteRun {
    pub fn project(&self) -> String {
        self.folder.trim_end_matches('/').rsplit('/').next().filter(|name| !name.is_empty()).unwrap_or(&self.folder).to_owned()
    }

    fn parse(value: &Value) -> Option<RemoteRun> {
        let id = value.get("id")?.as_str().filter(|id| is_valid_run_id(id))?.to_owned();
        let text = |key: &str| value.get(key).and_then(Value::as_str).map(str::to_owned);
        let number = |key: &str| value.get(key).and_then(Value::as_f64);
        let flag = |key: &str| value.get(key).and_then(Value::as_bool) == Some(true);
        Some(RemoteRun {
            id,
            folder: text("folder")?,
            // The helper names a run's branch itself. «Забрать ветку» writes a branch of this name into the project
            // here, so no other name is taken from that computer: `main` would replace the person's own branch.
            branch: text("branch").filter(|branch| is_valid_branch(branch)),
            started: number("started"),
            finished: number("finished"),
            state: match value.get("state").and_then(Value::as_str) {
                Some("running") => RunState::Running,
                Some("succeeded") => RunState::Succeeded,
                Some("stopped") => RunState::Stopped,
                _ => RunState::Failed,
            },
            summary: text("summary").map(|s| s.chars().take(400).collect()),
            cost: number("cost"),
            log_size: value.get("log_size").and_then(Value::as_u64).unwrap_or(0),
            task: text("task").map(|t| t.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(200).collect()),
            tidied: flag("tidied"),
            pending: flag("pending"),
            expires: number("expires"),
            workdir: text("workdir").filter(|folder| folder.starts_with('/')),
        })
    }
}

/// The helper's refusal of `send-branch` or `tidy-run`, in words (the Mac's `sendBranchFailure`).
pub fn send_branch_failure(texts: &Strings, exit_code: i32, stdout: &str, stderr: &str) -> String {
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<Value>(line).ok());
    let field = |key: &str| reply.as_ref().and_then(|r| r.get(key)).and_then(Value::as_str);
    match field("error") {
        Some("running") => texts.t("Задача ещё идёт: ветку можно забрать, когда она закончится.").to_owned(),
        Some("nothing new") => texts.t("Задача ничего не изменила — забирать нечего.").to_owned(),
        Some("no branch" | "no run") => texts.t("У этой задачи нет ветки там: она шла не в репозитории git, или ветку уже убрали.").to_owned(),
        Some("commit failed") => texts.format("Не удалось закоммитить то, что задача оставила там%@", &[&field("detail").map(|d| format!(": {d}")).unwrap_or_default()]),
        Some(error) => texts.format("Ветка не забрана: %@", &[error]),
        None if is_missing_helper(stderr) => texts.t("Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.").to_owned(),
        None => reason(stderr, exit_code),
    }
}

/// What the helper said to `clone` / `receive-bundle` (the Mac's `TransferReply`).
#[derive(Debug, Clone, PartialEq)]
pub enum TransferReply {
    /// The folder there; whether it came as this computer's bundle.
    Done(String, bool),
    /// A folder of that name is there already: nothing is brought over it.
    Exists(String),
    /// That computer can't read the project's remote (private, no sign-in there): the bundle goes instead.
    NoAccess,
    Failed(String),
}

pub fn transfer_reply(texts: &Strings, exit_code: i32, stdout: &str, stderr: &str) -> TransferReply {
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<Value>(line).ok());
    let field = |key: &str| reply.as_ref().and_then(|r| r.get(key)).and_then(Value::as_str);
    if exit_code == 0 && reply.as_ref().and_then(|r| r.get("ok")).and_then(Value::as_bool) == Some(true) {
        if let Some(folder) = field("folder") {
            return TransferReply::Done(folder.to_owned(), field("via") == Some("bundle"));
        }
    }
    match field("error") {
        Some("exists") => TransferReply::Exists(field("folder").unwrap_or_default().to_owned()),
        Some("no access") => TransferReply::NoAccess,
        Some("too big") => TransferReply::Failed(texts.t("Проект больше 4 ГБ — так его не перенести.").to_owned()),
        Some("clone failed") => TransferReply::Failed(texts.format("Не удалось развернуть проект там%@", &[&field("detail").map(|d| format!(": {d}")).unwrap_or_default()])),
        Some(error) => TransferReply::Failed(texts.format("Проект не перенесён: %@", &[error])),
        None if is_missing_helper(stderr) => TransferReply::Failed(texts.t("Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.").to_owned()),
        None => TransferReply::Failed(reason(stderr, exit_code)),
    }
}

/// The remote the helper may clone from: the usual https / ssh shapes only (no local paths, no options).
pub fn cloneable_url(url: &str) -> Option<String> {
    let url = url.trim();
    let shape = ["https://", "ssh://", "git@"].iter().any(|start| url.starts_with(start));
    let chars = url.chars().all(|c| c.is_ascii_alphanumeric() || "._~:/@%+-".contains(c));
    (shape && chars && url.len() > 6).then(|| url.to_owned())
}

/// What a project there needs before work (the helper's `inspect`, the Mac's `ProjectNeeds`): install steps its files
/// call for, tools it uses, node's version. Shown with «Установить»; nothing runs by itself.
#[derive(Debug, Clone, Default, PartialEq, Deserialize, Serialize)]
pub struct ProjectNeeds {
    #[serde(default)]
    pub steps: Vec<NeedStep>,
    #[serde(default)]
    pub tools: Vec<NeedTool>,
    #[serde(default)]
    pub node: Option<NeedNode>,
}

#[derive(Debug, Clone, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NeedStep {
    pub key: String,
    pub kind: String,
    /// The folder inside the project, "" for its root.
    #[serde(default)]
    pub dir: String,
    /// The file that calls for it: package-lock.json, Podfile…
    pub why: String,
    pub command: String,
    pub tool: String,
    #[serde(alias = "tool_found", default)]
    pub tool_found: bool,
    #[serde(default)]
    pub install: String,
    #[serde(default)]
    pub done: bool,
}

#[derive(Debug, Clone, PartialEq, Deserialize, Serialize)]
pub struct NeedTool {
    pub name: String,
    #[serde(default)]
    pub why: String,
    #[serde(default)]
    pub found: bool,
    #[serde(default)]
    pub install: String,
}

#[derive(Debug, Clone, PartialEq, Deserialize, Serialize)]
pub struct NeedNode {
    pub want: String,
    pub have: Option<String>,
}

impl ProjectNeeds {
    pub fn parse(stdout: &str) -> Option<ProjectNeeds> {
        serde_json::from_str(stdout.lines().last()?).ok()
    }

    pub fn pending(&self) -> Vec<&NeedStep> {
        self.steps.iter().filter(|step| !step.done).collect()
    }

    pub fn missing_tools(&self) -> Vec<&NeedTool> {
        self.tools.iter().filter(|tool| !tool.found).collect()
    }

    /// The project asks for another major version of node than the one there.
    pub fn node_mismatch(&self) -> bool {
        self.node.as_ref().is_some_and(|node| node.have.as_deref() != Some(node.want.as_str()))
    }

    pub fn is_empty(&self) -> bool {
        self.pending().is_empty() && self.missing_tools().is_empty() && !self.node_mismatch()
    }
}

/// The helper's answer to `prepare`, in words: None when the step went through (the Mac's `prepareFailure`).
pub fn prepare_failure(texts: &Strings, exit_code: i32, stdout: &str, stderr: &str) -> Option<String> {
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<Value>(line).ok());
    let field = |key: &str| reply.as_ref().and_then(|r| r.get(key)).and_then(Value::as_str);
    if exit_code == 0 && reply.as_ref().and_then(|r| r.get("ok")).and_then(Value::as_bool) == Some(true) {
        return None;
    }
    let tail = field("tail").map(|tail| {
        let lines: Vec<&str> = tail.lines().collect();
        lines[lines.len().saturating_sub(3)..].join("\n")
    });
    Some(match field("error") {
        Some("no tool") => texts.format("Там нет %@: %@", &[field("tool").unwrap_or_default(), field("install").unwrap_or_default()]),
        Some("timed out") => texts.t("Установка шла дольше 30 минут и остановлена.").to_owned(),
        Some("failed") => texts.t("Установка не прошла").to_owned() + &tail.map(|t| format!(":\n{t}")).unwrap_or_else(|| ".".into()),
        Some(error) => texts.format("Установка не прошла: %@", &[error]),
        None if is_missing_helper(stderr) => texts.t("Помощника AI Hub Bar на том компьютере нет: «Установить» в Настройках.").to_owned(),
        None => reason(stderr, exit_code),
    })
}

/// A file name that looks like configuration or a key (the Mac's `isSecretLike`); folders (ignored as a whole) and
/// examples are not. `path` as git gives it: relative, with `/`.
pub fn is_secret_like(path: &str) -> bool {
    if path.ends_with('/') || path.split('/').count() > 4 {
        return false;
    }
    let lower = path.rsplit('/').next().unwrap_or(path).to_lowercase();
    if [".env.example", ".env.sample", ".env.template", ".env.dist"].contains(&lower.as_str()) {
        return false;
    }
    if lower == ".env" || lower.starts_with(".env.") || lower == ".dev.vars" || lower == ".npmrc" {
        return true;
    }
    if ["googleservice-info.plist", "google-services.json", "credentials.json", "local.properties"].contains(&lower.as_str()) {
        return true;
    }
    if lower.starts_with("secrets.") || lower.ends_with(".secrets") || lower.starts_with("service-account") {
        return true;
    }
    if lower.contains(".local.") || lower.ends_with(".local") {
        return true;
    }
    let extension = lower.rsplit_once('.').map(|(_, e)| e).filter(|_| !lower.starts_with('.') || lower.matches('.').count() > 1).unwrap_or("");
    ["p8", "p12", "pem", "key", "xcconfig", "jks", "keystore"].contains(&extension)
}

/// Ignored files of a project here that look like configuration — what a task there may need but git doesn't carry.
/// Relative paths with `/`, at most 40, each 1 MB at most.
pub fn secret_candidates(git: &std::path::Path, folder: &std::path::Path) -> Vec<String> {
    let mut command = crate::command::command(git);
    command.arg("-C").arg(folder).args(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory"]);
    let Some(output) = crate::command::run(command, std::time::Duration::from_secs(20)).filter(|o| o.ok()) else { return Vec::new() };
    output
        .stdout
        .lines()
        .map(str::trim)
        .filter(|path| is_secret_like(path))
        .filter(|path| std::fs::metadata(folder.join(path)).is_ok_and(|m| m.is_file() && m.len() <= 1_048_576))
        .take(40)
        .map(str::to_owned)
        .collect()
}

/// The helper's answer to `receive-secrets`, in words: None when they were written.
pub fn secrets_failure(texts: &Strings, exit_code: i32, stdout: &str, stderr: &str) -> Option<String> {
    if exit_code == 0 {
        return None;
    }
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<Value>(line).ok());
    let field = |key: &str| reply.as_ref().and_then(|r| r.get(key)).and_then(Value::as_str);
    Some(match field("error") {
        Some("too big") => texts.t("Файлы с настройками больше 5 МБ — не отправлены.").to_owned(),
        Some("bad path") => texts.format("Файл %@ нельзя положить в проект там.", &[field("path").unwrap_or_default()]),
        Some(error) => texts.format("Файлы с настройками не отправлены: %@", &[error]),
        None => reason(stderr, exit_code),
    })
}

/// A run's branch as the helper names it (`aihubbar/<id>`): safe to put into a refspec here.
pub fn is_valid_branch(branch: &str) -> bool {
    branch.strip_prefix("aihubbar/").is_some_and(|id| (1..=64).contains(&id.len()) && id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-'))
}

/// The commits the project here has, newest first (its HEAD and up to 150 refs): the helper packs only what is beyond
/// them.
pub fn known_commits(git: &std::path::Path, folder: &std::path::Path) -> Vec<String> {
    let run = |args: &[&str]| {
        let mut command = crate::command::command(git);
        command.arg("-C").arg(folder).args(args);
        crate::command::run(command, std::time::Duration::from_secs(15)).filter(|o| o.ok()).map(|o| o.stdout).unwrap_or_default()
    };
    let lines = run(&["rev-parse", "HEAD"]) + "\n" + &run(&["for-each-ref", "--sort=-committerdate", "--count=150", "--format=%(objectname)", "refs/heads", "refs/remotes", "refs/tags"]);
    let mut seen = std::collections::HashSet::new();
    lines.lines().map(str::trim).filter(|l| l.len() == 40 && l.chars().all(|c| c.is_ascii_hexdigit()) && seen.insert(l.to_owned())).map(str::to_owned).collect()
}

/// A day before a run's untaken changes are tidied away there: its notification (the Mac's `RemoteRunMessage.expiring`).
pub fn expiry_message(texts: &Strings, run: &RemoteRun, computer: &str) -> (String, String) {
    let title = texts.format("Завтра на «%@» уберётся задача: %@", &[computer, &run.project()]);
    let mut body = texts.t("Её изменения так и не забрали. Если они нужны — «Забрать ветку» в строке задачи.").to_owned();
    if let Some(task) = &run.task {
        body += &format!("\n{task}");
    }
    (title, body)
}

/// A finished run's notification: its title, its text, and the same for Telegram (the Mac's `RemoteRunMessage`).
pub fn run_message(texts: &Strings, run: &RemoteRun, computer: &str) -> (String, String, String) {
    let project = run.project();
    let title = match run.state {
        RunState::Succeeded => texts.format("Готово на «%@»: %@", &[computer, &project]),
        RunState::Stopped => texts.format("Остановлено на «%@»: %@", &[computer, &project]),
        RunState::Failed | RunState::Running => texts.format("Ошибка на «%@»: %@", &[computer, &project]),
    };
    let body = [run.summary.as_deref(), run.task.as_deref()].into_iter().flatten().map(str::trim).find(|t| !t.is_empty()).unwrap_or("").to_owned();
    let escape = crate::telegram::escape;
    let html = [Some(format!("<b>{}</b>", escape(&title))), run.task.as_ref().map(|t| format!("<i>{}</i>", escape(t))), run.summary.as_ref().map(|s| escape(s))]
        .into_iter()
        .flatten()
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    (title, body, html)
}

/// The Python program `ssh <host> python3 -` reads: the hook and the helper as data, then the helper's `install`, which
/// answers with one JSON line. The Mac's `RemoteScript.bootstrap`, with the same events and timeouts.
pub fn bootstrap() -> String {
    bootstrap_with_key(None)
}

/// With AI Hub Bar's public key (the wizard's login): the helper lets it in there for its `gate` only.
pub fn bootstrap_with_key(key: Option<&str>) -> String {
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
    let mut payload = payload;
    if let Some(key) = key {
        payload["key"] = json!(key);
    }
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

impl Project {
    /// The home folder, which the helper lists last as `~`: no repository, so a task there gets no worktree and may
    /// edit everything in it. Picked in the app only, never by MCP `run_task` or Telegram `/run`.
    pub fn is_home(&self) -> bool {
        self.name == "~"
    }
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
    pub runs: Vec<RemoteRun>,
    /// That computer's own id (format 16): its AI Hub Bar's `computer`, else one its helper keeps — the phone sees it
    /// as the same computer whether paired with it or through this one. None from an older helper; only a UUID.
    pub computer: Option<String>,
}

/// The most sessions, requests or runs taken from one snapshot: far above a real computer's, and a broken or hostile
/// helper can't fill this one's memory.
const LIST_LIMIT: usize = 200;

/// What is read of one ssh's output: a git bundle fits (the helper's own limit is 4 GiB), an endless stream doesn't.
pub const OUTPUT_LIMIT: u64 = 4 * 1024 * 1024 * 1024 + 1024;
/// Error text and one line of the `watch` stream.
pub const ERROR_LIMIT: u64 = 1024 * 1024;
pub const LINE_LIMIT: u64 = 8 * 1024 * 1024;

/// At most `limit` bytes of `pipe`; the rest is read and dropped, so the program there is never left blocked.
pub fn read_limited(pipe: &mut dyn std::io::Read, limit: u64) -> Vec<u8> {
    use std::io::Read;
    let mut bytes = Vec::new();
    let _ = (&mut *pipe).take(limit).read_to_end(&mut bytes);
    let _ = std::io::copy(pipe, &mut std::io::sink());
    bytes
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
            .take(LIST_LIMIT)
            .collect();
        let requests = list("requests")
            .into_iter()
            .filter_map(|record| serde_json::from_value::<Request>(record).ok())
            .filter(|request| approvals::is_valid_id(&request.id))
            // As this computer's hook shows a request (its helper's hook already cut it, « […]» included).
            .map(|request| Request { summary: approvals::shown(&request.summary, 210), ..request })
            .take(LIST_LIMIT)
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
        let runs = list("runs").iter().filter_map(RemoteRun::parse).take(LIST_LIMIT).collect();
        let computer = value.get("computer").and_then(Value::as_str).filter(|id| crate::mobile::identity::is_uuid(id)).map(str::to_owned);
        Some(Snapshot { format, sessions, requests, projects, agents, runs, computer })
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
    fn a_snapshot_names_its_computer_only_by_a_uuid() {
        let id = "C0FFEE00-0000-4000-8000-000000000001";
        let with = Snapshot::parse(&format!(r#"{{"format":16,"computer":"{id}","sessions":[],"requests":[],"projects":[],"agents":{{}},"runs":[]}}"#)).unwrap();
        assert_eq!(with.computer.as_deref(), Some(id));
        let odd = Snapshot::parse(r#"{"format":16,"computer":"../x","sessions":[]}"#).unwrap();
        assert_eq!(odd.computer, None);
        let older = Snapshot::parse(r#"{"format":15,"sessions":[]}"#).unwrap();
        assert_eq!(older.computer, None);
    }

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
            ["-T", "-o", "ConnectTimeout=10", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2", "--", "mini", "python3 .aihubbar/remote.py watch --approvals"]
        );
        assert_eq!(ssh_arguments("mini", "python3 -", false).len(), 8);
        let keyed = ssh_arguments_with("mini", "python3 .aihubbar/remote.py check", false, Some(std::path::Path::new(r"C:\k\id_ed25519")));
        assert!(!keyed.contains(&"BatchMode=yes".to_owned()));
        for option in ["IdentitiesOnly=yes", "PasswordAuthentication=no", "StrictHostKeyChecking=yes"] {
            assert!(keyed.contains(&option.to_owned()), "{option}");
        }
        assert_eq!(&keyed[3..5], &["-i".to_owned(), r"C:\k\id_ed25519".to_owned()]);
        assert!(bootstrap_with_key(Some("ssh-ed25519 AAAA aihubbar-key:pc-1")).len() > bootstrap().len());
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
        assert!(settings.contains("aihubbar-hook") && settings.contains("\"opus\""), "{settings}");
        // Python on Windows writes text with CRLF; the computers it is for are Macs and Linux.
        assert_eq!(std::fs::read_to_string(home.join(HELPER_PATH)).unwrap().replace("\r\n", "\n"), HELPER);
        let line = run(&[&home.join(HELPER_PATH).to_string_lossy(), "snapshot"], "");
        let snapshot = Snapshot::parse(line.trim()).expect(&line);
        assert_eq!(snapshot.format, FORMAT);
        assert!(snapshot.sessions.is_empty());
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn runs() {
        let line = r#"{"format": 15, "sessions": [], "requests": [], "runs": [
            {"id": "4f1c-aa", "folder": "/Users/o/Projects/Shop/", "state": "succeeded", "started": 10.5, "finished": 70, "summary": "Done.", "cost": 0.42, "log_size": 900, "task": "fix\n  the   header", "pending": true, "expires": 99, "workdir": "/Users/o/Projects/Shop/.claude/worktrees/x"},
            {"id": "b", "folder": "/x", "state": "weird", "workdir": "relative"},
            {"id": "../c", "folder": "/x"}, {"id": "d"}]}"#;
        let snapshot = Snapshot::parse(&line.replace('\n', " ")).unwrap();
        assert_eq!(snapshot.runs.len(), 2);
        let run = &snapshot.runs[0];
        assert_eq!((run.project().as_str(), run.state, run.log_size, run.task.as_deref()), ("Shop", RunState::Succeeded, 900, Some("fix the header")));
        assert!(run.pending && !run.tidied);
        assert_eq!(snapshot.runs[1].state, RunState::Failed, "an unknown state is a failure");
        assert_eq!(snapshot.runs[1].workdir, None);
        let texts = Strings::default();
        let (title, body, html) = run_message(&texts, run, "Air");
        assert_eq!(title, "Готово на «Air»: Shop");
        assert_eq!(body, "Done.");
        assert_eq!(html, "<b>Готово на «Air»: Shop</b>\n<i>fix the header</i>\nDone.");
    }

    #[test]
    fn sending_a_run() {
        let id = new_run_id();
        assert!(is_valid_run_id(&id) && id.len() == 36 && id.matches('-').count() == 4, "{id}");
        assert_ne!(id, new_run_id());
        let args = run_arguments("fix \"it\"", &id);
        assert_eq!(&args[..4], ["-p", "fix \"it\"", "--session-id", id.as_str()]);
        assert_eq!(args.iter().position(|a| a == "dontAsk"), Some(8));
        let settings: Value = serde_json::from_str(args.last().unwrap()).unwrap();
        let allow = settings["permissions"]["allow"].as_array().unwrap();
        assert!(allow.iter().any(|r| r == "Bash(git status)") && !allow.iter().any(|r| r.as_str().unwrap().starts_with("PowerShell")));
        // Only flags the helper accepts.
        let known = ["-p", "--session-id", "--output-format", "--verbose", "--permission-mode", "--permission-prompts", "--settings", "--model"];
        assert!(args.iter().filter(|a| a.starts_with('-')).all(|a| known.contains(&a.as_str())));
        let texts = Strings::default();
        assert_eq!(run_failure(&texts, 0, "{\"ok\": true, \"pid\": 5}", ""), None);
        assert_eq!(run_failure(&texts, 2, "{\"error\": \"claude not found\"}", "").unwrap(), "Claude Code на том компьютере не найден.");
        assert_eq!(run_failure(&texts, 2, "{\"error\": \"bad arguments\"}", "").unwrap(), "Задача не запустилась: bad arguments");
        assert!(run_failure(&texts, 2, "", "python3: can't open file '/h/.aihubbar/remote.py'").unwrap().contains("«Установить»"));
        assert_eq!(run_failure(&texts, 255, "", "ssh: connect to host x port 22: Connection refused").unwrap(), "connect to host x port 22: Connection refused");
        let script = allow_background_script(&texts);
        assert!(script.starts_with("claude setup-token; printf '\\033[?2004l';"), "{script}");
        assert!(script.contains("| python3 ~/.aihubbar/remote.py save-token >/dev/null;"), "{script}");
        assert!(script.contains("; echo 'AI Hub Bar: ") && script.contains("else echo; echo 'Токен не подошёл"), "{script}");
    }

    #[test]
    fn fetching_a_branch() {
        let texts = Strings::default();
        let says = |stdout: &str| send_branch_failure(&texts, 2, stdout, "");
        assert!(says("{\"error\": \"running\"}").starts_with("Задача ещё идёт"));
        assert!(says("{\"error\": \"nothing new\"}").starts_with("Задача ничего не изменила"));
        assert!(says("{\"error\": \"no run\"}").starts_with("У этой задачи нет ветки"));
        assert_eq!(says("{\"error\": \"commit failed\", \"detail\": \"no identity\"}"), "Не удалось закоммитить то, что задача оставила там: no identity");
        assert_eq!(says("{\"error\": \"disk\"}"), "Ветка не забрана: disk");
        assert_eq!(send_branch_failure(&texts, 255, "", "ssh: Connection timed out"), "Connection timed out");
        for good in ["aihubbar/4f1c2a3b", "aihubbar/4F1C-2a3b"] {
            assert!(is_valid_branch(good), "{good}");
        }
        // Only the helper's own names: «Забрать ветку» must never write over a branch of the person's.
        for bad in ["", "main", "feature/x-1.2", "aihubbar/", "aihubbar/a/b", "aihubbar/a..b", "aihubbar/*", "refs/heads/aihubbar/a", "-x", "a..b", "a b", "a:b", "+a", "a/", "/a", ".a", "a~1", "a^"] {
            assert!(!is_valid_branch(bad), "{bad}");
        }
    }

    /// A real repository here: its HEAD first, each commit once.
    #[test]
    fn known_commits_of_a_repository() {
        let Some(git) = crate::command::find("git") else { return };
        let repo = std::env::temp_dir().join(format!("claudepult-known-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&repo);
        std::fs::create_dir_all(&repo).unwrap();
        let run = |args: &[&str]| {
            let mut command = crate::command::command(&git);
            command.arg("-C").arg(&repo).args(args);
            assert!(crate::command::run(command, std::time::Duration::from_secs(30)).unwrap().ok(), "{args:?}");
        };
        run(&["init", "-q"]);
        run(&["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "one"]);
        run(&["tag", "v1"]);
        let commits = known_commits(&git, &repo);
        assert_eq!(commits.len(), 1, "{commits:?}");
        assert_eq!(commits[0].len(), 40);
        assert!(known_commits(&git, &repo.join("missing")).is_empty());
        let _ = std::fs::remove_dir_all(&repo);
    }

    #[test]
    fn transfers() {
        let texts = Strings::default();
        let says = |code: i32, stdout: &str| transfer_reply(&texts, code, stdout, "");
        assert_eq!(says(0, "{\"ok\": true, \"folder\": \"/home/o/Projects/Shop\", \"via\": \"bundle\"}"), TransferReply::Done("/home/o/Projects/Shop".into(), true));
        assert_eq!(says(0, "{\"ok\": true, \"folder\": \"/h/P/Shop\"}"), TransferReply::Done("/h/P/Shop".into(), false));
        assert_eq!(says(5, "{\"error\": \"exists\", \"folder\": \"/h/P/Shop\"}"), TransferReply::Exists("/h/P/Shop".into()));
        assert_eq!(says(5, "{\"error\": \"no access\"}"), TransferReply::NoAccess);
        assert_eq!(says(6, "{\"error\": \"clone failed\", \"detail\": \"x\"}"), TransferReply::Failed("Не удалось развернуть проект там: x".into()));
        assert_eq!(says(2, "{\"error\": \"bad arguments\"}"), TransferReply::Failed("Проект не перенесён: bad arguments".into()));
        assert!(matches!(transfer_reply(&texts, 255, "", "ssh: no route"), TransferReply::Failed(t) if t == "no route"));
        assert_eq!(cloneable_url(" https://github.com/o/shop.git\n").as_deref(), Some("https://github.com/o/shop.git"));
        assert_eq!(cloneable_url("git@github.com:o/shop.git").as_deref(), Some("git@github.com:o/shop.git"));
        for bad in ["C:\\P\\shop", "/home/o/shop", "file:///x", "https://x y", "--upload-pack=x", "ext::sh -c x"] {
            assert_eq!(cloneable_url(bad), None, "{bad}");
        }
    }

    #[test]
    fn project_needs() {
        let line = r#"{"ok": true, "steps": [{"key": "npm:", "kind": "npm", "dir": "", "why": "package-lock.json", "command": "npm ci", "tool": "npm", "tool_found": true, "install": "brew install node", "done": false}, {"key": "pod:ios", "kind": "pod", "dir": "ios", "why": "Podfile", "command": "pod install", "tool": "pod", "tool_found": false, "install": "brew install cocoapods", "done": false}, {"key": "go:", "kind": "go", "dir": "", "why": "go.mod", "command": "go mod download", "tool": "go", "tool_found": true, "install": "", "done": true}], "tools": [{"name": "Xcode", "why": ".", "found": false, "install": "App Store"}, {"name": "xcodegen", "why": "project.yml", "found": true, "install": "brew install xcodegen"}], "node": {"want": "20", "have": "18"}}"#;
        let needs = ProjectNeeds::parse(&format!("noise\n{line}")).unwrap();
        assert_eq!(needs.pending().iter().map(|s| s.key.as_str()).collect::<Vec<_>>(), ["npm:", "pod:ios"]);
        assert!(needs.pending()[0].tool_found && !needs.pending()[1].tool_found);
        assert_eq!(needs.missing_tools().len(), 1);
        assert!(needs.node_mismatch() && !needs.is_empty());
        let fine = ProjectNeeds::parse(r#"{"ok": true, "steps": [], "tools": [], "node": {"want": "20", "have": "20"}}"#).unwrap();
        assert!(fine.is_empty());
        let texts = Strings::default();
        assert_eq!(prepare_failure(&texts, 0, "{\"ok\": true, \"tail\": \"added 3 packages\"}", ""), None);
        assert_eq!(prepare_failure(&texts, 4, "{\"error\": \"no tool\", \"tool\": \"pod\", \"install\": \"brew install cocoapods\"}", "").unwrap(), "Там нет pod: brew install cocoapods");
        assert_eq!(prepare_failure(&texts, 6, "{\"error\": \"failed\", \"tail\": \"a\\nb\\nc\\nd\"}", "").unwrap(), "Установка не прошла:\nb\nc\nd");
        assert_eq!(prepare_failure(&texts, 6, "{\"error\": \"failed\"}", "").unwrap(), "Установка не прошла.");
        assert!(prepare_failure(&texts, 6, "{\"error\": \"timed out\"}", "").unwrap().contains("30"));
    }

    #[test]
    fn configuration_files() {
        for yes in [".env", ".env.production", "web/.env.local", ".dev.vars", ".npmrc", "ios/GoogleService-Info.plist", "android/app/google-services.json", "secrets.json", "app.secrets", "service-account-prod.json", "config.local.yml", "AuthKey_X.p8", "certs/dev.pem", "Signing.xcconfig", "release.keystore"] {
            assert!(is_secret_like(yes), "{yes}");
        }
        for no in [".env.example", ".env.sample", "node_modules/", "a/b/c/d/.env", "README.md", "package.json", "src/key.ts", ".gitignore"] {
            assert!(!is_secret_like(no), "{no}");
        }
        let texts = Strings::default();
        assert_eq!(secrets_failure(&texts, 0, "{\"ok\": true, \"written\": 2}", ""), None);
        assert_eq!(secrets_failure(&texts, 7, "{\"error\": \"too big\"}", "").unwrap(), "Файлы с настройками больше 5 МБ — не отправлены.");
        assert_eq!(secrets_failure(&texts, 2, "{\"error\": \"bad path\", \"path\": \"../x\"}", "").unwrap(), "Файл ../x нельзя положить в проект там.");
        assert_eq!(secrets_failure(&texts, 255, "", "ssh: refused").unwrap(), "refused");
    }

    /// A real repository here: ignored configuration files are offered, examples, tracked files and big ones aren't.
    #[test]
    fn configuration_files_of_a_repository() {
        let Some(git) = crate::command::find("git") else { return };
        let repo = std::env::temp_dir().join(format!("claudepult-secrets-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&repo);
        std::fs::create_dir_all(repo.join("ios")).unwrap();
        let mut command = crate::command::command(&git);
        command.arg("-C").arg(&repo).args(["init", "-q"]);
        assert!(crate::command::run(command, std::time::Duration::from_secs(30)).unwrap().ok());
        std::fs::write(repo.join(".gitignore"), ".env*\nios/GoogleService-Info.plist\nbig.pem\nnode_modules/\n").unwrap();
        for (name, size) in [(".env", 10), (".env.example", 10), ("ios/GoogleService-Info.plist", 10), ("big.pem", 2_000_000)] {
            std::fs::write(repo.join(name), vec![b'x'; size]).unwrap();
        }
        std::fs::create_dir_all(repo.join("node_modules")).unwrap();
        std::fs::write(repo.join("node_modules").join("a.key"), "x").unwrap();
        let mut found = secret_candidates(&git, &repo);
        found.sort();
        assert_eq!(found, [".env", "ios/GoogleService-Info.plist"]);
        let _ = std::fs::remove_dir_all(&repo);
    }

    #[test]
    fn machines_by_name() {
        let machine = |id: &str, name: &str, host: &str| Machine { id: id.into(), name: name.into(), host: host.into(), ..Machine::new() };
        let list = [machine("1", "Oleh's MacBook Air", "oleh@air.local"), machine("2", "Mac mini", "mini"), machine("3", "Build Mac", "build")];
        assert_eq!(machine_named("mac mini", &list).map(|m| m.id.as_str()), Some("2"));
        assert_eq!(machine_named("oleh@air.local", &list).map(|m| m.id.as_str()), Some("1"));
        assert_eq!(machine_named("Air", &list).map(|m| m.id.as_str()), Some("1"), "one word of one name");
        assert_eq!(machine_named("mac", &list), None, "two computers have it");
        assert_eq!(machine_named("", &list), None);

        let texts = Strings::default();
        let project = |name: &str| Project { path: format!("/Users/o/Projects/{name}"), name: name.into() };
        let projects: std::collections::HashMap<String, Vec<Project>> =
            [("1".to_owned(), vec![project("Claude Pult"), project("Claude"), project("Shop")]), ("3".to_owned(), vec![project("api")])].into();
        let ran = |text: &str| run_request(&texts, text, &list, &projects);
        assert_eq!(ran("Air Claude Pult run the tests"), RunRequest::Run { machine_id: "1".into(), project: project("Claude Pult"), task: "run the tests".into() }, "the longest project name wins");
        assert_eq!(ran("Oleh's MacBook Air shop fix it"), RunRequest::Run { machine_id: "1".into(), project: project("Shop"), task: "fix it".into() });
        assert!(matches!(ran(""), RunRequest::Refused(t) if t.contains("Компьютеры: Oleh's MacBook Air, Mac mini, Build Mac.")));
        assert!(matches!(ran("Pixel api x"), RunRequest::Refused(t) if t.starts_with("Не нашёл компьютер «Pixel»")));
        assert!(matches!(ran("mini api x"), RunRequest::Refused(t) if t == "«Mac mini» сейчас не на связи."));
        assert!(matches!(ran("build web x"), RunRequest::Refused(t) if t.starts_with("На «Build Mac» нет проекта «web». Есть: api.")));
        assert!(matches!(ran("build api"), RunRequest::Refused(t) if t.starts_with("Что сделать?")));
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
