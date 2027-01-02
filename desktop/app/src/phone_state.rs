//! The app's side of the phone's hub (the Mac's `MobileAppState`): the state built from this computer's sessions,
//! permission requests, background tasks, limits and free space; patches of what changed; the commands carried out
//! the way «Быстрый запрос», the panel and «Компьютеры» do them — for this computer and the other computers switched
//! on in Settings.

use std::path::Path;
use std::sync::Mutex;

use chrono::{Duration, Utc};
use claudepult_core::mobile::encoding::Out;
use claudepult_core::mobile::hub::HubHandler;
use claudepult_core::mobile::messages::{HubCommand, Message, MessageType, TaskStart};
use claudepult_core::mobile::push::{stuck_push_key, PushBody, PushKind, PushWatch};
use claudepult_core::mobile::state::{self, Collection, Collections, ComputerIds, Limit, Sent};
use claudepult_core::remote::{Machine, RemoteRun, RunState as RemoteRunState};
use claudepult_core::mobile::store::PairingRecord;
use claudepult_core::runs::{EntryKind, RunState};
use claudepult_core::{hooks, paths, session_files, texts, transcript};
use tauri::{AppHandle, Manager};

use crate::limits::Limits;
use crate::remote::Remote;
use crate::runs::Runs;
use crate::strings;

pub struct PhoneState {
    app: AppHandle,
    computer: String,
    name: String,
    sent: Mutex<Sent>,
    pushed: Mutex<PushWatch>,
    /// The conversations read for `session.log`, each read again only as it grows.
    transcripts: Mutex<transcript::Cache>,
}

impl PhoneState {
    pub fn new(app: AppHandle, computer: String, name: String) -> PhoneState {
        PhoneState { app, computer, name, sent: Mutex::default(), pushed: Mutex::default(), transcripts: Mutex::default() }
    }

    /// The other computers the phone sees: those switched on in Settings.
    fn workers(&self) -> Vec<Machine> {
        crate::remote::machines(&self.app).into_iter().filter(|m| m.is_on).collect()
    }

    /// The other computer a run belongs to, when it isn't this computer's.
    fn worker_run(&self, run_id: &str) -> Option<(Machine, RemoteRun)> {
        let remote = self.app.state::<Remote>();
        self.workers().into_iter().find_map(|machine| remote.runs(&machine.id).into_iter().find(|r| r.id == run_id).map(|run| (machine, run)))
    }

    /// The phone's id for each other computer (`ComputerIds`).
    fn ids(&self) -> ComputerIds {
        let machines: Vec<String> = self.workers().into_iter().map(|m| m.id).collect();
        let reported = self.app.state::<crate::AppState>().settings.lock().unwrap().remote_computer_ids.clone();
        ComputerIds::new(&self.computer, &machines, &reported)
    }

    fn collections(&self) -> Collections {
        let app = &self.app;
        let id = self.computer.as_str();
        let ids = self.ids();
        let remote = app.state::<Remote>();
        let all_machines = crate::remote::machines(app);
        let workers = self.workers();
        let remote_shown = remote.shown(&workers);
        let shown = crate::sessions::shown();
        let hosted = app.state::<crate::hosted::Hosted>();
        // (computer, request), this computer's first, oldest first.
        let mut requests: Vec<(String, claudepult_core::approvals::Request)> = crate::sessions::open_requests(&shown).into_values().map(|r| (id.to_owned(), r)).collect();
        requests.extend(remote.open_requests(&workers).into_iter().map(|(machine, r)| (ids.computer(&machine), r)));
        requests.sort_by(|a, b| a.1.created.total_cmp(&b.1.created));
        let runs = app.state::<Runs>().list();
        let running = runs.iter().filter(|r| r.is_running()).count();
        let found = app.state::<crate::services::Agents>().found();
        let has = |agent: &str| found.iter().any(|f| f.id == agent);
        let projects = app.state::<crate::projects::Projects>().candidates();
        let mut computers = vec![(
            id.to_owned(),
            Out::object(vec![
                ("id", Out::str(id)),
                ("name", Out::str(self.name.chars().take(128).collect::<String>())),
                ("color", Out::Integer(0)),
                ("via", Out::str("self")),
                ("online", Out::Bool(true)),
                (
                    "agents",
                    Out::object(vec![
                        ("claude", Out::Bool(claudepult_core::launch::find_claude().is_some())),
                        ("codex", Out::Bool(has("codex"))),
                        ("copilot", Out::Bool(has("copilot"))),
                    ]),
                ),
                ("background_allowed", Out::Bool(true)),
                (
                    "projects",
                    Out::Array(
                        projects
                            .iter()
                            .take(500)
                            .map(|p| Out::object(vec![("key", Out::str(state::project_key(&p.path))), ("name", Out::str(p.name.chars().take(128).collect::<String>()))]))
                            .collect(),
                    ),
                ),
                // This computer is the one answering: «last seen» is now, so it isn't sent (a patch every second).
                ("running_tasks", Out::Integer(running as i64)),
                ("last_seen", Out::Null),
            ]),
        )];
        for (place, machine) in all_machines.iter().enumerate().filter(|(_, m)| m.is_on) {
            let snapshot = remote.snapshot(&machine.id);
            let agents = snapshot.as_ref().map(|s| s.agents.clone());
            let running = remote.runs(&machine.id).iter().filter(|r| r.state == RemoteRunState::Running).count();
            let key = ids.computer(&machine.id);
            computers.push((
                key.clone(),
                Out::object(vec![
                    ("id", Out::str(&key)),
                    ("name", Out::str(machine.title().chars().take(128).collect::<String>())),
                    // The panel's colour for it, after this computer's 0.
                    ("color", Out::Integer(crate::remote::color_index(machine, place) as i64 + 1)),
                    ("via", Out::str("worker")),
                    ("online", Out::Bool(remote.connected(&machine.id))),
                    ("agents", Out::object(vec![("claude", Out::Bool(agents.as_ref().is_some_and(|a| a.claude))), ("codex", Out::Bool(agents.as_ref().is_some_and(|a| a.codex)))])),
                    ("background_allowed", Out::Bool(agents.as_ref().is_some_and(|a| a.background))),
                    (
                        "projects",
                        Out::Array(
                            snapshot
                                .iter()
                                .flat_map(|s| s.projects.iter())
                                .take(500)
                                .map(|p| Out::object(vec![("key", Out::str(state::project_key(&p.path))), ("name", Out::str(p.name.chars().take(128).collect::<String>()))]))
                                .collect(),
                        ),
                    ),
                    ("running_tasks", Out::Integer(running as i64)),
                    ("last_seen", Out::Null),
                ]),
            ));
        }
        let inboxes = app.state::<claudepult_core::inbox::Tokens>();
        let mut sessions: Collection = shown
            .iter()
            .map(|(session, s)| {
                let context = if *s == claudepult_core::sessions::State::Ended { None } else { crate::sessions::context_of(session) };
                (session.id.clone(), state::session(session, *s, context, id, transcript::log_rev(session), hosted.is_hosted(&session.id), inboxes.takes(session, *s, &shown), crate::continue_session::device_can_resume(session, *s, &hosted)))
            })
            .collect();
        // Those closed a while ago stay within reach there (the Mac's `closedItems`).
        let ended = claudepult_core::sessions::State::Ended;
        sessions.extend(crate::sessions::closed().iter().map(|session| {
            (session.id.clone(), state::session(session, ended, None, id, transcript::log_rev(session), hosted.is_hosted(&session.id), false, crate::continue_session::device_can_resume(session, ended, &hosted)))
        }));
        sessions.extend(remote_shown.iter().map(|(machine, session, s, entry)| (session.id.clone(), state::session(session, *s, entry.context, &ids.computer(&machine.id), None, false, false, false))));
        let agent_of = |session_id: &str| {
            let local = shown.iter().find(|(s, _)| s.id == session_id).map(|(s, _)| s.agent.clone());
            let there = || remote_shown.iter().find(|(_, s, _, _)| s.id == session_id).map(|(_, s, _, _)| s.agent.clone());
            state::agent(local.or_else(there).flatten().as_deref())
        };
        let requests = requests
            .iter()
            .map(|(computer, r)| (r.id.clone(), state::request(r, agent_of(&r.session_id), computer, hooks::APPROVAL_WAIT_SECONDS as i64)))
            .collect();
        // Finished tasks for a day, at most 50: this computer's and the other computers'.
        let now = Utc::now();
        let since = now - Duration::days(1);
        let mut run_items: Vec<(i64, String, Out)> = runs
            .iter()
            .filter(|r| r.is_running() || r.finished_at.unwrap_or(r.started_at) > since)
            .map(|r| (r.started_at.timestamp(), r.id.clone(), state::run(r, id, r.usage.as_ref().and_then(|u| u.cost))))
            .collect();
        for machine in &workers {
            for run in remote.runs(&machine.id) {
                let last = run.finished.or(run.started).unwrap_or(now.timestamp() as f64);
                if run.state == RemoteRunState::Running || last > since.timestamp() as f64 {
                    let started = run.started.unwrap_or(now.timestamp() as f64) as i64;
                    run_items.push((started, run.id.clone(), state::remote_run(&run, &ids.computer(&machine.id), now)));
                }
            }
        }
        run_items.sort_by(|a, b| b.0.cmp(&a.0));
        let runs = run_items.into_iter().take(50).map(|(_, id, value)| (id, value)).collect();
        let texts = strings(app);
        let mut limits = Vec::new();
        if let Some(snapshot) = app.state::<Limits>().snapshot() {
            for window in &snapshot.windows {
                let key = format!("claude|{}", window.key);
                let title = texts::window_title(&texts, window);
                limits.push((
                    key.clone(),
                    state::limit(&Limit {
                        id: &key,
                        service: "claude",
                        window: &window.key,
                        title: &title,
                        percent: Some(window.utilization),
                        resets_at: window.resets_at,
                        runs_out_at: None,
                        read_at: Some(snapshot.fetched_at),
                        error: None,
                    }),
                ));
            }
        }
        vec![
            ("computers", computers),
            ("sessions", sessions),
            ("requests", requests),
            ("runs", runs),
            ("limits", limits),
            ("hub", vec![("hub".to_owned(), state::hub(Some(self.app.state::<crate::keep_awake::KeepAwake>().holding()), claudepult_core::resources::system_disk_free(), true))]),
        ]
    }

    /// What is worth a push now, keyed by what it is about (the Mac's `pushCandidates`): an open permission request, a
    /// session waiting for an answer, «мог застрять», a finished background task of this computer, a Claude limit past
    /// a threshold.
    fn push_candidates(&self) -> Vec<(String, PushBody)> {
        let app = &self.app;
        let texts = strings(app);
        let id = self.computer.as_str();
        let ids = self.ids();
        let workers = self.workers();
        let remote = app.state::<Remote>();
        let shown = crate::sessions::shown();
        let remote_shown = remote.shown(&workers);
        let mut list: Vec<(String, PushBody)> = Vec::new();
        let body = |kind: PushKind, title: String, text: String, computer: &str| PushBody { kind, title, text, computer: computer.to_owned(), request: None, session: None, run: None };

        let open = crate::sessions::open_requests(&shown);
        let mut requests: Vec<(String, claudepult_core::approvals::Request)> = open.values().cloned().map(|r| (id.to_owned(), r)).collect();
        requests.extend(remote.open_requests(&workers).into_iter().map(|(machine, r)| (ids.computer(&machine), r)));
        for (computer, request) in &requests {
            let place = shown.iter().find(|(s, _)| s.id == request.session_id).map(|(s, _)| s.display_project());
            let title = match place {
                Some(place) => format!("{} — {place}", request.title(&texts)),
                None => request.title(&texts),
            };
            let text = [request.project.clone(), Some(request.text())].into_iter().flatten().collect::<Vec<_>>().join(": ");
            list.push((format!("approval|{}", request.id), PushBody { request: Some(request.id.clone()), session: Some(request.session_id.clone()), ..body(PushKind::Approval, title, text, computer) }));
        }

        let asked: std::collections::HashSet<&str> = requests.iter().map(|(_, r)| r.session_id.as_str()).collect();
        let local = shown.iter().map(|(session, state)| (id.to_owned(), session, *state));
        let there = remote_shown.iter().map(|(machine, session, state, _)| (ids.computer(&machine.id), session, *state));
        for (computer, session, state) in local.chain(there) {
            if state != claudepult_core::sessions::State::Waiting || asked.contains(session.id.as_str()) {
                continue;
            }
            let place = session.display_project();
            let title = if session.agent_name() == "Claude" { texts.format("Claude ждёт ответа — %@", &[&place]) } else { texts.format("%@ ждёт ответа — %@", &[session.agent_name(), &place]) };
            let text = session.message.clone().or(session.task.clone()).unwrap_or_else(|| texts.t("Нужно ваше решение.").to_owned());
            list.push((format!("waiting|{}", session.id), PushBody { session: Some(session.id.clone()), ..body(PushKind::Waiting, title, text, &computer) }));
        }

        // Once per quiet stretch and per repeated command, as this computer's own notification.
        for (session, alert) in app.state::<crate::sessions::Sessions>().stuck_alerts() {
            list.push((stuck_push_key(&session, alert.at), PushBody { session: Some(session.clone()), ..body(PushKind::Stuck, alert.title, alert.body, id) }));
        }

        for run in app.state::<Runs>().list().iter().filter(|run| !run.is_running()) {
            list.push((format!("run|{}", run.id), PushBody { run: Some(run.id.clone()), ..body(PushKind::Run, crate::runs::notification_title(run), crate::runs::notification_body(&texts, run), id) }));
        }

        if let Some(snapshot) = app.state::<Limits>().snapshot() {
            let thresholds = crate::limits::thresholds(app);
            for window in snapshot.windows.iter().filter(|w| w.key == "five_hour" || w.key == "seven_day") {
                let Some(threshold) = thresholds.iter().copied().filter(|t| f64::from(*t) <= window.utilization).max() else { continue };
                let period = window.resets_at.map_or("none".to_owned(), |at| (at.timestamp() / 60).to_string());
                let title = texts.format("Лимит Claude: %@ — %@", &[&texts::window_title(&texts, window).to_lowercase(), &texts::percent(window.utilization)]);
                list.push((format!("limit|{}|{period}|{threshold}", window.key), body(PushKind::Limit, title, texts.format("Порог %lld %%", &[&threshold.to_string()]), id)));
            }
        }
        list
    }

    /// `task.start` as «Быстрый запрос» starts a background task: the same limit guard and busy-folder question,
    /// which the phone answers by sending the same task with its choice.
    fn start(&self, task: &TaskStart, from: &str) -> Out {
        let app = &self.app;
        if task.computer != self.computer {
            return self.start_remotely(task, from);
        }
        let Some(project) = app.state::<crate::projects::Projects>().candidates().into_iter().find(|p| state::project_key(&p.path) == task.project) else {
            return state::reply(false, Some("not_found"), None, None);
        };
        use claudepult_core::mobile::messages::Agent;
        let codex = match task.agent {
            Agent::Claude => false,
            Agent::Codex => true,
            _ => return state::reply(false, Some("not_allowed"), None, None),
        };
        eprintln!("Mobile: task sent to {} from {from}", project.name);
        if task.when_limit.as_deref() == Some("after_reset") {
            let queued = tauri::async_runtime::block_on(crate::queue::queue_launch(
                app.clone(),
                project.path.clone(),
                "custom".into(),
                Some(task.text.clone()),
                "reset".into(),
                codex.then(|| "codex".to_owned()),
            ));
            return match queued {
                Ok(_) => state::reply(true, None, None, None),
                Err(text) => state::reply(false, Some("failed"), Some(&text), None),
            };
        }
        let asked = Utc::now() - Duration::seconds(1);
        let force = task.when_limit.as_deref() == Some("force");
        let allow_busy = task.worktree.as_deref() == Some("yes");
        let launched = crate::projects::launch_now(app, Path::new(&project.path), "custom", Some(task.text.clone()), allow_busy, Some("background".into()), false, codex, force);
        match launched {
            Ok(reply) if reply.limit => state::question("limit", &reply.message),
            Ok(reply) if reply.confirm => state::question("busy_folder", &reply.message),
            Ok(_) => {
                let started = app.state::<Runs>().list().into_iter().filter(|r| r.project_path == project.path && r.started_at >= asked).max_by_key(|r| r.started_at);
                state::reply(true, None, None, started.as_ref().map(|r| r.id.as_str()))
            }
            Err(text) => state::reply(false, Some("failed"), Some(&text), None),
        }
    }
}

impl PhoneState {
    /// A task for another computer, as «Фоновая задача…» in «Компьютеры» sends it (Claude Code there).
    fn start_remotely(&self, task: &TaskStart, from: &str) -> Out {
        use claudepult_core::mobile::messages::Agent;
        let remote = self.app.state::<Remote>();
        let machine_id = self.ids().machine(&task.computer);
        let Some(machine) = self.workers().into_iter().find(|m| Some(&m.id) == machine_id.as_ref()) else {
            return state::reply(false, Some("not_found"), None, None);
        };
        let Some(project) = remote.snapshot(&machine.id).and_then(|s| s.projects.into_iter().find(|p| state::project_key(&p.path) == task.project)) else {
            return state::reply(false, Some("not_found"), None, None);
        };
        if task.agent != Agent::Claude {
            return state::reply(false, Some("not_allowed"), None, None);
        }
        if !remote.connected(&machine.id) {
            return state::reply(false, Some("busy"), None, None);
        }
        match crate::remote::send_task(&self.app, &machine.id, &project.path, &task.text) {
            Ok((id, _)) => {
                eprintln!("Mobile: task {id} sent to {} from {from}", machine.host);
                state::reply(true, None, None, Some(&id))
            }
            Err(failure) => {
                eprintln!("Mobile: task on {} did not start: {failure}", machine.host);
                state::reply(false, Some("failed"), Some(&failure), None)
            }
        }
    }

    /// «Забрать ветку»: another computer's finished run, into the project of the same name here.
    fn fetch_branch(&self, id: &str, from: &str) -> Out {
        let Some((machine, run)) = self.worker_run(id) else { return state::reply(false, Some("not_found"), None, None) };
        if run.branch.is_none() || run.tidied {
            return state::reply(false, Some("not_found"), None, None);
        }
        if run.state == RemoteRunState::Running {
            return state::reply(false, Some("busy"), None, None);
        }
        if crate::remote::local_project(&self.app, &run).is_none() {
            return state::reply(false, Some("not_found"), None, None);
        }
        match crate::remote::remote_fetch_branch(self.app.clone(), machine.id.clone(), run.id.clone()) {
            Ok(()) => {
                eprintln!("Mobile: branch of run {id} fetched from {from}");
                state::reply(true, None, None, None)
            }
            Err(text) => state::reply(false, Some("failed"), Some(&text), None),
        }
    }

    /// «Экономика AI»'s prices as the window keeps them (downloaded again when a day old); speeds only as last read.
    fn economics(&self, size: &str) -> Out {
        use claudepult_core::economics::{self, PriceList, SpeedList};
        let now = Utc::now();
        let prices_file = paths::data_dir().join("model-prices.json");
        let mut prices: Option<PriceList> = economics::load(&prices_file);
        if prices.as_ref().is_none_or(|list| economics::is_stale(&list.fetched_at, now)) {
            if let Ok(list) = economics::refresh_prices(&prices_file, now) {
                prices = Some(list);
            }
        }
        let speeds: Option<SpeedList> = economics::load(&paths::data_dir().join("model-speeds.json"));
        let days: Vec<claudepult_core::token_usage::UsageDay> = economics::load(&paths::data_dir().join("usage-days.json")).unwrap_or_default();
        let price = claudepult_core::ai::price(&self.app.state::<crate::AppState>().settings.lock().unwrap().services(), "anthropic");
        let read_at = prices.as_ref().and_then(|list| chrono::DateTime::parse_from_rfc3339(&list.fetched_at).ok()).map(|d| d.with_timezone(&Utc));
        state::economics(
            size,
            &days,
            price,
            prices.as_ref().map(|l| l.models.as_slice()).unwrap_or(&[]),
            &speeds.map(|s| s.speeds).unwrap_or_default(),
            read_at,
            now,
        )
    }
}

impl PhoneState {
    /// A page of a local session's conversation, read from the file its hooks named, as the Mac's `sessionLog`. Another
    /// computer's session is read on that computer; an agent whose file isn't known answers `not_allowed`.
    fn session_log(&self, id: &str, before: Option<i64>, after: Option<i64>) -> (MessageType, Out) {
        let Some((session, _)) = crate::sessions::local(id) else {
            return (MessageType::Reply, state::reply(false, Some("not_found"), None, None));
        };
        let Some((path, _)) = transcript::file_of(&session) else {
            return (MessageType::Reply, state::reply(false, Some("not_allowed"), None, None));
        };
        let labels = transcript::Labels::of(&strings(&self.app));
        let (lines, rev) = self.transcripts.lock().unwrap().lines(&path, &labels);
        (MessageType::SessionLog, state::session_log(id, &lines, rev, before, after))
    }
}

impl PhoneState {
    /// `session.send` / `session.interrupt` / `session.end`, as the Mac's `intoSession`: only a session this computer runs
    /// itself; a terminal session (or another computer's) is not typed into (`not_allowed`).
    fn into_session(&self, id: &str, from: &str, interrupt: bool, typing: bool, act: impl FnOnce(&crate::hosted::Hosted) -> bool) -> (MessageType, Out) {
        let hosted = self.app.state::<crate::hosted::Hosted>();
        if !hosted.is_hosted(id) {
            let known = crate::sessions::local(id).is_some();
            return (MessageType::Reply, state::reply(false, Some(if known { "not_allowed" } else { "not_found" }), None, None));
        }
        if typing && !hosted.takes_message_from_device(id) {
            let text = strings(&self.app).t("Antigravity может действовать в этой сессии без вопросов: писать в неё можно только на компьютере, где она идёт.").to_owned();
            return (MessageType::Reply, state::reply(false, Some("not_allowed"), Some(&text), None));
        }
        let project = hosted.project(id).unwrap_or_else(|| "?".into());
        if !act(&hosted) {
            return (MessageType::Reply, state::reply(false, Some("failed"), None, None));
        }
        eprintln!("Mobile: {} session in {project} from {from}", if interrupt { "stopped the answer of a" } else { "typed into a" });
        (MessageType::Reply, state::reply(true, None, None, None))
    }

    /// The files of one of this computer's sessions (stage 4, the Mac's `files`): its own folder, never another
    /// computer's session's (`not_allowed`) nor one started in the home folder or above it; a write never while its
    /// agent answers (`busy`). A refusal is a `reply` with its code.
    fn files(
        &self,
        id: &str,
        answer: MessageType,
        writing: bool,
        act: impl FnOnce(&Path, &Path, &claudepult_core::sessions::Session) -> Result<Out, session_files::Refusal>,
    ) -> (MessageType, Out) {
        let refuse = |code: &str, text: Option<&str>| (MessageType::Reply, state::reply(false, Some(code), text, None));
        let Some((found, now)) = crate::sessions::local(id) else {
            let known = self.app.state::<Remote>().shown(&self.workers()).iter().any(|(_, s, _, _)| s.id == id);
            return refuse(if known { "not_allowed" } else { "not_found" }, None);
        };
        let home = dirs::home_dir().unwrap_or_default();
        let folder = Path::new(&found.cwd);
        if found.cwd.is_empty() || !claudepult_core::paths::is_session_folder(folder, &home) {
            return refuse("not_allowed", None);
        }
        let answering = self.app.state::<crate::hosted::Hosted>().answering(id) == Some(true);
        if writing && (now == claudepult_core::sessions::State::Running || answering) {
            let text = strings(&self.app).t("Агент сейчас отвечает: файл можно изменить, когда он закончит.").to_owned();
            return refuse("busy", Some(&text));
        }
        match act(folder, &home, &found) {
            Ok(out) => (answer, out),
            Err(refusal) => refuse(refusal.code(), None),
        }
    }

    /// `session.rename` / `session.hide` (stage 3, the Mac's `manage`): only this computer's sessions; another
    /// computer's is `not_allowed`.
    fn manage(&self, id: &str, what: &str, from: &str, act: impl FnOnce() -> bool) -> (MessageType, Out) {
        let Some((session, _)) = crate::sessions::local(id) else {
            let known = self.app.state::<Remote>().shown(&self.workers()).iter().any(|(_, s, _, _)| s.id == id);
            return (MessageType::Reply, state::reply(false, Some(if known { "not_allowed" } else { "not_found" }), None, None));
        };
        if !act() {
            return (MessageType::Reply, state::reply(false, Some("failed"), None, None));
        }
        eprintln!("Mobile: session {id} ({}) {what} from {from}", session.display_project());
        (MessageType::Reply, state::reply(true, None, None, None))
    }

    /// `session.start`, as the Mac's `startSession`: a session in AI Hub Bar in one of this computer's projects. Another
    /// computer's session is started there; Codex sessions are not run here yet.
    fn start_session(&self, task: &TaskStart, from: &str) -> Out {
        use claudepult_core::mobile::messages::Agent;
        if task.computer != self.computer {
            return state::reply(false, Some("not_allowed"), None, None);
        }
        let Some(project) = self.app.state::<crate::projects::Projects>().candidates().into_iter().find(|p| state::project_key(&p.path) == task.project) else {
            return state::reply(false, Some("not_found"), None, None);
        };
        let hosted = self.app.state::<crate::hosted::Hosted>();
        let started = match task.agent {
            Agent::Claude => hosted.start(Path::new(&project.path), &project.name, Some(&task.text)),
            Agent::Codex => hosted.start_codex(Path::new(&project.path), &project.name, Some(&task.text)),
            _ => return state::reply(false, Some("not_allowed"), None, None),
        };
        match started {
            Ok(id) => {
                eprintln!("Mobile: session started in {} from {from}", project.name);
                state::reply(true, None, None, Some(&id))
            }
            Err(text) => state::reply(false, Some("failed"), Some(&text), None),
        }
    }
}

impl HubHandler for PhoneState {
    fn state(&self, _pairing: &PairingRecord) -> Out {
        let now = self.collections();
        self.sent.lock().unwrap().state(now)
    }

    fn patch(&self) -> Option<Out> {
        let mut sent = self.sent.lock().unwrap();
        if !sent.has_state() {
            return None;
        }
        let now = self.collections();
        sent.patch(now)
    }

    fn pushes(&self) -> Vec<PushBody> {
        let now = self.push_candidates();
        self.pushed.lock().unwrap().changes(now)
    }

    fn answer(&self, command: &HubCommand, message: &Message, pairing: &PairingRecord) -> Option<(MessageType, Out)> {
        // «Журнал»: whatever this command does is done from that phone.
        let origin = claudepult_core::journal::Origin::phone(&pairing.phone.name);
        claudepult_core::journal::with(origin, &[], || self.answer_here(command, message, pairing))
    }
}

impl PhoneState {
    fn answer_here(&self, command: &HubCommand, _message: &Message, pairing: &PairingRecord) -> Option<(MessageType, Out)> {
        let app = &self.app;
        let from = &pairing.phone.name;
        let reply = |ok: bool, error: Option<&str>| Some((MessageType::Reply, state::reply(ok, error, None, None)));
        match command {
            HubCommand::ApprovalAnswer { id, allow, answers } => {
                let open = crate::sessions::open_requests(&crate::sessions::shown());
                let here = open.values().find(|r| &r.id == id);
                if let Some(answers) = answers {
                    // Only to a question asked here, one text per question (another computer's requests are
                    // answered over SSH with «Разрешить» / «Отклонить» only, as on the Mac); a plain «Разрешить» to a
                    // question is told to the agent as one it couldn't show.
                    let Some(request) = here else {
                        let there = app.state::<Remote>().open_requests(&self.workers()).iter().any(|(_, r)| &r.id == id);
                        return reply(false, Some(if there { "invalid" } else { "not_found" }));
                    };
                    if !*allow || request.questions.as_ref().map(Vec::len) != Some(answers.len()) {
                        return reply(false, Some("invalid"));
                    }
                    return match crate::sessions::answer_request(app.clone(), id.clone(), answers.clone(), None) {
                        Ok(()) => {
                            eprintln!("Mobile: question answered from {from}");
                            reply(true, None)
                        }
                        Err(text) => Some((MessageType::Reply, state::reply(false, Some("failed"), Some(&text), None))),
                    };
                }
                let machine = if here.is_some() {
                    None
                } else {
                    match app.state::<Remote>().open_requests(&self.workers()).into_iter().find(|(_, r)| &r.id == id) {
                        Some((machine, _)) => Some(machine),
                        None => return reply(false, Some("not_found")),
                    }
                };
                match crate::sessions::decide_request(app.clone(), id.clone(), *allow, machine) {
                    Ok(()) => {
                        eprintln!("Mobile: permission {} from {from}", if *allow { "allowed" } else { "denied" });
                        reply(true, None)
                    }
                    Err(text) => Some((MessageType::Reply, state::reply(false, Some("failed"), Some(&text), None))),
                }
            }
            HubCommand::TaskStart(task) => Some((MessageType::Reply, self.start(task, from))),
            HubCommand::RunStop { id } => {
                if app.state::<Runs>().list().iter().any(|r| &r.id == id && r.state == RunState::Running) {
                    crate::runs::stop_run(app.clone(), id.clone());
                } else if let Some((machine, run)) = self.worker_run(id).filter(|(_, run)| run.state == RemoteRunState::Running) {
                    if let Err(text) = crate::remote::remote_stop_run(app.clone(), machine.id, run.id) {
                        return Some((MessageType::Reply, state::reply(false, Some("failed"), Some(&text), None)));
                    }
                } else {
                    return reply(false, Some("not_found"));
                }
                eprintln!("Mobile: background run stopped from {from}");
                reply(true, None)
            }
            HubCommand::RunStopAll => {
                let stopped = crate::runs::stop_all_runs(app.clone());
                eprintln!("Mobile: {stopped} background run(s) stopped from {from}");
                reply(true, None)
            }
            HubCommand::RunLog { id, after } => {
                let log = if let Some(run) = app.state::<Runs>().list().into_iter().find(|r| &r.id == id) {
                    std::fs::read_to_string(run.log_path(&paths::runs_dir())).unwrap_or_default()
                } else if let Some((machine, run)) = self.worker_run(id) {
                    match crate::remote::run_log_text(app, &machine.id, &run.id) {
                        Ok(text) => text,
                        Err(_) => return reply(false, Some("failed")),
                    }
                } else {
                    return reply(false, Some("not_found"));
                };
                let entries: Vec<(&str, String)> = claudepult_core::runs::entries(&log)
                    .into_iter()
                    .map(|(kind, text)| {
                        let kind = match kind {
                            EntryKind::Text => "text",
                            EntryKind::Tool => "tool",
                            EntryKind::Result => "result",
                            EntryKind::Error => "error",
                        };
                        (kind, text)
                    })
                    .collect();
                Some((MessageType::RunLog, state::run_log(id, &entries, after.unwrap_or(0).max(0) as usize)))
            }
            HubCommand::RunFetchBranch { id } => Some((MessageType::Reply, self.fetch_branch(id, from))),
            HubCommand::EconomicsGet { size } => Some((MessageType::Economics, self.economics(size))),
            HubCommand::LimitsHistory { service } => Some((MessageType::LimitsHistory, self.app.state::<crate::hub::Hub>().history_for(service))),
            // `push.prefs` is kept by the hub itself.
            HubCommand::SessionContinue(request) => {
                // Another computer's session goes on there; that is not done through this computer yet.
                let local = crate::sessions::local(&request.session).is_some();
                if !local && app.state::<Remote>().shown(&self.workers()).iter().any(|(_, s, _, _)| s.id == request.session) {
                    let text = strings(app).t("Это сессия другого компьютера: продолжите её там.").to_owned();
                    return Some((MessageType::Reply, state::reply(false, Some("not_allowed"), Some(&text), None)));
                }
                Some((MessageType::Reply, crate::continue_session::continue_session(app, &self.name, request, from)))
            }
            HubCommand::SessionLog { session, before, after } => Some(self.session_log(session, *before, *after)),
            // A session open elsewhere on this computer: the person's message goes into its own inbox.
            HubCommand::SessionSend { session, text } if !app.state::<crate::hosted::Hosted>().is_hosted(session) && crate::sessions::takes_messages(app, session) => {
                let sent = crate::sessions::write_into(app, session, text).is_ok();
                if sent {
                    eprintln!("Mobile: typed into an open session from {from}");
                }
                Some((MessageType::Reply, state::reply(sent, (!sent).then_some("failed"), None, None)))
            }
            HubCommand::SessionSend { session, text } => Some(self.into_session(session, from, false, true, |h| h.send_from_device(session, text))),
            HubCommand::SessionInterrupt { session } => Some(self.into_session(session, from, true, false, |h| h.interrupt(session))),
            HubCommand::SessionStart(task) => Some((MessageType::Reply, self.start_session(task, from))),
            HubCommand::SessionResume { session, text, when_limit } => {
                let there = crate::sessions::local(session).is_none() && app.state::<Remote>().shown(&self.workers()).iter().any(|(_, s, _, _)| &s.id == session);
                if there {
                    return reply(false, Some("not_allowed"));
                }
                Some((MessageType::Reply, crate::continue_session::resume_session(app, session, text, when_limit.as_deref(), from)))
            }
            HubCommand::SessionEnd { session } => Some(self.into_session(session, from, false, false, |h| {
                h.end(session);
                true
            })),
            HubCommand::SessionRename { session, title } => Some(self.manage(session, "renamed", from, || crate::sessions::rename(app, session, title))),
            HubCommand::SessionHide { session } => Some(self.manage(session, "hidden", from, || crate::sessions::hide(app, session))),
            HubCommand::SessionPin { session, pinned } => {
                Some(self.manage(session, if *pinned { "pinned" } else { "unpinned" }, from, || crate::sessions::pin(app, session, *pinned)))
            }
            HubCommand::SessionRestore { session } => Some(self.manage(session, "restored", from, || crate::sessions::restore(app, session))),
            HubCommand::SessionDelete { session } => {
                let running = crate::sessions::local(session).is_some_and(|(_, state)| state != claudepult_core::sessions::State::Ended)
                    || app.state::<crate::hosted::Hosted>().is_hosted(session);
                if running {
                    reply(false, Some("busy"))
                } else {
                    Some(self.manage(session, "deleted", from, || crate::sessions::delete_conversation(app, session).is_ok()))
                }
            }
            HubCommand::SessionsArchived => Some((MessageType::SessionsArchived, state::archived(crate::sessions::hidden()))),
            HubCommand::JournalGet { before, filter } => {
                use claudepult_core::journal;
                let filter = journal::Filter::parse(filter).unwrap_or(journal::Filter::All);
                Some((MessageType::Journal, journal::page(&journal::load(&journal::directory()), before.as_deref(), filter, 50)))
            }
            // Windows has no companion yet (README «The companion»).
            HubCommand::CompanionAsk { .. } | HubCommand::CompanionSpeech { .. } => reply(false, Some("not_allowed")),
            HubCommand::SessionDiff { session, path } => Some(self.files(session, MessageType::SessionDiff, false, |folder, home, found| match path {
                Some(path) => session_files::diff(path, folder, home, found.started_at).map(|(diff, cut)| session_files::diff_out(session, path, &diff, cut)),
                None => Ok(session_files::diff_list_out(session, &session_files::changes(folder, found.started_at).unwrap_or_default())),
            })),
            HubCommand::FilesList { session, path, after } => Some(self.files(session, MessageType::FilesList, false, |folder, home, _| {
                session_files::list(path, folder, home, after.as_deref()).map(|(entries, more)| session_files::list_out(session, path, &entries, more))
            })),
            HubCommand::FilesRead { session, path, offset } => Some(self.files(session, MessageType::FilesRead, false, |folder, home, _| {
                let offset = usize::try_from(*offset).map_err(|_| session_files::Refusal::Invalid)?;
                session_files::read(path, folder, home, offset).map(|page| session_files::read_out(session, path, &page))
            })),
            HubCommand::FilesWrite { session, path, version, edits } => Some(self.files(session, MessageType::FilesWrite, true, |folder, home, found| {
                let written = session_files::write(path, folder, home, version.as_deref(), edits)?;
                eprintln!("Mobile: file {path} written in session {session} ({}) from {from}", found.display_project());
                Ok(session_files::written_out(session, path, &written))
            })),
            HubCommand::Hello(_)
            | HubCommand::Sync { .. }
            | HubCommand::Unpair
            | HubCommand::PushPrefs { .. }
            | HubCommand::LinkOffer { .. }
            | HubCommand::NotForHub(_) => None,
        }
    }
}
