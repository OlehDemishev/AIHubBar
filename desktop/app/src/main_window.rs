//! «Пульт»: the 1.0 main window in design D (the Mac's `MainWindow`). Its «Сессии и задачи» and «Лимиты» are its own;
//! «Компьютеры», «Экономика», «Скиллы» and «Журнал» are the pages that also open as windows, shown inside it.

use std::path::Path;
use std::sync::Mutex;

use chrono::Utc;
use claudepult_core::usage::{self, UsageForecast};
use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager};

use crate::hub::{ServiceView, WindowView};
use crate::sessions::{SessionRow, SessionsView};

const WINDOW: &str = "main";
/// Asked for while the window was being built; the page takes it when it has loaded.
static SECTION: Mutex<Option<String>> = Mutex::new(None);

pub(crate) fn show(app: &AppHandle, section: Option<&str>) {
    if let Some(panel) = app.get_webview_window("panel") {
        let _ = panel.hide();
    }
    if let Some(window) = app.get_webview_window(WINDOW) {
        if let Some(section) = section {
            let _ = window.emit("main-section", section);
        }
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    *SECTION.lock().unwrap() = section.map(str::to_owned);
    let title = format!("{} — {}", claudepult_core::APP_NAME, crate::strings(app).t("Пульт"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let _ = tauri::WebviewWindowBuilder::new(&app, WINDOW, tauri::WebviewUrl::App("main.html".into()))
            .title(title)
            .inner_size(1180.0, 740.0)
            .min_inner_size(860.0, 560.0)
            .center()
            .build();
    });
}

#[tauri::command]
pub fn open_main(app: AppHandle, section: Option<String>) {
    show(&app, section.as_deref());
}

#[tauri::command]
pub fn take_main_section() -> Option<String> {
    SECTION.lock().unwrap().take()
}

#[derive(Serialize)]
pub struct MainSessions {
    view: SessionsView,
    /// «Можно продолжить»: this computer's closed sessions, Codex's too, and the linked computers'; gone on with from their conversation.
    closed: Vec<SessionRow>,
    computer: String,
}

/// Git and the journals are read for it: off the window's thread.
#[tauri::command(async)]
pub fn main_sessions(app: AppHandle) -> MainSessions {
    let view = crate::sessions::sessions_view(app.clone());
    let mut closed: Vec<SessionRow> = crate::sessions::closed_rows(&app).into_iter().filter(|row| !view.rows.iter().any(|shown| shown.id == row.id)).collect();
    closed.extend(crate::sessions::linked_closed_rows(&app));
    MainSessions { view, closed, computer: crate::phones::name() }
}

/// «Открыть папку» of a session in the list: its folder in Explorer.
#[tauri::command]
pub fn open_session_folder(app: AppHandle, id: String) -> Result<(), String> {
    let missing = || crate::strings(&app).t("Не получилось").to_owned();
    let (session, _) = crate::sessions::local(&id).ok_or_else(missing)?;
    let folder = Path::new(&session.cwd);
    // A folder and nothing else: what a session's record names is not run.
    if !folder.is_dir() {
        return Err(missing());
    }
    crate::projects::open_with_system(folder.as_os_str())
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Curve {
    /// (milliseconds since 1970, percent), the last one is now.
    points: Vec<(i64, f64)>,
    resets_at: Option<i64>,
    /// Where the last half hour's pace takes the session by its reset.
    projected: Option<f64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MainLimits {
    services: Vec<ServiceView>,
    /// Claude's session over its five hours.
    curve: Option<Curve>,
    /// «2 мин назад»: Claude's limits were read then.
    updated: Option<String>,
    outage: Option<String>,
}

/// Every service's limits, Claude's first.
#[tauri::command]
pub fn main_limits(app: AppHandle) -> MainLimits {
    let s = crate::strings(&app);
    let now = Utc::now();
    let limits = app.state::<crate::limits::Limits>();
    let (snapshot, history) = limits.readings();
    let brief = limits.view(&s);
    let mut services = Vec::new();
    if snapshot.is_some() || brief.error.is_some() {
        let windows = snapshot.iter().flat_map(|s| s.session().into_iter().chain(s.week()).chain(s.shown_other_windows()));
        let mut windows: Vec<WindowView> = windows.map(|window| WindowView::of_claude(&s, window, now)).collect();
        let forecast = UsageForecast::make(&history, snapshot.as_ref().and_then(|s| s.session()), now);
        if let (Some(session), UsageForecast::RunsOutAt(at)) = (windows.first_mut(), forecast) {
            session.runs_out = Some(at.timestamp_millis());
        }
        services.push(ServiceView { id: "claude".into(), title: "Claude".into(), windows, error: brief.error, week: None });
    }
    services.extend(crate::hub::hub_view(app.clone()).services);
    let curve = snapshot.as_ref().and_then(|s| s.session()).map(|session| {
        let (points, projected) = usage::session_curve(&history, session, now);
        Curve { points: points.into_iter().map(|p| (p.date.timestamp_millis(), p.session)).collect(), resets_at: session.resets_at.map(|at| at.timestamp_millis()), projected }
    });
    MainLimits { services, curve, updated: snapshot.map(|snapshot| claudepult_core::projects::ago(&s, snapshot.fetched_at, now)), outage: brief.outage }
}
