//! The «Компьютеры» window (SPEC-remote-tasks stage 4, the Mac's `ComputersWindow`): a card per other computer —
//! whether it answers, which agents are there, its projects and background tasks, and what can be started there
//! (a new session, a background task through Quick Prompt, a project brought from here). Its colour in the panel is
//! picked here, as on the Mac (`RemoteMachine.color`, the same JSON).

use crate::remote::Remote;
use crate::{strings, AppState};
use claudepult_core::remote::{self, Machine, RunState};
use serde::Serialize;
use tauri::{AppHandle, Manager};

/// Opens (or brings forward) the window.
pub(crate) fn show(app: &AppHandle) {
    if let Some(panel) = app.get_webview_window("panel") {
        let _ = panel.hide();
    }
    if let Some(window) = app.get_webview_window("computers") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    let title = format!("{} — {}", claudepult_core::APP_NAME, strings(app).t("Компьютеры"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let _ = tauri::WebviewWindowBuilder::new(&app, "computers", tauri::WebviewUrl::App("computers.html".into())).title(title).inner_size(720.0, 640.0).min_inner_size(560.0, 420.0).center().build();
    });
}

#[tauri::command]
pub fn open_computers(app: AppHandle) {
    show(&app);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Card {
    id: String,
    title: String,
    host: String,
    color: usize,
    is_on: bool,
    link: Option<&'static str>,
    link_title: Option<String>,
    /// ssh's own words while it doesn't answer.
    reason: Option<String>,
    /// Connected: what is there.
    agents: Option<Agents>,
    projects: Vec<ProjectLine>,
    /// This computer's projects that computer has no project of that name for: «Перенести проект».
    missing: Vec<remote::Project>,
    runs: Vec<RunLine>,
    running: usize,
}

/// A folder there: its name, the folder itself, and the folder as shown (`~/…`).
#[derive(Serialize)]
pub struct ProjectLine {
    name: String,
    path: String,
    shown: String,
}

#[derive(Serialize)]
pub struct Agents {
    claude: bool,
    codex: bool,
    background: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RunLine {
    id: String,
    project: String,
    state: &'static str,
    state_title: String,
    /// The task while it runs, its answer once it is over.
    detail: Option<String>,
}

/// `~/…` for a folder in that computer's home, as the Mac shows it.
fn tilde(path: &str) -> String {
    let parts: Vec<&str> = path.splitn(4, '/').collect();
    match parts.as_slice() {
        ["", "Users" | "home", _, rest] => format!("~/{rest}"),
        ["", "Users" | "home", _] => "~".to_owned(),
        _ => path.to_owned(),
    }
}

#[tauri::command]
pub fn computers_view(app: AppHandle) -> Vec<Card> {
    let texts = strings(&app);
    let machines: Vec<Machine> = app.state::<AppState>().settings.lock().unwrap().remote_machines.clone();
    let remote_state = app.state::<Remote>();
    let local = app.state::<crate::projects::Projects>().candidates();
    let rows = crate::remote::remote_view(app.clone());
    machines
        .iter()
        .enumerate()
        .map(|(place, machine)| {
            let row = rows.iter().find(|r| r.id() == machine.id);
            let link = row.and_then(|r| r.link());
            let snapshot = remote_state.snapshot(&machine.id).filter(|_| link == Some("connected"));
            let mut runs = snapshot.as_ref().map(|s| s.runs.clone()).unwrap_or_default();
            // Running first, then the newest.
            runs.sort_by(|a, b| {
                (b.state == RunState::Running).cmp(&(a.state == RunState::Running)).then(b.finished.or(b.started).unwrap_or(0.0).total_cmp(&a.finished.or(a.started).unwrap_or(0.0)))
            });
            let projects: Vec<ProjectLine> =
                snapshot.as_ref().map(|s| s.projects.iter().map(|p| ProjectLine { name: p.name.clone(), path: p.path.clone(), shown: tilde(&p.path) }).collect()).unwrap_or_default();
            let there: Vec<String> = snapshot.as_ref().map(|s| s.projects.iter().map(|p| p.name.clone()).collect()).unwrap_or_default();
            Card {
                id: machine.id.clone(),
                title: machine.title(),
                host: machine.host.clone(),
                color: crate::remote::color_index(machine, place),
                is_on: machine.is_on,
                link,
                link_title: row.and_then(|r| r.link_title()),
                reason: row.and_then(|r| r.reason()),
                agents: snapshot.as_ref().map(|s| Agents { claude: s.agents.claude, codex: s.agents.codex, background: s.agents.background }),
                missing: if snapshot.is_some() { local.iter().filter(|c| !there.contains(&c.name)).map(|c| remote::Project { name: c.name.clone(), path: c.path.clone() }).collect() } else { Vec::new() },
                projects,
                running: runs.iter().filter(|r| r.state == RunState::Running).count(),
                runs: runs
                    .iter()
                    .map(|run| {
                        let (state, title) = match run.state {
                            RunState::Running => ("running", texts.t("в фоне")),
                            RunState::Succeeded => ("done", texts.t("готово")),
                            RunState::Failed => ("error", texts.t("ошибка")),
                            RunState::Stopped => ("ended", texts.t("остановлено")),
                        };
                        RunLine {
                            id: run.id.clone(),
                            project: run.project(),
                            state,
                            state_title: title.to_owned(),
                            detail: if run.state == RunState::Running { run.task.clone() } else { run.summary.clone().filter(|s| !s.trim().is_empty()).or(run.task.clone()) },
                        }
                    })
                    .collect(),
            }
        })
        .collect()
}

/// The computer's colour in the panel: one of the Mac's six (`remote::COLORS`).
#[tauri::command]
pub fn set_computer_color(app: AppHandle, id: String, color: usize) {
    if color >= crate::remote::COLORS {
        return;
    }
    crate::save(&app, |settings| {
        if let Some(machine) = settings.remote_machines.iter_mut().find(|m| m.id == id) {
            machine.color = Some(color as i64);
        }
    });
    let _ = tauri::Emitter::emit(&app, "sessions-changed", ());
    let _ = tauri::Emitter::emit(&app, "remote-changed", ());
}

/// «Фоновая задача…» on a card: Quick Prompt with that computer chosen.
#[tauri::command]
pub fn quick_prompt_on(app: AppHandle, id: String) {
    *app.state::<crate::quick_prompt::QuickPrompt>().computer.lock().unwrap() = Some(id);
    crate::quick_prompt::show(&app);
}

#[cfg(test)]
mod tests {
    use super::tilde;

    #[test]
    fn folders_in_a_home_are_shown_with_a_tilde() {
        assert_eq!(tilde("/Users/oleh/Projects/Shop"), "~/Projects/Shop");
        assert_eq!(tilde("/home/oleh/code/api"), "~/code/api");
        assert_eq!(tilde("/Users/oleh"), "~");
        assert_eq!(tilde("/srv/app"), "/srv/app");
    }
}
