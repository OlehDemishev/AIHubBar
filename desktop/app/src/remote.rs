//! «Сессии на других компьютерах» (beta), the Mac's `RemoteMachines`: one `ssh` per computer runs the helper's
//! `watch --approvals` there, and its lines become sessions and permission requests in the panel beside this computer's.
//! A lost connection is tried again by itself (15 s, 30 s, then every minute); what that computer showed goes from the
//! panel meanwhile, so nothing stale can be answered. «Установить» puts the Mac's own hook and helper there.

use crate::{strings, AppState};
use chrono::Utc;
use claudepult_core::approvals::{self, Request};
use claudepult_core::discovery;
use claudepult_core::i18n::Strings;
use claudepult_core::remote::{self, Machine, SetupResult, Snapshot};
use claudepult_core::sessions::{self, Session, State};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Read};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};
use tauri_plugin_notification::NotificationExt;

#[derive(Debug, Clone, PartialEq)]
pub enum FetchState {
    Fetching,
    /// The branch and the project here it came into.
    Done(String, String),
    Failed(String),
}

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
    /// Folders this app brought to a computer in this run («machine» → folders): a task may go there before the
    /// helper lists them (it reads the folders once a minute).
    brought: HashMap<String, HashSet<String>>,
    /// What «Забрать ветку» did, per «machine/run»: shown under the run's row.
    fetched: HashMap<String, FetchState>,
    /// The state each run there was last seen in («machine/run»): a run seen running and now over is announced.
    run_states: HashMap<String, remote::RunState>,
    /// Sessions there already told that their context is nearly full («machine/session»).
    context_notified: HashSet<String>,
    /// «Агент мог застрять» for the sessions there; an agent busy with a command of its own (the helper's `busy`) is not
    /// quiet, however long.
    stuck: claudepult_core::stuck::StuckWatch,
    generation: u64,
}

#[derive(Clone, Default)]
pub struct Remote {
    inner: Arc<Mutex<Inner>>,
}

pub(crate) fn machines(app: &AppHandle) -> Vec<Machine> {
    app.state::<AppState>().settings.lock().unwrap().remote_machines.clone()
}

/// A computer to act on: only with a host ssh can't read as an option or shell syntax (one typed into `settings.json`
/// or brought by a settings file is not checked anywhere else).
fn machine(app: &AppHandle, id: &str) -> Option<Machine> {
    machines(app).into_iter().find(|m| m.id == id && remote::is_valid_host(&m.host))
}

/// `ssh` with no console window.
fn ssh(arguments: &[String]) -> Command {
    if let Some(host) = arguments.iter().position(|a| a == "--").and_then(|i| arguments.get(i + 1)) {
        remote::warm_up(host);
    }
    let mut command = Command::new(remote::ssh_program());
    command.args(arguments).envs(claudepult_core::ssh_setup::app_key::askpass_environment());
    claudepult_core::command::hide_window(&mut command);
    command
}

/// One `ssh` to the end, with `input` on its stdin: (exit code, stdout, stderr). None when it could not start or ran
/// past `timeout` (then it is killed).
fn run_ssh(arguments: &[String], input: &str, timeout: Duration) -> Result<(i32, String, String), String> {
    let (code, stdout, stderr) = run_ssh_bytes(arguments, input.as_bytes(), timeout)?;
    Ok((code, String::from_utf8_lossy(&stdout).into_owned(), stderr))
}

/// The same with stdout as bytes: a git bundle.
fn run_ssh_bytes(arguments: &[String], input: &[u8], timeout: Duration) -> Result<(i32, Vec<u8>, String), String> {
    remote::ssh_run(arguments, input, timeout)
}

impl Remote {
    pub fn start(&self, app: AppHandle) {
        let this = self.clone();
        std::thread::spawn(move || {
            for tick in 0u64.. {
                this.sync(&app);
                // Quiet is a matter of time, not of a new line: looked at every few seconds, as for this computer.
                if tick % 3 == 0 {
                    this.announce_stuck(&app);
                }
                std::thread::sleep(Duration::from_secs(1));
            }
        });
    }

    /// «Агент мог застрять» for sessions there, and once per session «Контекст почти заполнен».
    fn announce_stuck(&self, app: &AppHandle) {
        let list = machines(app);
        let shown = self.shown(&list);
        if shown.is_empty() && self.inner.lock().unwrap().context_notified.is_empty() {
            return;
        }
        let texts = strings(app);
        let sessions: Vec<(Session, State)> = shown.iter().map(|(_, session, state, _)| (session.clone(), *state)).collect();
        let alerts = self.inner.lock().unwrap().stuck.evaluate(&sessions, Utc::now());
        for alert in alerts {
            let Some((machine, session, _, entry)) = shown.iter().find(|(_, s, _, _)| s.id == alert.session_id) else { continue };
            if entry.busy == Some(true) && matches!(alert.reason, claudepult_core::stuck::Reason::Quiet { .. }) {
                continue;
            }
            eprintln!("remote session {} on {} may be stuck", session.id, machine.host);
            let title = format!("{} · {}", claudepult_core::stuck::title(&texts, session), machine.title());
            let _ = app.notification().builder().title(title).body(claudepult_core::stuck::body(&texts, &alert.reason)).show();
        }
        let mut told = Vec::new();
        {
            let mut inner = self.inner.lock().unwrap();
            for (machine, session, state, entry) in &shown {
                let key = format!("{}/{}", machine.id, session.id);
                let full = *state != State::Ended && entry.context.is_some_and(|part| part >= claudepult_core::token_usage::CONTEXT_NOTIFY_AT);
                if full && inner.context_notified.insert(key) {
                    told.push((machine.title(), session.display_project(), entry.context.unwrap_or_default()));
                }
            }
            inner.context_notified.retain(|key| shown.iter().any(|(m, s, _, _)| key == &format!("{}/{}", m.id, s.id)));
        }
        for (computer, project, context) in told {
            let percent = ((context * 100.0).round() as i64).to_string();
            let _ = app
                .notification()
                .builder()
                .title(texts.format("Контекст почти заполнен — %@", &[&format!("{project} · {computer}")]))
                .body(texts.format("≈ %lld %%: скоро Claude сожмёт историю. Если задача большая — лучше начать новую сессию с кратким итогом.", &[&percent]))
                .show();
        }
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
        let arguments = machine.ssh_arguments(&remote::helper("watch --approvals"), true);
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
        let errors = std::thread::spawn(move || String::from_utf8_lossy(&remote::read_limited(&mut stderr, remote::ERROR_LIMIT)).into_owned());
        let (this, app, id) = (self.clone(), app.clone(), machine.id.clone());
        std::thread::spawn(move || {
            // Line by line, none longer than `LINE_LIMIT`: a longer one ends the stream (the next sync starts it anew).
            let mut reader = BufReader::new(stdout);
            let mut bytes = Vec::new();
            loop {
                bytes.clear();
                match (&mut reader).take(remote::LINE_LIMIT).read_until(b'\n', &mut bytes) {
                    Ok(0) | Err(_) => break,
                    Ok(_) if !bytes.ends_with(b"\n") && bytes.len() as u64 == remote::LINE_LIMIT => {
                        let _ = child.lock().unwrap().kill();
                        break;
                    }
                    Ok(_) => {
                        let line = String::from_utf8_lossy(&bytes);
                        this.received(&app, &id, generation, line.trim_end_matches(['\r', '\n']));
                    }
                }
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
        if snapshot.format != remote::FORMAT && machine(app, id).is_some_and(|m| m.uses_app_key) {
            // AI Hub Bar's key cannot replace the helper (its gate runs only the helper): the wizard's login does.
            stop(&mut inner, id);
            inner.links.insert(id.to_owned(), Link::NeedsSetup);
            drop(inner);
            self.changed(app);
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
        let reported = snapshot.computer.clone();
        let linked = inner.links.insert(id.to_owned(), Link::Connected) != Some(Link::Connected);
        let fresh = inner.snapshots.get(id) != Some(&snapshot);
        if fresh {
            inner.snapshots.insert(id.to_owned(), snapshot);
        }
        let runs = inner.snapshots.get(id).map(|s| s.runs.clone()).unwrap_or_default();
        drop(inner);
        if let Some(reported) = reported {
            let known = app.state::<AppState>().settings.lock().unwrap().remote_computer_ids.get(id) == Some(&reported);
            if !known {
                crate::save(app, |settings| {
                    let machines: Vec<String> = settings.remote_machines.iter().map(|m| m.id.clone()).collect();
                    settings.remote_computer_ids.retain(|machine, _| machines.contains(machine));
                    settings.remote_computer_ids.insert(id.to_owned(), reported.clone());
                });
            }
        }
        self.announce_runs(app, id, &runs);
        if fresh {
            self.announce(app);
        }
        if linked || fresh {
            self.changed(app);
        }
    }

    /// Once per run: seen running and now over, or found over within ten minutes (AI Hub Bar started meanwhile). A
    /// notification and, when Telegram has background results on, a message there.
    fn announce_runs(&self, app: &AppHandle, machine_id: &str, runs: &[remote::RemoteRun]) {
        let Some(machine) = machine(app, machine_id) else { return };
        let announced = app.state::<AppState>().settings.lock().unwrap().remote_runs_announced.clone();
        let now = Utc::now().timestamp() as f64;
        let warned = app.state::<AppState>().settings.lock().unwrap().remote_runs_expiry_warned.clone();
        // A day before its untaken changes are tidied away there: once.
        let expiring: Vec<&remote::RemoteRun> = runs
            .iter()
            .filter(|run| run.pending && run.expires.is_some_and(|at| at - now < 86400.0) && !warned.contains(&format!("{machine_id}/{}", run.id)))
            .collect();
        if !expiring.is_empty() {
            crate::save(app, |settings| {
                settings.remote_runs_expiry_warned.extend(expiring.iter().map(|run| format!("{machine_id}/{}", run.id)));
                let excess = settings.remote_runs_expiry_warned.len().saturating_sub(300);
                settings.remote_runs_expiry_warned.drain(..excess);
            });
            let texts = strings(app);
            for run in expiring {
                let (title, body) = remote::expiry_message(&texts, run, &machine.title());
                let _ = app.notification().builder().title(&title).body(&body).show();
                crate::telegram::notify(app, "bg", format!("<b>{}</b>\n{}", claudepult_core::telegram::escape(&title), claudepult_core::telegram::escape(&body)));
            }
        }
        let mut new = Vec::new();
        {
            let mut inner = self.inner.lock().unwrap();
            for run in runs {
                let key = format!("{machine_id}/{}", run.id);
                let before = inner.run_states.insert(key.clone(), run.state);
                if run.state == remote::RunState::Running || announced.contains(&key) || new.contains(&key) {
                    continue;
                }
                let recent = run.finished.is_some_and(|at| now - at < 600.0);
                if before == Some(remote::RunState::Running) || (before.is_none() && recent) {
                    new.push(key);
                }
            }
        }
        if new.is_empty() {
            return;
        }
        crate::save(app, |settings| {
            settings.remote_runs_announced.extend(new.iter().cloned());
            let excess = settings.remote_runs_announced.len().saturating_sub(300);
            settings.remote_runs_announced.drain(..excess);
        });
        let texts = strings(app);
        for run in runs.iter().filter(|run| new.contains(&format!("{machine_id}/{}", run.id))) {
            let (title, body, html) = remote::run_message(&texts, run, &machine.title());
            eprintln!("remote run {} on {} is over", run.id, machine.host);
            {
                use claudepult_core::journal::{self, Entry, Kind, Origin, Outcome};
                let mut entry = Entry::new().by(Origin::APP).key(journal::session_key(&run.id)).project(run.project()).computer(Some(&machine.title()));
                if let Some(task) = &run.task {
                    entry = entry.title(task.clone());
                }
                let result = match run.state {
                    remote::RunState::Running => None,
                    remote::RunState::Succeeded => Some(Outcome::Succeeded),
                    remote::RunState::Failed => Some(Outcome::Failed),
                    remote::RunState::Stopped => Some(Outcome::Stopped),
                };
                if let Some(result) = result {
                    entry = entry.result(result);
                }
                journal::record(Kind::TaskFinished, entry);
            }
            let _ = app.notification().builder().title(title).body(body).show();
            crate::telegram::notify(app, "bg", html);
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
            approvals::journal_asked(request, Some(&computer));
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
            // A computer reached with AI Hub Bar's key is set up again through the wizard's login: the key's gate runs
            // only the helper, not a new one.
            if !remote::is_valid_host(&machine.host) || machine.uses_app_key || !inner.setting_up.insert(id.clone()) {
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

    /// The link's state and ssh's words for the wizard: `connected`, `offline`, `needsSetup`, `connecting`.
    pub fn link_of(&self, id: &str) -> Option<(&'static str, Option<String>)> {
        let inner = self.inner.lock().unwrap();
        inner.links.get(id).map(|link| (link.key(), if let Link::Offline(reason) = link { Some(reason.clone()) } else { None }))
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
        let (code, _, stderr) = run_ssh(&machine.ssh_arguments(&command, false), "", Duration::from_secs(20))?;
        if code != 0 {
            return Err(remote::reason(&stderr, code));
        }
        Ok(())
    }

    /// The connected computers with somewhere to start an agent, in the order of Settings.
    pub fn startable(&self, list: &[Machine]) -> Vec<StartRow> {
        let inner = self.inner.lock().unwrap();
        list.iter()
            .enumerate()
            .filter_map(|(index, machine)| {
                let snapshot = inner.snapshots.get(&machine.id)?;
                let agents: Vec<&'static str> = remote::STARTABLE.into_iter().filter(|agent| if *agent == "claude" { snapshot.agents.claude } else { snapshot.agents.codex }).collect();
                (machine.is_on && inner.links.get(&machine.id) == Some(&Link::Connected) && !snapshot.projects.is_empty() && !agents.is_empty()).then(|| StartRow {
                    machine_id: machine.id.clone(),
                    title: machine.title(),
                    color: color_index(machine, index),
                    projects: snapshot.projects.clone(),
                    agents,
                    background: snapshot.agents.background,
                })
            })
            .collect()
    }

    /// What that computer showed last, while it is connected.
    /// Whether the computer answers now.
    pub fn connected(&self, machine_id: &str) -> bool {
        self.inner.lock().unwrap().links.get(machine_id) == Some(&Link::Connected)
    }

    pub fn snapshot(&self, machine_id: &str) -> Option<Snapshot> {
        self.inner.lock().unwrap().snapshots.get(machine_id).cloned()
    }

    /// The runs there, in the order the helper gave them.
    pub fn runs(&self, machine_id: &str) -> Vec<remote::RemoteRun> {
        self.inner.lock().unwrap().snapshots.get(machine_id).map(|s| s.runs.clone()).unwrap_or_default()
    }

    pub fn fetch_state(&self, machine_id: &str, run_id: &str) -> Option<FetchState> {
        self.inner.lock().unwrap().fetched.get(&format!("{machine_id}/{run_id}")).cloned()
    }

    fn set_fetch_state(&self, app: &AppHandle, machine_id: &str, run_id: &str, state: FetchState) {
        self.inner.lock().unwrap().fetched.insert(format!("{machine_id}/{run_id}"), state);
        let _ = app.emit("sessions-changed", ());
    }

    /// Whether Claude Code can run unattended there; None while it is not connected.
    pub fn background(&self, machine_id: &str) -> Option<bool> {
        let inner = self.inner.lock().unwrap();
        (inner.links.get(machine_id) == Some(&Link::Connected)).then(|| inner.snapshots.get(machine_id).map(|s| s.agents.background)).flatten()
    }

    /// The folder is one that computer offered: nothing else goes into the command there.
    fn offers(&self, machine_id: &str, folder: &str) -> bool {
        let inner = self.inner.lock().unwrap();
        inner.snapshots.get(machine_id).is_some_and(|snapshot| snapshot.projects.iter().any(|project| project.path == folder))
            || inner.brought.get(machine_id).is_some_and(|folders| folders.contains(folder))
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

/// «Новая сессия на другом компьютере»: a computer, its folders and the agents it has.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StartRow {
    machine_id: String,
    title: String,
    color: usize,
    projects: Vec<remote::Project>,
    agents: Vec<&'static str>,
    /// Claude Code can run unattended there: background tasks can go to it.
    background: bool,
}

/// The Mac's six computer colours (`MachineColor`): the one picked on the Mac, else by its place in Settings.
pub const COLORS: usize = 6;

pub fn color_index(machine: &Machine, place: usize) -> usize {
    match machine.color {
        Some(picked) => picked.rem_euclid(COLORS as i64) as usize,
        None => place % COLORS,
    }
}

#[tauri::command]
pub fn remote_startable(app: AppHandle) -> Vec<StartRow> {
    app.state::<Remote>().startable(&machines(&app))
}

/// A new agent there: a terminal here opens `ssh -t` in the folder and starts it in the person's login shell there (so
/// it is found on the PATH their own terminal has), after unlocking a Mac's login keychain if it is locked.
#[tauri::command]
pub fn remote_start(app: AppHandle, machine_id: String, folder: String, agent: String) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).filter(|m| remote::is_valid_host(&m.host)).ok_or("unknown computer")?;
    if !remote::STARTABLE.contains(&agent.as_str()) || !app.state::<Remote>().offers(&machine_id, &folder) {
        return Err("not offered".into());
    }
    eprintln!("start {agent} on {}", machine.host);
    let target = remote::terminal_remote(&folder, Some(&remote::with_keychain(&texts, &agent)));
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    {
        remote::warm_up(&machine.host);
        claudepult_core::launch::open_in_terminal(&home, &remote::ssh_program(), &["-t", "--", &machine.host, &target])
    }
        .map_err(|e| texts.format("Не удалось открыть Терминал: %@", &[&e]))
}

// MARK: - Settings

/// One of the helper's short commands over ssh: (exit code, stdout, stderr).
fn helper_call(machine: &Machine, command: &str, input: &str, timeout: Duration) -> Result<(i32, String, String), String> {
    run_ssh(&machine.ssh_arguments(&remote::helper(command), false), input, timeout)
}

/// A terminal here with `ssh -t` there, in `folder`, running `command` through the login shell.
fn open_there(texts: &Strings, machine: &Machine, folder: &str, command: Option<&str>) -> Result<(), String> {
    let home = dirs::home_dir().unwrap_or_else(std::env::temp_dir);
    let target = remote::terminal_remote(folder, command);
    {
        remote::warm_up(&machine.host);
        claudepult_core::launch::open_in_terminal(&home, &remote::ssh_program(), &["-t", "--", &machine.host, &target])
    }
        .map_err(|e| texts.format("Не удалось открыть Терминал: %@", &[&e]))
}

/// A background task there (SPEC-remote-tasks stage 1): `claude -p` in a folder that computer offered, with the Mac's
/// background rules; the run's id is also its session's id. The answer to show, or why it didn't start.
#[tauri::command(async)]
pub fn remote_send_task(app: AppHandle, machine_id: String, folder: String, task: String) -> Result<String, String> {
    send_task(&app, &machine_id, &folder, &task).map(|(_, message)| message)
}

/// The task sent: its run's id and what to say, or why it didn't start.
pub(crate) fn send_task(app: &AppHandle, machine_id: &str, folder: &str, task: &str) -> Result<(String, String), String> {
    let (app, machine_id, folder) = (app.clone(), machine_id.to_owned(), folder.to_owned());
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).filter(|m| remote::is_valid_host(&m.host)).ok_or_else(|| texts.t("Этого компьютера больше нет в списке.").to_owned())?;
    let remote_state = app.state::<Remote>();
    if !remote_state.offers(&machine_id, &folder) {
        return Err("not offered".into());
    }
    let project = remote::Project { name: folder.trim_end_matches('/').rsplit('/').next().unwrap_or(&folder).to_owned(), path: folder.clone() };
    if remote_state.background(&machine_id) != Some(true) {
        return Err(texts.format("На «%@» фоновые задачи ещё не разрешены: нужен вход Claude для работы без окна.", &[&machine.title()]));
    }
    let task = task.trim();
    if task.is_empty() {
        return Err("empty task".into());
    }
    let id = remote::new_run_id();
    let payload = serde_json::json!({"args": remote::run_arguments(task, &id)}).to_string();
    let (code, stdout, stderr) = helper_call(&machine, &format!("run {id} {} claude", remote::quote(&folder)), &payload, Duration::from_secs(60))?;
    let failure = remote::run_failure(&texts, code, &stdout, &stderr);
    remote::journal_sent(&id, &machine.title(), &folder, task, failure.as_deref());
    if let Some(failure) = failure {
        eprintln!("background task on {} did not start: {failure}", machine.host);
        return Err(failure);
    }
    eprintln!("background task {id} sent to {}", machine.host);
    remote_state.sync(&app);
    let message = "🚀 ".to_owned() + &texts.format("Задача ушла на «%@», проект %@. Итог придёт, когда она закончится.", &[&machine.title(), &project.name]);
    Ok((id, message))
}

/// Brings a project of this computer to another one (SPEC-remote-tasks stage 2): cloned there from its remote when that
/// computer can read it, else from a git bundle of its commits (every branch and tag) streamed over ssh, into
/// `~/Projects/<name>` there and never over a folder that is there. The folder there, or why not.
#[tauri::command(async)]
pub fn remote_bring_project(app: AppHandle, machine_id: String, project: String) -> Result<String, String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).filter(|m| remote::is_valid_host(&m.host)).ok_or_else(|| texts.t("Этого компьютера больше нет в списке.").to_owned())?;
    // Only this computer's own projects, as the list offers them.
    let local = app.state::<crate::projects::Projects>().candidates().into_iter().find(|c| c.path == project).ok_or("not a project here")?;
    let folder = std::path::PathBuf::from(&local.path);
    let name = local.name.clone();
    let git = claudepult_core::command::find("git").ok_or("git")?;
    let git_run = |args: &[&str], timeout: u64| {
        let mut command = claudepult_core::command::command(&git);
        command.arg("-C").arg(&folder).args(args);
        claudepult_core::command::run(command, Duration::from_secs(timeout))
    };
    if !git_run(&["rev-parse", "--verify", "-q", "HEAD"], 10).is_some_and(|o| o.ok()) {
        return Err(texts.format("«%@» — не репозиторий git с коммитами: перенести можно только такой.", &[&name]));
    }
    let url = git_run(&["remote", "get-url", "origin"], 10).filter(|o| o.ok()).and_then(|o| remote::cloneable_url(&o.stdout));
    let ask = |command: &str, input: &[u8]| match run_ssh_bytes(&machine.ssh_arguments(&remote::helper(command), false), input, Duration::from_secs(1800)) {
        Ok((code, stdout, stderr)) => remote::transfer_reply(&texts, code, &String::from_utf8_lossy(&stdout), &stderr),
        Err(error) => remote::TransferReply::Failed(error),
    };
    let finish = |reply: remote::TransferReply| -> Option<Result<String, String>> {
        match reply {
            remote::TransferReply::Done(there, bundle) => {
                eprintln!("project {name} brought to {} {}", machine.host, if bundle { "from this computer" } else { "from its remote" });
                let remote_state = app.state::<Remote>();
                remote_state.inner.lock().unwrap().brought.entry(machine_id.clone()).or_default().insert(there.clone());
                Some(Ok(there))
            }
            remote::TransferReply::Exists(there) => Some(Err(texts.format("На «%@» уже есть папка %@ — поверх неё проект не переносится.", &[&machine.title(), &there]))),
            remote::TransferReply::NoAccess => None,
            remote::TransferReply::Failed(why) => Some(Err(why)),
        }
    };
    if let Some(url) = &url {
        let reply = ask(&format!("clone {}", remote::quote(&name)), serde_json::json!({"url": url}).to_string().as_bytes());
        // Can't read it there, or the clone broke: this computer sends the commits itself.
        if !matches!(reply, remote::TransferReply::Failed(_)) {
            if let Some(done) = finish(reply) {
                return done;
            }
        }
    }
    let bundle = std::env::temp_dir().join(format!("aihubbar-{}.bundle", remote::new_run_id()));
    let made = git_run(&["bundle", "create", "-q", &bundle.to_string_lossy(), "HEAD", "--branches", "--tags"], 600);
    let data = std::fs::read(&bundle);
    let _ = std::fs::remove_file(&bundle);
    let data = match (made, data) {
        (Some(out), Ok(data)) if out.ok() && !data.is_empty() => data,
        _ => return Err(texts.format("Не удалось упаковать проект: %@", &[&name])),
    };
    let command = format!("receive-bundle {}", remote::quote(&name)) + &url.map(|u| format!(" {}", remote::quote(&u))).unwrap_or_default();
    finish(ask(&command, &data)).unwrap_or_else(|| Err(texts.t("Проект не перенесён.").to_owned()))
}

/// What a project there needs, in the panel's words; None when it needs nothing or the computer can't be asked.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NeedsView {
    title: String,
    steps: Vec<NeedRow>,
    /// «Нет Xcode (для .): App Store» and the node line.
    warnings: Vec<String>,
    /// Some step can run: «Установить».
    can_install: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NeedRow {
    key: String,
    command: String,
    /// «по ios/Podfile».
    why: String,
    tool_found: bool,
    /// «нет pod: brew install cocoapods».
    missing: Option<String>,
}

#[tauri::command(async)]
pub fn remote_needs(app: AppHandle, machine_id: String, folder: String) -> Option<NeedsView> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id)?;
    if !app.state::<Remote>().offers(&machine_id, &folder) {
        return None;
    }
    let (code, stdout, _) = helper_call(&machine, &format!("inspect {}", remote::quote(&folder)), "", Duration::from_secs(90)).ok()?;
    let needs = remote::ProjectNeeds::parse(&stdout).filter(|_| code == 0)?;
    if needs.is_empty() {
        return None;
    }
    let mut warnings: Vec<String> = needs.missing_tools().iter().map(|tool| texts.format("Нет %@ (для %@): %@", &[&tool.name, &tool.why, &tool.install])).collect();
    if needs.node_mismatch() {
        if let Some(node) = &needs.node {
            warnings.push(match &node.have {
                Some(have) => texts.format("Проект просит node %@, а там %@.", &[&node.want, have]),
                None => texts.format("Проект просит node %@, а node там нет.", &[&node.want]),
            });
        }
    }
    let pending = needs.pending();
    Some(NeedsView {
        title: texts.format("Перед работой на «%@»", &[&machine.title()]),
        can_install: pending.iter().any(|step| step.tool_found),
        steps: pending
            .iter()
            .map(|step| NeedRow {
                key: step.key.clone(),
                command: step.command.clone(),
                why: texts.format("по %@", &[&if step.dir.is_empty() { step.why.clone() } else { format!("{}/{}", step.dir, step.why) }]),
                tool_found: step.tool_found,
                missing: (!step.tool_found).then(|| texts.format("нет %@: %@", &[&step.tool, &step.install])),
            })
            .collect(),
        warnings,
    })
}

/// One install step there, by its key (only commands from the helper's own table run). Why it didn't go through.
#[tauri::command(async)]
pub fn remote_prepare(app: AppHandle, machine_id: String, folder: String, key: String) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).ok_or_else(|| texts.t("Этого компьютера больше нет в списке.").to_owned())?;
    if !app.state::<Remote>().offers(&machine_id, &folder) || key.len() > 200 {
        return Err("not offered".into());
    }
    let (code, stdout, stderr) = helper_call(&machine, &format!("prepare {} {}", remote::quote(&folder), remote::quote(&key)), "", Duration::from_secs(1900))?;
    match remote::prepare_failure(&texts, code, &stdout, &stderr) {
        Some(failure) => Err(failure),
        None => Ok(()),
    }
}

/// The project here a folder there belongs to: the one being brought, or the one of the same name.
fn local_for(app: &AppHandle, project: &str) -> Option<claudepult_core::quick_prompt::Candidate> {
    let candidates = app.state::<crate::projects::Projects>().candidates();
    let name = project.trim_end_matches(['/', '\\']).rsplit(['/', '\\']).next().unwrap_or(project).to_owned();
    candidates.iter().find(|c| c.path == project).cloned().or_else(|| candidates.into_iter().find(|c| c.name == name))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SecretFiles {
    /// The project here they are read from.
    project: String,
    files: Vec<String>,
    /// Ticked last time for this project and computer.
    ticked: Vec<String>,
}

/// «Файлы с настройками»: what the project here has that git doesn't carry and looks like configuration. `project` is
/// this computer's project, or a folder there (then the project here of the same name).
#[tauri::command(async)]
pub fn remote_secret_files(app: AppHandle, machine_id: String, project: String) -> Option<SecretFiles> {
    let local = local_for(&app, &project)?;
    let git = claudepult_core::command::find("git")?;
    let files = remote::secret_candidates(&git, std::path::Path::new(&local.path));
    if files.is_empty() {
        return None;
    }
    let chosen = app.state::<AppState>().settings.lock().unwrap().remote_secret_choices.get(&format!("{machine_id}|{}", local.path)).cloned().unwrap_or_default();
    Some(SecretFiles { ticked: chosen.into_iter().filter(|f| files.contains(f)).collect(), project: local.path, files })
}

#[tauri::command]
pub fn remote_set_secret_choice(app: AppHandle, machine_id: String, project: String, files: Vec<String>) {
    let key = format!("{machine_id}|{project}");
    crate::save(&app, |settings| {
        if files.is_empty() {
            settings.remote_secret_choices.remove(&key);
        } else {
            let mut files = files;
            files.sort();
            files.dedup();
            settings.remote_secret_choices.insert(key, files);
        }
    });
}

/// Sends the ticked files of the project here into the project there (`receive-secrets`, mode 0600 there). Only files
/// the list offers; why not, when they didn't go.
#[tauri::command(async)]
pub fn remote_send_secrets(app: AppHandle, machine_id: String, project: String, folder: String, files: Vec<String>) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).ok_or_else(|| texts.t("Этого компьютера больше нет в списке.").to_owned())?;
    if !app.state::<Remote>().offers(&machine_id, &folder) {
        return Err("not offered".into());
    }
    let local = local_for(&app, &project).ok_or("not a project here")?;
    let git = claudepult_core::command::find("git").ok_or("git")?;
    let offered = remote::secret_candidates(&git, std::path::Path::new(&local.path));
    let mut items = Vec::new();
    let mut files = files;
    files.sort();
    for path in files.iter().filter(|f| offered.contains(f)) {
        let data = std::fs::read(std::path::Path::new(&local.path).join(path)).map_err(|_| texts.format("Не удалось прочитать %@ здесь.", &[path]))?;
        items.push(serde_json::json!({"path": path, "data": claudepult_core::launch::base64_text(&data)}));
    }
    if items.is_empty() {
        return Ok(());
    }
    let payload = serde_json::json!({"files": items}).to_string();
    let (code, stdout, stderr) = helper_call(&machine, &format!("receive-secrets {}", remote::quote(&folder)), &payload, Duration::from_secs(120))?;
    match remote::secrets_failure(&texts, code, &stdout, &stderr) {
        Some(failure) => Err(failure),
        None => {
            eprintln!("{} configuration file(s) sent to {}", items.len(), machine.host);
            Ok(())
        }
    }
}

/// Whether a project here has changes not in a commit: those stay here (the computer gets the last commit).
#[tauri::command(async)]
pub fn project_uncommitted(app: AppHandle, project: String) -> bool {
    let Some(local) = app.state::<crate::projects::Projects>().candidates().into_iter().find(|c| c.path == project) else { return false };
    let Some(git) = claudepult_core::command::find("git") else { return false };
    let mut command = claudepult_core::command::command(&git);
    command.arg("-C").arg(&local.path).args(["status", "--porcelain"]);
    claudepult_core::command::run(command, Duration::from_secs(10)).is_some_and(|o| o.ok() && !o.stdout.trim().is_empty())
}

/// `/run <computer> <project> <task>` from Telegram (stage 3): the answer for the chat, in words.
pub fn run_from_telegram(app: &AppHandle, text: &str) -> String {
    let texts = strings(app);
    let list: Vec<Machine> = machines(app).into_iter().filter(|m| m.is_on).collect();
    let remote_state = app.state::<Remote>();
    let projects: HashMap<String, Vec<remote::Project>> = {
        let inner = remote_state.inner.lock().unwrap();
        list.iter()
            .filter(|m| inner.links.get(&m.id) == Some(&Link::Connected))
            // Not the home folder: a task there has no worktree and may edit everything in it.
            .filter_map(|m| inner.snapshots.get(&m.id).map(|s| (m.id.clone(), s.projects.iter().filter(|p| !p.is_home()).cloned().collect())))
            .collect()
    };
    let (machine_id, project, task) = match remote::run_request(&texts, text, &list, &projects) {
        remote::RunRequest::Refused(why) => return why,
        remote::RunRequest::Run { machine_id, project, task } => (machine_id, project, task),
    };
    let Some(machine) = list.iter().find(|m| m.id == machine_id) else { return texts.t("Этого компьютера больше нет в списке.").to_owned() };
    let computer = machine.title();
    if remote_state.background(&machine_id) != Some(true) {
        return texts.format("На «%@» фоновые задачи ещё не разрешены: «Разрешить фоновые задачи…» в Настройках.", &[&computer]);
    }
    let (id, failure) = remote::send_run(&texts, machine, &project.path, &task);
    if let Some(failure) = failure {
        eprintln!("background task on {} did not start from Telegram: {failure}", machine.host);
        return texts.format("Не запустилась на «%@»: %@", &[&computer, &failure]);
    }
    eprintln!("background task {id} sent to {} from Telegram", machine.host);
    "🚀 ".to_owned() + &texts.format("Задача ушла на «%@», проект %@. Итог придёт, когда она закончится.", &[&computer, &project.name])
}

/// «Остановить» on a run there.
#[tauri::command(async)]
pub fn remote_stop_run(app: AppHandle, machine_id: String, run_id: String) -> Result<(), String> {
    let machine = machine(&app, &machine_id).ok_or("unknown computer")?;
    if !remote::is_valid_run_id(&run_id) {
        return Err("bad run".into());
    }
    {
        use claudepult_core::journal::{self, Entry, Kind};
        journal::record(Kind::TaskStopAsked, Entry::new().key(journal::session_key(&run_id)).computer(Some(&machine.title())));
    }
    let (code, _, stderr) = helper_call(&machine, &format!("stop {run_id}"), "", Duration::from_secs(20))?;
    if code != 0 {
        return Err(remote::reason(&stderr, code));
    }
    Ok(())
}

/// «Журнал» of a run there: the end of its log (256 KB at most), as readable lines.
#[tauri::command(async)]
pub fn remote_run_log(app: AppHandle, machine_id: String, run_id: String) -> Result<Vec<crate::runs::LogEntry>, String> {
    let machine = machine(&app, &machine_id).ok_or("unknown computer")?;
    let run = app.state::<Remote>().runs(&machine_id).into_iter().find(|r| r.id == run_id).ok_or("unknown run")?;
    Ok(crate::runs::log_entries(&log_text(&machine, &run)?))
}

/// The end of a run's log there (256 KB at most).
fn log_text(machine: &Machine, run: &remote::RemoteRun) -> Result<String, String> {
    let offset = run.log_size.saturating_sub(256 * 1024);
    let (code, stdout, stderr) = helper_call(machine, &format!("run-log {} {offset}", run.id), "", Duration::from_secs(30))?;
    let reply = stdout.lines().last().and_then(|line| serde_json::from_str::<serde_json::Value>(line).ok());
    reply.as_ref().and_then(|r| r.get("text")).and_then(serde_json::Value::as_str).map(str::to_owned).ok_or_else(|| remote::reason(&stderr, code))
}

/// A run's log there as text, for the phone's «Журнал».
pub(crate) fn run_log_text(app: &AppHandle, machine_id: &str, run_id: &str) -> Result<String, String> {
    let machine = machine(app, machine_id).ok_or("unknown computer")?;
    let run = app.state::<Remote>().runs(machine_id).into_iter().find(|r| r.id == run_id).ok_or("unknown run")?;
    log_text(&machine, &run)
}

/// The project here a run's branch can come back to: the one of the same name, when the run is over and its branch
/// is still there.
pub fn local_project(app: &AppHandle, run: &remote::RemoteRun) -> Option<claudepult_core::quick_prompt::Candidate> {
    if run.state == remote::RunState::Running || run.tidied || !run.branch.as_deref().is_some_and(remote::is_valid_branch) {
        return None;
    }
    let name = run.project();
    app.state::<crate::projects::Projects>().candidates().into_iter().find(|project| project.name == name)
}

/// «Забрать ветку»: the run's branch, with what it left uncommitted there, fetched into the project here as a branch of
/// the same name — read, merged or pushed with this computer's own sign-in. The helper packs a git bundle of what this
/// project lacks; the worktree there goes once the branch is here.
#[tauri::command(async)]
pub fn remote_fetch_branch(app: AppHandle, machine_id: String, run_id: String) -> Result<(), String> {
    let texts = strings(&app);
    let remote_state = app.state::<Remote>();
    let machine = machine(&app, &machine_id).ok_or("unknown computer")?;
    let run = remote_state.runs(&machine_id).into_iter().find(|r| r.id == run_id).ok_or("unknown run")?;
    let project = local_project(&app, &run).ok_or("no project here")?;
    let branch = run.branch.clone().unwrap_or_default();
    if remote_state.fetch_state(&machine_id, &run_id) == Some(FetchState::Fetching) {
        return Ok(());
    }
    remote_state.set_fetch_state(&app, &machine_id, &run_id, FetchState::Fetching);
    let git = claudepult_core::command::find("git").ok_or("git")?;
    let folder = std::path::PathBuf::from(&project.path);
    let payload = serde_json::json!({"have": remote::known_commits(&git, &folder)}).to_string();
    let outcome = (|| {
        let (code, bundle, stderr) = run_ssh_bytes(&machine.ssh_arguments(&remote::helper(&format!("send-branch {}", run.id)), false), payload.as_bytes(), Duration::from_secs(900))?;
        if code != 0 || bundle.is_empty() {
            return Err(remote::send_branch_failure(&texts, code, &String::from_utf8_lossy(&bundle), &stderr));
        }
        let file = std::env::temp_dir().join(format!("aihubbar-{}.bundle", remote::new_run_id()));
        std::fs::write(&file, &bundle).map_err(|e| e.to_string())?;
        let mut command = claudepult_core::command::command(&git);
        command.arg("-C").arg(&folder).args(["fetch", "-q"]).arg(&file).arg(format!("+refs/heads/{branch}:refs/heads/{branch}"));
        command.stderr(Stdio::piped());
        let fetched = command.output().map_err(|e| e.to_string());
        let _ = std::fs::remove_file(&file);
        let fetched = fetched?;
        if !fetched.status.success() {
            return Err(texts.format("git fetch здесь не прошёл: %@", &[String::from_utf8_lossy(&fetched.stderr).trim()]));
        }
        Ok(())
    })();
    match outcome {
        Ok(()) => {
            eprintln!("branch {branch} fetched from {} into {}", machine.host, project.name);
            remote_state.set_fetch_state(&app, &machine_id, &run_id, FetchState::Done(branch, project.name));
            // Here now: the worktree there can go.
            let _ = helper_call(&machine, &format!("fetched {}", run.id), "", Duration::from_secs(60));
            Ok(())
        }
        Err(failure) => {
            remote_state.set_fetch_state(&app, &machine_id, &run_id, FetchState::Failed(failure.clone()));
            Err(failure)
        }
    }
}

/// «Убрать с …»: the run's worktree and branch there removed now.
#[tauri::command(async)]
pub fn remote_tidy_run(app: AppHandle, machine_id: String, run_id: String) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).ok_or("unknown computer")?;
    if !remote::is_valid_run_id(&run_id) {
        return Err("bad run".into());
    }
    let (code, stdout, stderr) = helper_call(&machine, &format!("tidy-run {run_id}"), "", Duration::from_secs(120)).map_err(|_| texts.t("Тот компьютер не ответил.").to_owned())?;
    if code != 0 {
        return Err(remote::send_branch_failure(&texts, code, &stdout, &stderr));
    }
    Ok(())
}

/// «Продолжить в Терминале» on a finished run there: its session resumed over ssh in the folder it worked in.
#[tauri::command]
pub fn remote_continue_run(app: AppHandle, machine_id: String, run_id: String) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).filter(|m| remote::is_valid_host(&m.host)).ok_or("unknown computer")?;
    let run = app.state::<Remote>().runs(&machine_id).into_iter().find(|r| r.id == run_id).ok_or("unknown run")?;
    let folder = run.workdir.clone().ok_or("no folder")?;
    open_there(&texts, &machine, &folder, Some(&remote::with_keychain(&texts, &format!("claude --resume {}", remote::quote(&run.id)))))
}

/// «Разрешить фоновые задачи…»: a terminal on that computer runs `claude setup-token` and keeps the token there.
#[tauri::command]
pub fn remote_allow_background(app: AppHandle, machine_id: String) -> Result<(), String> {
    let texts = strings(&app);
    let machine = machine(&app, &machine_id).filter(|m| remote::is_valid_host(&m.host)).ok_or("unknown computer")?;
    open_there(&texts, &machine, "", Some(&remote::allow_background_script(&texts)))
}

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
    /// Reached with AI Hub Bar's key: set up again through the wizard, not «Установить».
    uses_app_key: bool,
    /// Claude Code can run unattended there; None while not connected.
    background: Option<bool>,
}

impl MachineRow {
    pub fn id(&self) -> &str {
        &self.id
    }
    pub fn link(&self) -> Option<&'static str> {
        self.link
    }
    pub fn link_title(&self) -> Option<String> {
        self.link_title.clone()
    }
    pub fn reason(&self) -> Option<String> {
        self.reason.clone()
    }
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
                background: (link == Some(&Link::Connected)).then(|| inner.snapshots.get(&machine.id).map(|s| s.agents.background)).flatten(),
                setting_up: inner.setting_up.contains(&machine.id),
                uses_app_key: machine.uses_app_key,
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

/// «В этой сети» in Settings (the Mac wizard's list): computers that announce SSH and `~/.ssh/config`'s hosts, the
/// added ones left out. A few seconds' look, off the main thread.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Nearby {
    found: Vec<discovery::Found>,
    config_hosts: Vec<String>,
    problem: Option<String>,
}

#[tauri::command]
pub async fn remote_discover(app: AppHandle) -> Nearby {
    let list = machines(&app);
    let look = tauri::async_runtime::spawn_blocking(|| discovery::look(Duration::from_secs(4))).await;
    let (found, problem) = match look {
        Ok(Ok(found)) => (found, None),
        Ok(Err(problem)) => (Vec::new(), Some(problem)),
        Err(error) => (Vec::new(), Some(error.to_string())),
    };
    Nearby {
        found: discovery::unknown(&found, &list),
        config_hosts: discovery::unknown_config_hosts(&discovery::read_config_hosts(), &list),
        problem,
    }
}

/// «В сети есть …» (the Mac's `NewComputerHint`): ninety seconds after the start, at most once a day and only when a
/// computer is added already, twenty seconds' look; a computer that takes SSH and is none of the added ones is named
/// once, ever, in a notification.
pub fn schedule_new_computer_hint(app: AppHandle) {
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_secs(90));
        let now = Utc::now().timestamp();
        let (list, last, shown) = {
            let state = app.state::<AppState>();
            let settings = state.settings.lock().unwrap();
            (settings.remote_machines.clone(), settings.new_computer_hint_at, settings.new_computer_hint_shown.clone())
        };
        if list.is_empty() || now - last < 86_400 {
            return;
        }
        crate::save(&app, |settings| settings.new_computer_hint_at = now);
        let Ok(found) = discovery::look(Duration::from_secs(20)) else { return };
        let Some(new) = discovery::unknown(&found, &list).into_iter().find(|f| !shown.contains(&f.name)) else { return };
        crate::save(&app, |settings| {
            settings.new_computer_hint_shown.push(new.name.clone());
            settings.new_computer_hint_shown.sort();
        });
        eprintln!("A computer in the network not added yet: {}", new.name);
        let texts = strings(&app);
        let title = texts.format("В сети есть «%@»", &[&new.name]);
        let body = texts.t("Его можно добавить в AI Hub Bar: сессии того компьютера появятся в панели, туда можно отправлять задачи.");
        let _ = app.notification().builder().title(&title).body(body).show();
    });
}

/// Gone from the list; what «Установить» put there is removed too when it answers.
#[tauri::command]
pub fn remote_remove(app: AppHandle, id: String) -> Vec<MachineRow> {
    let removed = machine(&app, &id);
    crate::save(&app, |settings| settings.remote_machines.retain(|m| m.id != id));
    app.state::<Remote>().sync(&app);
    if let Some(machine) = removed.filter(|m| remote::is_valid_host(&m.host)) {
        std::thread::spawn(move || {
            // With AI Hub Bar's key, its line in authorized_keys there goes too.
            let token = machine.uses_app_key.then(claudepult_core::ssh_setup::app_key::token).flatten();
            let command = remote::helper(&token.map_or_else(|| "uninstall".to_owned(), |token| format!("uninstall --key {token}")));
            let result = run_ssh(&machine.ssh_arguments(&command, false), "", Duration::from_secs(30));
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
    let target = remote::terminal_remote(&folder, None);
    {
        remote::warm_up(&machine.host);
        claudepult_core::launch::open_in_terminal(&home, &remote::ssh_program(), &["-t", "--", &machine.host, &target])
    }
        .map_err(|e| texts.format("Не удалось открыть Терминал: %@", &[&e]))
}
