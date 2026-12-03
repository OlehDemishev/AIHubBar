//! The app's side of «Задачи от агентов (MCP)» (`claudepult_core::agent_tasks`, the Mac's `AgentTaskWatch`): keeps
//! `alive` fresh, so `claudepult --mcp` knows someone is there, and shows each task an agent wants started on another
//! computer. On the Mac a notification carries the buttons; a Windows toast from here can't, so the notification only
//! tells, and a small window by the tray carries «Отменить задачу» / «Пусть идёт» or «Запустить» / «Отклонить» — the
//! Mac's dialog for when notifications are off. It never takes the focus: a key pressed for another program answers
//! nothing.

use crate::{save, strings, AppState};
use claudepult_core::agent_tasks::{self, Check, Request};
use claudepult_core::{paths, process};
use serde::Serialize;
use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_positioner::WindowExt;

const WINDOW: &str = "agent-task";

#[derive(Clone, Default)]
pub struct AgentTasks {
    /// Requests already shown (a notification and the window).
    shown: Arc<Mutex<HashSet<String>>>,
}

fn now_secs() -> f64 {
    chrono::Utc::now().timestamp_millis() as f64 / 1000.0
}

/// The requests nobody has answered yet.
fn waiting() -> Vec<Request> {
    let dir = paths::agent_tasks_dir();
    agent_tasks::requests(&dir, now_secs(), process::is_alive).into_iter().filter(|r| agent_tasks::decision(&dir, &r.id).is_none()).collect()
}

impl AgentTasks {
    pub fn start(&self, app: AppHandle) {
        let this = self.clone();
        std::thread::spawn(move || loop {
            // Every second: the MCP server takes an `alive` older than five seconds for a closed app.
            agent_tasks::touch_alive(&paths::agent_tasks_dir());
            this.tick(&app);
            std::thread::sleep(std::time::Duration::from_secs(1));
        });
    }

    fn tick(&self, app: &AppHandle) {
        let open = waiting();
        let ids: HashSet<String> = open.iter().map(|r| r.id.clone()).collect();
        let fresh: Vec<&Request> = {
            let mut shown = self.shown.lock().unwrap();
            let gone = shown.len() != shown.intersection(&ids).count();
            shown.retain(|id| ids.contains(id));
            let fresh: Vec<&Request> = open.iter().filter(|r| shown.insert(r.id.clone())).collect();
            if gone || !fresh.is_empty() {
                let _ = app.emit("agent-tasks-changed", ());
            }
            fresh
        };
        let texts = strings(app);
        for request in &fresh {
            eprintln!("agent task for {} / {}: {}", request.computer, request.project, if request.asks { "asked" } else { "cancel window" });
            let _ = app.notification().builder().title(request.title(&texts)).body(request.body()).show();
        }
        match app.get_webview_window(WINDOW) {
            Some(window) if open.is_empty() => {
                let _ = window.close();
            }
            None if !fresh.is_empty() => show_window(app),
            _ => {}
        }
    }
}

/// By the tray, above everything, without the focus.
fn show_window(app: &AppHandle) {
    let title = format!("{} — {}", claudepult_core::APP_NAME, strings(app).t("Задачи от агентов (MCP)"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let built = WebviewWindowBuilder::new(&app, WINDOW, WebviewUrl::App("agent-task.html".into()))
            .title(title)
            .inner_size(440.0, 150.0)
            .resizable(false)
            .minimizable(false)
            .maximizable(false)
            .always_on_top(true)
            // Built hidden and shown below without activation: `focused(false)` on a visible window shows it minimized
            // on Windows, `show()` takes the focus, and without `focused(false)` WebView2 takes the keyboard.
            .visible(false)
            .focused(false)
            .build();
        let Ok(window) = built else { return };
        let _ = window.move_window(crate::corner());
        crate::keep_off_the_taskbar(&window);
        #[cfg(windows)]
        let shown = window.hwnd().is_ok_and(|hwnd| agent_tasks::show_without_focus(hwnd.0));
        #[cfg(not(windows))]
        let shown = false;
        if !shown {
            let _ = window.show();
        }
    });
}

/// On quit: a task waiting now is not shown to anyone any more — «Спрашивать» refuses, the cancel window lets it go.
pub fn stop() {
    agent_tasks::stop_alive(&paths::agent_tasks_dir());
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Row {
    id: String,
    title: String,
    body: String,
    asks: bool,
    seconds_left: u64,
}

#[tauri::command]
pub fn agent_tasks_view(app: AppHandle) -> Vec<Row> {
    let texts = strings(&app);
    let now = now_secs();
    waiting().into_iter().map(|r| Row { title: r.title(&texts), body: r.body(), asks: r.asks, seconds_left: r.seconds_left(now), id: r.id }).collect()
}

/// «Запустить» / «Пусть идёт» (true), «Отклонить» / «Отменить задачу» (false). Only a request still waiting.
#[tauri::command]
pub fn decide_agent_task(app: AppHandle, id: String, allow: bool) -> Result<(), String> {
    if !waiting().iter().any(|r| r.id == id) {
        return Err("no such task waits".into());
    }
    agent_tasks::decide(&paths::agent_tasks_dir(), &id, allow).map_err(|e| e.to_string())?;
    eprintln!("agent task {id}: {}", if allow { "let go" } else { "stopped" });
    if waiting().is_empty() {
        if let Some(window) = app.get_webview_window(WINDOW) {
            let _ = window.close();
        }
    }
    let _ = app.emit("agent-tasks-changed", ());
    Ok(())
}

#[derive(Serialize)]
pub struct Choice {
    id: &'static str,
    title: String,
}

#[derive(Serialize)]
pub struct CheckView {
    check: &'static str,
    choices: Vec<Choice>,
}

/// Settings → «Сессии на других компьютерах» → «Задачи от агентов (MCP)».
#[tauri::command]
pub fn agent_task_check(app: AppHandle) -> CheckView {
    let texts = strings(&app);
    let check = Check::parse(&app.state::<AppState>().settings.lock().unwrap().agent_task_check);
    CheckView { check: check.id(), choices: Check::ALL.into_iter().map(|c| Choice { id: c.id(), title: c.title(&texts) }).collect() }
}

#[tauri::command]
pub fn set_agent_task_check(app: AppHandle, check: String) -> CheckView {
    let check = Check::parse(&check);
    save(&app, |settings| settings.agent_task_check = check.id().to_owned());
    agent_task_check(app)
}
