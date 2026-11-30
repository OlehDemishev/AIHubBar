//! «Сессии на других компьютерах» (beta), the Mac's `RemoteMachines`: one `ssh` per computer runs the helper's
//! `watch --approvals` there, and its lines become sessions and permission requests in the panel beside this computer's.
//! A lost connection is tried again by itself (15 s, 30 s, then every minute); what that computer showed goes from the
//! panel meanwhile, so nothing stale can be answered. «Установить» puts the Mac's own hook and helper there.

use crate::{strings, AppState};
use chrono::Utc;
use claudepult_core::approvals::{self, Request};
use claudepult_core::i18n::Strings;
use claudepult_core::remote::{self, Machine, SetupResult, Snapshot};
use claudepult_core::sessions::{self, Session, State};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};
use tauri_plugin_notification::NotificationExt;

#[derive(Debug, Clone, PartialEq)]
enum Link {
    Connecting,
    Connected,
    /// ssh's own words: no route, no key, an unknown host.
    Offline(String),
    /// The helper is not there: «Установить» puts it.
    NeedsSetup,
}

impl Link {
    fn key(&self) -> &'static str {
        match self {
            Link::Connecting => "connecting",
            Link::Connected => "connected",
            Link::Offline(_) => "offline",
            Link::NeedsSetup => "needsSetup",
        }
    }

    fn title(&self, texts: &Strings) -> String {
        match self {
            Link::Connecting => texts.t("подключение…"),
            Link::Connected => texts.t("подключено"),
            Link::Offline(_) => texts.t("нет связи"),
            Link::NeedsSetup => texts.t("не установлено"),
        }
        .to_owned()
    }
}

struct Stream {
    child: Arc<Mutex<Child>>,
    /// The host it was started for: a changed address starts it again.
    host: String,
    generation: u64,
}

#[derive(Default)]
struct Inner {
    links: HashMap<String, Link>,
    snapshots: HashMap<String, Snapshot>,
    setup: HashMap<String, SetupResult>,
    setting_up: HashSet<String>,
    streams: HashMap<String, Stream>,
    retry_at: HashMap<String, Instant>,
    failures: HashMap<String, usize>,
    /// Computers whose older helper was already replaced once in this run: no loop if that does not help.
    upgraded: HashSet<String>,
    /// Requests already announced by a notification.
    notified: HashSet<String>,
    generation: u64,
}

#[derive(Clone, Default)]
pub struct Remote {
    inner: Arc<Mutex<Inner>>,
}

fn machines(app: &AppHandle) -> Vec<Machine> {
    app.state::<AppState>().settings.lock().unwrap().remote_machines.clone()
}

fn machine(app: &AppHandle, id: &str) -> Option<Machine> {
    machines(app).into_iter().find(|m| m.id == id)
}

/// `ssh` with no console window.
fn ssh(arguments: &[String]) -> Command {
    let mut command = Command::new(remote::ssh_program());
    command.args(arguments);
    claudepult_core::command::hide_window(&mut command);
    command
}

/// One `ssh` to the end, with `input` on its stdin: (exit code, stdout, stderr). None when it could not start or ran
/// past `timeout` (then it is killed).
fn run_ssh(arguments: &[String], input: &str, timeout: Duration) -> Result<(i32, String, String), String> {
    let mut child = ssh(arguments).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
    let mut stdin = child.stdin.take();
    let input = input.to_owned();
    std::thread::spawn(move || {
        if let Some(stdin) = stdin.as_mut() {
            let _ = stdin.write_all(input.as_bytes());
        }
    });
    let reader = |mut pipe: Box<dyn Read + Send>| {
        std::thread::spawn(move || {
            let mut bytes = Vec::new();
            let _ = pipe.read_to_end(&mut bytes);
            String::from_utf8_lossy(&bytes).into_owned()
        })
    };
    let stdout = reader(Box::new(child.stdout.take().ok_or("no stdout")?));
    let stderr = reader(Box::new(child.stderr.take().ok_or("no stderr")?));
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() < timeout => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("ssh: timeout".into());
            }
        }
    };
    Ok((status.code().unwrap_or(-1), stdout.join().unwrap_or_default(), stderr.join().unwrap_or_default()))
}

impl Remote {
    pub fn start(&self, app: AppHandle) {
        let this = self.clone();
        std::thread::spawn(move || loop {
            this.sync(&app);
            std::thread::sleep(Duration::from_secs(1));
        });
    }

    /// Follows the list in Settings: streams for the computers that are on, none for the rest.
    pub fn sync(&self, app: &AppHandle) {
        let wanted: Vec<Machine> = machines(app).into_iter().filter(|m| m.is_on && remote::is_valid_host(&m.host)).collect();
        let mut connect = Vec::new();
        let mut changed = false;
        {
            let mut inner = self.inner.lock().unwrap();
            let stale: Vec<String> = inner.streams.iter().filter(|(id, stream)| !wanted.iter().any(|m| &m.id == *id && m.host == stream.host)).map(|(id, _)| id.clone()).collect();
            for id in stale {
                changed |= stop(&mut inner, &id);
            }
            let gone: Vec<String> = inner.links.keys().filter(|id| !wanted.iter().any(|m| &m.id == *id)).cloned().collect();
            for id in gone {
                stop(&mut inner, &id);
                inner.links.remove(&id);
                changed = true;
            }
            let now = Instant::now();
            for machine in &wanted {
                let waiting = inner.retry_at.get(&machine.id).is_some_and(|at| *at > now);
                if !inner.streams.contains_key(&machine.id) && !waiting && inner.links.get(&machine.id) != Some(&Link::NeedsSetup) && !inner.setting_up.contains(&machine.id) {
                    inner.retry_at.remove(&machine.id);
                    if inner.links.get(&machine.id) != Some(&Link::Connected) {
                        inner.links.insert(machine.id.clone(), Link::Connecting);
                    }
                    inner.generation += 1;
                    connect.push((machine.clone(), inner.generation));
                    changed = true;
                }
            }
        }
        for (machine, generation) in connect {
            self.connect(app, &machine, generation);
        }
        if changed {
            self.changed(app);
        }
    }

    fn connect(&self, app: &AppHandle, machine: &Machine, generation: u64) {
        let arguments = remote::ssh_arguments(&machine.host, &remote::helper("watch --approvals"), true);
        let spawned = ssh(&arguments).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn();
        let mut child = match spawned {
            Ok(child) => child,
            Err(error) => {
                self.ended(app, &machine.id, generation, -1, &error.to_string());
                return;
            }
        };
        let (Some(stdout), Some(mut stderr)) = (child.stdout.take(), child.stderr.take()) else { return };
        let child = Arc::new(Mutex::new(child));
        self.inner.lock().unwrap().streams.insert(machine.id.clone(), Stream { child: child.clone(), host: machine.host.clone(), generation });
        let errors = std::thread::spawn(move || {
            let mut text = String::new();
            let _ = stderr.read_to_string(&mut text);
            text
        });
        let (this, app, id) = (self.clone(), app.clone(), machine.id.clone());
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                this.received(&app, &id, generation, &line);
            }
            let code = loop {
                // The pipe closed; the process is a moment behind.
                match child.lock().unwrap().try_wait() {
                    Ok(Some(status)) => break status.code().unwrap_or(-1),
                    Ok(None) => {}
                    Err(_) => break -1,
                }
                std::thread::sleep(Duration::from_millis(50));
            };
            this.ended(&app, &id, generation, code, &errors.join().unwrap_or_default());
        });
    }

    fn received(&self, app: &AppHandle, id: &str, generation: u64, line: &str) {
        let Some(snapshot) = Snapshot::parse(line) else { return };
        let mut inner = self.inner.lock().unwrap();
        if inner.streams.get(id).map(|s| s.generation) != Some(generation) {
            return;
        }
        if snapshot.format != remote::FORMAT && !inner.upgraded.contains(id) {
            // An older helper from before an update of AI Hub Bar (here or on a Mac): replaced once, then connected again.
            inner.upgraded.insert(id.to_owned());
            stop(&mut inner, id);
            drop(inner);
            if let Some(machine) = machine(app, id) {
                eprintln!("remote helper on {} is format {}: replaced", machine.host, snapshot.format);
                self.install(app, &machine);
            }
            return;
        }
        inner.failures.insert(id.to_owned(), 0);
        let linked = inner.links.insert(id.to_owned(), Link::Connected) != Some(Link::Connected);
        let fresh = inner.snapshots.get(id) != Some(&snapshot);
        if fresh {
            inner.snapshots.insert(id.to_owned(), snapshot);
        }
        drop(inner);
        if fresh {
            self.announce(app);
        }
        if linked || fresh {
            self.changed(app);
        }
    }

    fn ended(&self, app: &AppHandle, id: &str, generation: u64, code: i32, stderr: &str) {
        let mut inner = self.inner.lock().unwrap();
        if inner.streams.get(id).map(|s| s.generation) != Some(generation) {
            return;
        }
        inner.streams.remove(id);
        inner.snapshots.remove(id);
        if remote::is_missing_helper(stderr) {
            inner.links.insert(id.to_owned(), Link::NeedsSetup);
        } else {
            let reason = remote::reason(stderr, code);
            if inner.links.get(id) != Some(&Link::Offline(reason.clone())) {
                eprintln!("remote computer {id}: {reason}");
            }
            inner.links.insert(id.to_owned(), Link::Offline(reason));
            // 15 s, 30 s, then every minute: a laptop that went to sleep comes back by itself.
            let count = inner.failures.get(id).copied().unwrap_or(0);
            inner.failures.insert(id.to_owned(), count + 1);
            let wait = [15, 30].get(count).copied().unwrap_or(60);
            inner.retry_at.insert(id.to_owned(), Instant::now() + Duration::from_secs(wait));
        }
        drop(inner);
        self.changed(app);
    }

    /// The panel and Settings follow; the tray icon's dot too.
    fn changed(&self, app: &AppHandle) {
        let _ = app.emit("sessions-changed", ());
        let _ = app.emit("remote-changed", ());
        app.state::<crate::sessions::Sessions>().update_attention(app);
    }

    /// One notification per new request, as for this computer's own.
    fn announce(&self, app: &AppHandle) {
        let texts = strings(app);
        let list = machines(app);
        let open: Vec<(String, Request)> = self.open_requests(&list).into_iter().collect();
        let mut inner = self.inner.lock().unwrap();
        for (machine_id, request) in &open {
            if !inner.notified.insert(format!("{machine_id}/{}", request.id)) {
                continue;
            }
            let computer = list.iter().find(|m| &m.id == machine_id).map(Machine::title).unwrap_or_default();
            let place = [Some(computer), request.project.clone().filter(|p| !p.is_empty())].into_iter().flatten().collect::<Vec<_>>().join(" · ");
            let _ = app.notification().builder().title(request.asks_title(&texts)).body(format!("{place} · {}", request.text())).show();
        }
        inner.notified.retain(|key| open.iter().any(|(m, r)| key == &format!("{m}/{}", r.id)));
    }

    /// The sessions to show, computer by computer in the order of Settings: (machine, session, state, entry).
    pub fn shown(&self, list: &[Machine]) -> Vec<(Machine, Session, State, remote::Entry)> {
        let now = Utc::now();
        let inner = self.inner.lock().unwrap();
        let mut found = Vec::new();
        for machine in list {
            let Some(snapshot) = inner.snapshots.get(&machine.id) else { continue };
            let mut shown: Vec<(Session, State)> = snapshot
                .sessions
                .iter()
                .filter(|entry| sessions::is_visible(&entry.session, entry.alive, now))
                .map(|entry| (entry.session.clone(), sessions::effective_state(&entry.session, entry.alive)))
                .collect();
            sessions::sort(&mut shown);
            for (session, state) in shown {
                let Some(entry) = snapshot.sessions.iter().find(|e| e.session.id == session.id) else { continue };
                found.push((machine.clone(), session, state, entry.clone()));
            }
        }
        found
    }

    /// The newest open request of each waiting session, by computer: (machine id, request).
    pub fn open_requests(&self, list: &[Machine]) -> Vec<(String, Request)> {
        let waiting: HashSet<(String, String)> = self.shown(list).into_iter().filter(|(_, _, state, _)| *state == State::Waiting).map(|(m, s, _, _)| (m.id, s.id)).collect();
        let inner = self.inner.lock().unwrap();
        let mut found = Vec::new();
        for machine in list {
            let Some(snapshot) = inner.snapshots.get(&machine.id) else { continue };
            for request in approvals::by_session(snapshot.own_requests()).into_values() {
                if waiting.contains(&(machine.id.clone(), request.session_id.clone())) {
                    found.push((machine.id.clone(), request));
                }
            }
        }
        found
    }

    pub fn any_waiting(&self, app: &AppHandle) -> bool {
        self.shown(&machines(app)).iter().any(|(_, _, state, _)| *state == State::Waiting)
    }

    /// Puts the hook and the helper there (or replaces them), then connects again.
    pub fn install(&self, app: &AppHandle, machine: &Machine) {
        let id = machine.id.clone();
        {
            let mut inner = self.inner.lock().unwrap();
            if !remote::is_valid_host(&machine.host) || !inner.setting_up.insert(id.clone()) {
                return;
            }
            inner.setup.remove(&id);
            stop(&mut inner, &id);
        }
        self.changed(app);
        let (this, app, host) = (self.clone(), app.clone(), machine.host.clone());
        std::thread::spawn(move || {
            let texts = strings(&app);
            let result = match run_ssh(&remote::ssh_arguments(&host, "python3 -", false), &remote::bootstrap(), Duration::from_secs(60)) {
                Ok((code, stdout, stderr)) => remote::setup_result(&texts, code, &stdout, &stderr),
                Err(error) => SetupResult { is_error: true, text: error },
            };
            eprintln!("remote install on {host}: {}", if result.is_error { "failed" } else { "done" });
            {
                let mut inner = this.inner.lock().unwrap();
                inner.setting_up.remove(&id);
                if !result.is_error {
                    inner.links.remove(&id);
                    inner.failures.remove(&id);
                    inner.retry_at.remove(&id);
                }
                inner.setup.insert(id, result);
            }
            this.changed(&app);
            this.sync(&app);
        });
    }

    /// Tries a computer again now: from Settings.
    pub fn reconnect(&self, app: &AppHandle, id: &str) {
        {
            let mut inner = self.inner.lock().unwrap();
            stop(&mut inner, id);
            inner.failures.remove(id);
            inner.links.remove(id);
        }
        self.sync(app);
    }

    /// «Разрешить» / «Отклонить» for a request there. Not delivered, the request stays open there and the agent's own
    /// dialog answers it, as with AI Hub Bar closed.
    pub fn decide(&self, app: &AppHandle, machine_id: &str, request_id: &str, allow: bool) -> Result<(), String> {
        let machine = machine(app, machine_id).ok_or("unknown computer")?;
        if !approvals::is_valid_id(request_id) {
            return Err("bad request".into());
        }
        let command = remote::helper(&format!("decide {request_id} {}", if allow { "allow" } else { "deny" }));
        let (code, _, stderr) = run_ssh(&remote::ssh_arguments(&machine.host, &command, false), "", Duration::from_secs(20))?;
        if code != 0 {
            return Err(remote::reason(&stderr, code));
        }
        Ok(())
    }

    /// The session's folder there, for «Терминал».
    pub fn folder(&self, machine_id: &str, session_id: &str) -> Option<String> {
        let inner = self.inner.lock().unwrap();
        inner.snapshots.get(machine_id)?.sessions.iter().find(|e| e.session.id == session_id).map(|e| e.session.cwd.clone())
    }

    /// On quit: the streams' `ssh` processes go too.
    pub fn stop_all(&self) {
        let mut inner = self.inner.lock().unwrap();
        let ids: Vec<String> = inner.streams.keys().cloned().collect();
        for id in ids {
            stop(&mut inner, &id);
        }
    }
}

/// Ends a computer's stream; true when one was there.
fn stop(inner: &mut Inner, id: &str) -> bool {
    inner.retry_at.remove(id);
    inner.snapshots.remove(id);
    match inner.streams.remove(id) {
        Some(stream) => {
            let _ = stream.child.lock().unwrap().kill();
            true
        }
        None => false,
    }
}

// MARK: - Settings

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MachineRow {
    id: String,
    name: String,
    host: String,
    is_on: bool,
    /// The address as typed is not one `ssh` can take as a plain word.
    bad_host: bool,
    link: Option<&'static str>,
    link_title: Option<String>,
    /// ssh's own words while there is no connection.
    reason: Option<String>,
    setting_up: bool,
    setup: Option<SetupResult>,
}

#[tauri::command]
pub fn remote_view(app: AppHandle) -> Vec<MachineRow> {
    let texts = strings(&app);
    let remote = app.state::<Remote>();
    let inner = remote.inner.lock().unwrap();
    machines(&app)
        .into_iter()
        .map(|machine| {
            let host = machine.host.trim();
            let link = inner.links.get(&machine.id);
            MachineRow {
                bad_host: !host.is_empty() && (!remote::is_valid_host(host) || host != machine.host),
                link: link.map(Link::key),
                link_title: link.map(|l| l.title(&texts)),
                reason: match link {
                    Some(Link::Offline(reason)) => Some(reason.clone()),
                    _ => None,
                },
                setting_up: inner.setting_up.contains(&machine.id),
                setup: inner.setup.get(&machine.id).cloned(),
                id: machine.id,
                name: machine.name,
                host: machine.host,
                is_on: machine.is_on,
            }
        })
        .collect()
}

#[tauri::command]
pub fn remote_add(app: AppHandle) -> Vec<MachineRow> {
    crate::save(&app, |settings| settings.remote_machines.push(Machine::new()));
    remote_view(app)
}

#[tauri::command]
pub fn remote_update(app: AppHandle, id: String, name: String, host: String, is_on: bool) -> Vec<MachineRow> {
    crate::save(&app, |settings| {
        if let Some(machine) = settings.remote_machines.iter_mut().find(|m| m.id == id) {
            machine.name = name;
            machine.host = host;
            machine.is_on = is_on;
        }
    });
    app.state::<Remote>().sync(&app);
    remote_view(app)
}

/// Gone from the list; what «Установить» put there is removed too when it answers.
#[tauri::command]
pub fn remote_remove(app: AppHandle, id: String) -> Vec<MachineRow> {
    let removed = machine(&app, &id);
    crate::save(&app, |settings| settings.remote_machines.retain(|m| m.id != id));
    app.state::<Remote>().sync(&app);
    if let Some(machine) = removed.filter(|m| remote::is_valid_host(&m.host)) {
        std::thread::spawn(move || {
            let result = run_ssh(&remote::ssh_arguments(&machine.host, &remote::helper("uninstall"), false), "", Duration::from_secs(30));
            eprintln!("remote uninstall on {}: {}", machine.host, result.map_or_else(|e| e, |(code, _, _)| format!("exit {code}")));
        });
    }
    remote_view(app)
}

#[tauri::command]
pub fn remote_install(app: AppHandle, id: String) -> Vec<MachineRow> {
    if let Some(machine) = machine(&app, &id) {
        app.state::<Remote>().install(&app, &machine);
    }
    remote_view(app)
}

#[tauri::command]
pub fn remote_reconnect(app: AppHandle, id: String) -> Vec<MachineRow> {
    app.state::<Remote>().reconnect(&app, &id);
    remote_view(app)
}

/// «Терминал» on a session there: an interactive `ssh` into its folder, in a terminal window here.
#[tauri::command]
pub fn remote_terminal(app: AppHandle, machine_id: String, session_id: String) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).filter(|m| remote::is_valid_host(&m.host)).ok_or("unknown computer")?;
    let folder = app.state::<Remote>().folder(&machine_id, &session_id).unwrap_or_default();
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    let target = remote::terminal_remote(&folder);
    claudepult_core::launch::open_in_terminal(&home, &remote::ssh_program(), &["-t", "--", &machine.host, &target])
        .map_err(|e| texts.format("Не удалось открыть Терминал: %@", &[&e]))
}
