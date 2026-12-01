//! The app's side of the phone's hub (the Mac's `MobileAppState`): the state built from this computer's sessions,
//! permission requests, background tasks, limits and free space; patches of what changed; the commands carried out
//! the way «Быстрый запрос» and the panel do them. This computer only for now; other computers come later.

use std::path::Path;
use std::sync::Mutex;

use chrono::{Duration, Utc};
use claudepult_core::mobile::encoding::Out;
use claudepult_core::mobile::hub::HubHandler;
use claudepult_core::mobile::messages::{HubCommand, Message, MessageType, TaskStart};
use claudepult_core::mobile::state::{self, Collections, Limit, Sent};
use claudepult_core::mobile::store::PairingRecord;
use claudepult_core::runs::{EntryKind, RunState};
use claudepult_core::{hooks, paths, texts};
use tauri::{AppHandle, Manager};

use crate::limits::Limits;
use crate::runs::Runs;
use crate::strings;

pub struct PhoneState {
    app: AppHandle,
    computer: String,
    name: String,
    sent: Mutex<Sent>,
}

impl PhoneState {
    pub fn new(app: AppHandle, computer: String, name: String) -> PhoneState {
        PhoneState { app, computer, name, sent: Mutex::default() }
    }

    fn collections(&self) -> Collections {
        let app = &self.app;
        let id = self.computer.as_str();
        let shown = crate::sessions::shown();
        let mut requests: Vec<_> = crate::sessions::open_requests(&shown).into_values().collect();
        requests.sort_by(|a, b| a.created.total_cmp(&b.created));
        let runs = app.state::<Runs>().list();
        let running = runs.iter().filter(|r| r.is_running()).count();
        let found = app.state::<crate::services::Agents>().found();
        let has = |agent: &str| found.iter().any(|f| f.id == agent);
        let projects = app.state::<crate::projects::Projects>().candidates();
        let computers = vec![(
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
        let sessions = shown
            .iter()
            .map(|(session, s)| {
                let context = if *s == claudepult_core::sessions::State::Ended { None } else { crate::sessions::context_of(session) };
                (session.id.clone(), state::session(session, *s, context, id))
            })
            .collect();
        let agent_of = |session_id: &str| state::agent(shown.iter().find(|(s, _)| s.id == session_id).and_then(|(s, _)| s.agent.as_deref()));
        let requests = requests
            .iter()
            .map(|r| (r.id.clone(), state::request(r, agent_of(&r.session_id), id, hooks::APPROVAL_WAIT_SECONDS as i64)))
            .collect();
        // Finished tasks for a day, at most 50.
        let since = Utc::now() - Duration::days(1);
        let mut shown_runs: Vec<_> = runs.iter().filter(|r| r.is_running() || r.finished_at.unwrap_or(r.started_at) > since).collect();
        shown_runs.sort_by(|a, b| b.started_at.cmp(&a.started_at));
        let runs = shown_runs
            .into_iter()
            .take(50)
            .map(|r| (r.id.clone(), state::run(r, id, r.usage.as_ref().and_then(|u| u.cost))))
            .collect();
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
            ("hub", vec![("hub".to_owned(), state::hub(claudepult_core::resources::system_disk_free(), true))]),
        ]
    }

    /// `task.start` as «Быстрый запрос» starts a background task: the same limit guard and busy-folder question,
    /// which the phone answers by sending the same task with its choice.
    fn start(&self, task: &TaskStart, from: &str) -> Out {
        let app = &self.app;
        if task.computer != self.computer {
            return state::reply(false, Some("not_found"), None, None);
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

    fn answer(&self, command: &HubCommand, _message: &Message, pairing: &PairingRecord) -> Option<(MessageType, Out)> {
        let app = &self.app;
        let from = &pairing.phone.name;
        let reply = |ok: bool, error: Option<&str>| Some((MessageType::Reply, state::reply(ok, error, None, None)));
        match command {
            HubCommand::ApprovalAnswer { id, allow } => {
                let open = crate::sessions::open_requests(&crate::sessions::shown());
                if !open.values().any(|r| &r.id == id) {
                    return reply(false, Some("not_found"));
                }
                match crate::sessions::decide_request(app.clone(), id.clone(), *allow, None) {
                    Ok(()) => {
                        eprintln!("Mobile: permission {} from {from}", if *allow { "allowed" } else { "denied" });
                        reply(true, None)
                    }
                    Err(text) => Some((MessageType::Reply, state::reply(false, Some("failed"), Some(&text), None))),
                }
            }
            HubCommand::TaskStart(task) => Some((MessageType::Reply, self.start(task, from))),
            HubCommand::RunStop { id } => {
                if !app.state::<Runs>().list().iter().any(|r| &r.id == id && r.state == RunState::Running) {
                    return reply(false, Some("not_found"));
                }
                crate::runs::stop_run(app.clone(), id.clone());
                eprintln!("Mobile: background run stopped from {from}");
                reply(true, None)
            }
            HubCommand::RunStopAll => {
                let stopped = crate::runs::stop_all_runs(app.clone());
                eprintln!("Mobile: {stopped} background run(s) stopped from {from}");
                reply(true, None)
            }
            HubCommand::RunLog { id, after } => {
                let Some(run) = app.state::<Runs>().list().into_iter().find(|r| &r.id == id) else {
                    return reply(false, Some("not_found"));
                };
                let log = std::fs::read_to_string(run.log_path(&paths::runs_dir())).unwrap_or_default();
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
            // Branches are fetched from other computers' runs; this computer's runs are here already.
            HubCommand::RunFetchBranch { .. } => reply(false, Some("not_found")),
            HubCommand::EconomicsGet { .. } | HubCommand::PushPrefs { .. } => reply(false, Some("not_allowed")),
            HubCommand::Hello(_) | HubCommand::Sync { .. } | HubCommand::Unpair | HubCommand::NotForHub(_) => None,
        }
    }
}
