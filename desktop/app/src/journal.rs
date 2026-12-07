//! The «Журнал» window (`claudepult_core::journal`, the Mac's `MainJournalView`, «Нить»): every record as a feed,
//! newest first, and beside it the chosen record's thread — what led to it, who decided, how it ended.

use claudepult_core::journal::{self, Event, Step};
use serde::Serialize;
use std::sync::Mutex;
use std::time::SystemTime;
use tauri::{AppHandle, Manager};

/// The records read last and the file's time then: read again only when the file changed.
#[derive(Default)]
pub struct JournalCache(Mutex<Option<(Option<SystemTime>, Vec<Event>)>>);

impl JournalCache {
    fn events(&self) -> Vec<Event> {
        let directory = journal::directory();
        let stamp = journal::stamp(&directory);
        let mut cache = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((seen, events)) = cache.as_ref() {
            if *seen == stamp {
                return events.clone();
            }
        }
        let events = journal::load(&directory);
        *cache = Some((stamp, events.clone()));
        events
    }
}

pub(crate) fn show(app: &AppHandle) {
    if let Some(panel) = app.get_webview_window("panel") {
        let _ = panel.hide();
    }
    if let Some(window) = app.get_webview_window("journal") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return;
    }
    let title = format!("{} — {}", claudepult_core::APP_NAME, crate::strings(app).t("Журнал"));
    let app = app.clone();
    crate::off_main_thread(move || {
        let _ = tauri::WebviewWindowBuilder::new(&app, "journal", tauri::WebviewUrl::App("journal.html".into()))
            .title(title)
            .inner_size(1040.0, 660.0)
            .min_inner_size(760.0, 440.0)
            .center()
            .build();
    });
}

#[tauri::command]
pub fn open_journal(app: AppHandle) {
    show(&app);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalView {
    /// Oldest first, as kept.
    events: Vec<Event>,
    /// When the file last changed (milliseconds), for the window to ask again only then.
    stamp: Option<u128>,
}

fn millis(stamp: Option<SystemTime>) -> Option<u128> {
    stamp.and_then(|s| s.duration_since(SystemTime::UNIX_EPOCH).ok()).map(|d| d.as_millis())
}

/// Up to 20 000 records: read off the window's thread.
#[tauri::command]
pub async fn journal_view(app: AppHandle) -> JournalView {
    let app2 = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let events = app2.state::<JournalCache>().events();
        JournalView { events, stamp: millis(journal::stamp(&journal::directory())) }
    })
    .await
    .unwrap_or(JournalView { events: Vec::new(), stamp: None })
}

#[tauri::command]
pub fn journal_stamp() -> Option<u128> {
    millis(journal::stamp(&journal::directory()))
}

/// The chosen record's thread as it is drawn.
#[tauri::command]
pub async fn journal_thread(app: AppHandle, id: String) -> Vec<Step> {
    tauri::async_runtime::spawn_blocking(move || {
        let events = app.state::<JournalCache>().events();
        let Some(event) = events.iter().find(|e| e.id == id) else { return Vec::new() };
        journal::steps(&journal::thread(event, &events))
    })
    .await
    .unwrap_or_default()
}

/// «Очистить журнал…», after the window asked.
#[tauri::command]
pub fn journal_clear(app: AppHandle) {
    journal::clear(&journal::directory());
    *app.state::<JournalCache>().0.lock().unwrap_or_else(|e| e.into_inner()) = None;
}
