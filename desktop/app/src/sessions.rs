//! Stage 3 «Сессии» (docs/specs/SPEC-windows.md §4.3): the sessions the hook records, read every few seconds; the panel's
//! list, the tray icon's dot while one waits for an answer, installing the hook into Claude Code's settings, and
//! «Разрешить» / «Отклонить» for the permission requests the hook leaves in `approvals/` (the Mac's protocol).

use crate::limits::Limits;
use crate::runs::{self, Runs};
use claudepult_core::runs::{Run, RunState};
use crate::profiles::projects_root;
use crate::strings;
use chrono::{Local, Utc};
use claudepult_core::agent_hooks;
use claudepult_core::approvals::{self, Request};
use claudepult_core::hooks::{self, HookCommand, HookStatus};
use claudepult_core::session_marks::{self, Marks};
use claudepult_core::sessions::{self, Session, State};
use claudepult_core::token_usage;
use claudepult_core::{paths, process};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager};
use tauri_plugin_notification::NotificationExt;

/// What the panel last showed: (id, state, updated, open request) per session.
type Seen = Vec<(String, State, i64, Option<String>)>;

#[derive(Clone, Default)]
pub struct Sessions {
    seen: Arc<Mutex<Seen>>,
    /// Some session waits for an answer: the tray icon gets its dot.
    pub attention: Arc<AtomicBool>,
    /// Requests already announced by a notification.
    notified: Arc<Mutex<HashSet<String>>>,
    /// Sessions already told that their context is nearly full.
    context_notified: Arc<Mutex<HashSet<String>>>,
    /// Sessions that went quiet or keep repeating a command (`stuck`).
    stuck: Arc<Mutex<claudepult_core::stuck::StuckWatch>>,
    /// The latest «мог застрять» of each session still shown, for the phone's push (the Mac's `StuckWatch.Kept`).
    stuck_alerts: Arc<Mutex<HashMap<String, StuckAlert>>>,
}

/// One «мог застрять» as the notification said it.
#[derive(Debug, Clone)]
pub struct StuckAlert {
    /// Seconds since 1970.
    pub at: i64,
    pub title: String,
    pub body: String,
}

/// The sessions to show; a process that is gone ends its session.
/// «Ждёт вас» in the day's summary: sessions that wait for an answer now, «Проект: чего ждёт».
pub(crate) fn waiting_lines() -> Vec<String> {
    shown()
        .into_iter()
        .filter(|(_, state)| *state == State::Waiting)
        .map(|(session, _)| [Some(session.display_project()), session.message.clone().or(session.task.clone())].into_iter().flatten().collect::<Vec<_>>().join(": "))
        .collect()
}

pub(crate) fn shown() -> Vec<(Session, State)> {
    marked().0
}

/// One read-and-write of `session-marks.json` at a time.
static MARKS: Mutex<()> = Mutex::new(());

/// This computer's sessions with the person's titles, split into the shown and the hidden (the Mac's
/// `SessionStore.marked`): a hidden one that works again comes back by itself.
fn marked() -> (Vec<(Session, State)>, Vec<(Session, State)>) {
    let all = sessions::load(&paths::sessions_dir(), Utc::now(), process::is_alive);
    let _guard = MARKS.lock().unwrap_or_else(|e| e.into_inner());
    let file = session_marks::file();
    let mut marks = Marks::load(&file);
    if marks.titles.is_empty() && marks.hidden.is_empty() && marks.pinned.is_empty() {
        return (all, Vec::new());
    }
    let asks = if marks.hidden.is_empty() {
        HashMap::new()
    } else {
        approvals::by_session(approvals::requests(&paths::approvals_dir(), Utc::now().timestamp_millis() as f64 / 1000.0, process::is_alive))
    };
    let (shown, hidden, changed) = marks.apply(all, |id| asks.contains_key(id));
    if changed {
        let _ = marks.save(&file);
    }
    (shown, hidden)
}

/// This computer's session, shown, hidden or closed a while ago, with its title.
pub(crate) fn local(id: &str) -> Option<(Session, State)> {
    let (shown, hidden) = marked();
    shown.into_iter().chain(hidden).find(|(s, _)| s.id == id).or_else(|| {
        let (closed, hidden) = closed_marked(all_closed());
        closed.into_iter().chain(hidden).find(|s| s.id == id).map(|s| (s, State::Ended))
    })
}

/// This session is open outside AI Hub Bar and takes the person's message there (`inbox`).
pub(crate) fn takes_messages(app: &AppHandle, id: &str) -> bool {
    let (shown, hidden) = marked();
    let all: Vec<_> = shown.into_iter().chain(hidden).collect();
    !app.state::<crate::hosted::Hosted>().is_hosted(id)
        && all.iter().find(|(s, _)| s.id == id).is_some_and(|(session, state)| app.state::<claudepult_core::inbox::Tokens>().takes(session, *state, &all))
}

/// The person's own message into such a session. Only what a person sent comes here: nothing in the app writes by itself.
pub(crate) fn write_into(app: &AppHandle, id: &str, text: &str) -> Result<(), String> {
    let texts = strings(app);
    // Asked again, right before: the session may have changed since the field was drawn.
    let sent = takes_messages(app, id) && app.state::<claudepult_core::inbox::Tokens>().send(id, text).is_ok();
    if !sent {
        return Err(texts.t("Сообщение не отправлено: сессия там закрылась или не отвечает.").to_owned());
    }
    let project = local(id).map(|(s, _)| s.display_project()).unwrap_or_default();
    record_other(id, &project, texts.t("Сообщение в открытую сессию").to_owned());
    Ok(())
}

fn all_closed() -> Vec<Session> {
    sessions::load_closed(&paths::sessions_dir(), Utc::now(), process::is_alive)
}

fn closed_marked(loaded: Vec<Session>) -> (Vec<Session>, Vec<Session>) {
    let _guard = MARKS.lock().unwrap_or_else(|e| e.into_inner());
    Marks::load(&session_marks::file()).closed(loaded)
}

/// The sessions closed a while ago that can go on (the Mac's `closedItems`): the pinned ones, then the newest of each
/// agent.
pub(crate) fn closed() -> Vec<Session> {
    closed_marked(all_closed()).0
}

/// «Недавно завершённые», for the panel: of every agent whose command line goes on with a session.
fn resumable_here() -> Vec<Session> {
    let mut found: Vec<Session> = closed().into_iter().filter(|s| matches!(s.agent.as_deref(), None | Some("claude" | "codex" | "antigravity"))).collect();
    found.truncate(sessions::RESUMABLE_COUNT);
    found
}

/// A closed session «Продолжить здесь» is offered for (the Mac's `isResumable`): Claude Code's or Codex's, in a folder
/// of its own — in the home folder or above it a phone's message would reach all the person's files. Whether somebody
/// opened it meanwhile is asked when it is resumed (`Hosted::resume`).
pub(crate) fn can_resume(session: &Session, state: State, hosted: &crate::hosted::Hosted) -> bool {
    let folder = Path::new(&session.cwd);
    state == State::Ended
        && matches!(session.agent.as_deref(), None | Some("claude" | "codex" | "antigravity"))
        && !session.cwd.is_empty()
        && !hosted.is_hosted(&session.id)
        && paths::is_session_folder(folder, &dirs::home_dir().unwrap_or_default())
        && folder.is_dir()
}

/// A background task goes on with this session now.
pub(crate) fn runs_in_background(app: &AppHandle, id: &str) -> bool {
    app.state::<Runs>().list().iter().any(|run| run.is_running() && (run.id == id || run.continues() == Some(id)))
}

/// Changes the marks file; the known sessions keep it from growing for good.
fn change_marks(change: impl FnOnce(&mut Marks)) -> Result<(), String> {
    let known = sessions::recorded(&paths::sessions_dir());
    let _guard = MARKS.lock().unwrap_or_else(|e| e.into_inner());
    let file = session_marks::file();
    let mut marks = Marks::load(&file);
    change(&mut marks);
    marks.keep_only(&known);
    marks.save(&file)
}

/// Gives one of this computer's sessions the person's own title; an empty one takes it away. False — not this
/// computer's (the Mac's `SessionStore.rename`).
pub(crate) fn rename(app: &AppHandle, id: &str, text: &str) -> bool {
    let Some((session, _)) = local(id) else { return false };
    let title = session_marks::title(text);
    if change_marks(|marks| match &title {
        Some(title) => drop(marks.titles.insert(id.to_owned(), title.clone())),
        None => drop(marks.titles.remove(id)),
    })
    .is_err()
    {
        return false;
    }
    let texts = strings(app);
    let project = session.display_project();
    let says = match &title {
        Some(title) => texts.format("Сессия «%@» названа «%@»", &[&project, title]),
        None => texts.format("У сессии «%@» убрано своё название", &[&project]),
    };
    record_other(id, &project, says);
    let _ = app.emit("sessions-changed", ());
    true
}

/// Takes one of this computer's sessions out of the lists, here and on every device, until it works again.
pub(crate) fn hide(app: &AppHandle, id: &str) -> bool {
    let Some((session, _)) = local(id) else { return false };
    if change_marks(|marks| {
        marks.hidden.insert(id.to_owned(), session_marks::to_reference(Utc::now()));
        marks.pinned.remove(id);
    })
    .is_err() {
        return false;
    }
    let project = session.display_project();
    record_other(id, &project, strings(app).format("Сессия «%@» скрыта", &[&project]));
    let _ = app.emit("sessions-changed", ());
    true
}

pub(crate) fn record_other(id: &str, project: &str, says: String) {
    use claudepult_core::journal::{self, Entry, Kind};
    eprintln!("{says}");
    journal::record(Kind::Other, Entry::new().key(journal::session_key(id)).project(project).detail(says));
}

#[tauri::command]
pub fn session_rename(app: AppHandle, id: String, title: String) -> Result<(), String> {
    rename(&app, &id, &title).then_some(()).ok_or_else(|| strings(&app).t("Не получилось").to_owned())
}

#[tauri::command]
pub fn session_hide(app: AppHandle, id: String) -> Result<(), String> {
    hide(&app, &id).then_some(()).ok_or_else(|| strings(&app).t("Не получилось").to_owned())
}

/// «Закрепить» / «Открепить».
#[tauri::command]
pub fn session_pin(app: AppHandle, id: String, pinned: bool) -> Result<(), String> {
    pin(&app, &id, pinned).then_some(()).ok_or_else(|| strings(&app).t("Не получилось").to_owned())
}

/// «Вернуть»: one hidden session back in the lists.
#[tauri::command]
pub fn session_restore(app: AppHandle, id: String) -> Result<(), String> {
    restore(&app, &id).then_some(()).ok_or_else(|| strings(&app).t("Не получилось").to_owned())
}

/// «Завершить»: a session AI Hub Bar runs ends; its conversation stays.
#[tauri::command]
pub fn session_end(app: AppHandle, id: String) {
    app.state::<crate::hosted::Hosted>().end(&id);
}

/// «Вернуть все»: every hidden session back in the lists.
#[tauri::command]
pub fn sessions_show_hidden(app: AppHandle) -> Result<(), String> {
    change_marks(|marks| marks.hidden.clear())?;
    record_other("", "", strings(&app).t("Скрытые сессии снова в списке").to_owned());
    let _ = app.emit("sessions-changed", ());
    Ok(())
}

/// «Удалить переписку…»: asks first, then an ended session of this computer has its conversation file put in the
/// Recycle Bin and its row taken away (the Mac's `deleteConversation`). A paired device asks the person itself
/// (`session.delete`).
#[tauri::command]
pub async fn session_delete(app: AppHandle, id: String) -> Result<(), String> {
    use tauri_plugin_dialog::{DialogExt, MessageDialogButtons, MessageDialogKind, MessageDialogResult};
    let texts = strings(&app);
    let (session, _) = deletable(&app, &id)?;
    let delete = texts.t("Удалить в Корзину").to_owned();
    let name = session.title.clone().or(session.task.clone()).unwrap_or_else(|| session.display_project());
    let answer = app
        .dialog()
        .message(texts.format("Переписка сессии «%@» уйдёт в Корзину, а сессия — из списков. Продолжить её потом будет нельзя.", &[&name]))
        .title(texts.t("Удалить переписку?"))
        .kind(MessageDialogKind::Warning)
        .buttons(MessageDialogButtons::OkCancelCustom(delete.clone(), texts.t("Отмена").to_owned()))
        .blocking_show_with_result();
    let chosen = match answer {
        MessageDialogResult::Custom(label) => label == delete,
        MessageDialogResult::Ok | MessageDialogResult::Yes => true,
        _ => false,
    };
    if !chosen {
        return Ok(());
    }
    delete_conversation(&app, &id)
}

/// The session may lose its conversation: this computer's, ended, not run by AI Hub Bar.
fn deletable(app: &AppHandle, id: &str) -> Result<(Session, State), String> {
    let texts = strings(app);
    let found = local(id).ok_or_else(|| texts.t("Переписку удаляют на том компьютере, где идёт сессия.").to_owned())?;
    if found.1 != State::Ended || app.state::<crate::hosted::Hosted>().is_hosted(id) {
        return Err(texts.t("Сессия ещё идёт: сначала завершите её.").to_owned());
    }
    Ok(found)
}

/// This computer's hidden sessions, for `sessions.archived`.
pub(crate) fn hidden() -> Vec<(Session, State)> {
    let mut hidden = marked().1;
    hidden.extend(closed_marked(all_closed()).1.into_iter().map(|s| (s, State::Ended)));
    hidden
}

/// Pins one of this computer's sessions above the others, or lets it go.
pub(crate) fn pin(app: &AppHandle, id: &str, pinned: bool) -> bool {
    let Some((session, _)) = local(id) else { return false };
    if change_marks(|marks| {
        if pinned {
            marks.pinned.insert(id.to_owned());
        } else {
            marks.pinned.remove(id);
        }
    })
    .is_err()
    {
        return false;
    }
    let project = session.display_project();
    let texts = strings(app);
    let says = if pinned { texts.format("Сессия «%@» закреплена", &[&project]) } else { texts.format("Сессия «%@» откреплена", &[&project]) };
    record_other(id, &project, says);
    let _ = app.emit("sessions-changed", ());
    true
}

/// One hidden session back in the lists.
pub(crate) fn restore(app: &AppHandle, id: &str) -> bool {
    let Some((session, _)) = local(id) else { return false };
    if change_marks(|marks| { marks.hidden.remove(id); }).is_err() {
        return false;
    }
    let project = session.display_project();
    record_other(id, &project, strings(app).format("Сессия «%@» снова в списке", &[&project]));
    let _ = app.emit("sessions-changed", ());
    true
}

pub(crate) fn delete_conversation(app: &AppHandle, id: &str) -> Result<(), String> {
    let (session, _) = deletable(app, id)?;
    if let Some((transcript, _)) = claudepult_core::transcript::file_of(&session) {
        claudepult_core::notes::trash(&transcript)?;
    }
    let _ = std::fs::remove_file(paths::sessions_dir().join(format!("{id}.json")));
    change_marks(|marks| {
        marks.titles.remove(id);
        marks.hidden.remove(id);
        marks.pinned.remove(id);
    })?;
    let project = session.display_project();
    record_other(id, &project, strings(app).format("Переписка сессии «%@» удалена в Корзину", &[&project]));
    let _ = app.emit("sessions-changed", ());
    Ok(())
}

/// The newest open request of each session that still waits: answered in Claude, it is over.
pub(crate) fn open_requests(shown: &[(Session, State)]) -> HashMap<String, Request> {
    let now = Utc::now().timestamp_millis() as f64 / 1000.0;
    let mut open = approvals::by_session(approvals::requests(&paths::approvals_dir(), now, process::is_alive));
    open.retain(|session_id, _| shown.iter().any(|(s, state)| &s.id == session_id && *state == State::Waiting));
    open
}

impl Sessions {
    /// The states of the sessions shown now.
    pub fn states(&self) -> Vec<State> {
        self.seen.lock().unwrap().iter().map(|s| s.1).collect()
    }

    pub fn start(&self, app: AppHandle) {
        let this = self.clone();
        std::thread::spawn(|| loop {
            sessions::delete_old(&paths::sessions_dir(), Utc::now(), &Marks::load(&session_marks::file()).pinned);
            std::thread::sleep(std::time::Duration::from_secs(3600));
        });
        std::thread::spawn(move || loop {
            // The hooks wait for an answer only while this is fresh.
            approvals::touch_alive(&paths::approvals_dir());
            app.state::<claudepult_core::inbox::Tokens>().prune();
            let shown = shown();
            let open = open_requests(&shown);
            let seen: Seen = shown
                .iter()
                .map(|(s, state)| (s.id.clone(), *state, s.updated_at.timestamp(), open.get(&s.id).map(|r| r.id.clone())))
                .collect();
            // Quiet is a matter of time, not of a changed file: looked at on every pass.
            this.announce_stuck(&app, &shown);
            let changed = *this.seen.lock().unwrap() != seen;
            if changed {
                journal_sessions(&this.seen.lock().unwrap(), &shown);
                *this.seen.lock().unwrap() = seen;
                this.update_attention(&app);
                this.announce(&app, &open);
                this.announce_full_context(&app, &shown);
                let _ = app.emit("sessions-changed", ());
            }
            std::thread::sleep(std::time::Duration::from_secs(3));
        });
    }

    /// The tray icon's dot: a session here or on another computer waits for an answer.
    pub fn update_attention(&self, app: &AppHandle) {
        let waiting = self.states().contains(&State::Waiting) || app.state::<crate::remote::Remote>().any_waiting(app) || app.state::<crate::links::Links>().any_waiting(app);
        if self.attention.swap(waiting, Ordering::Relaxed) != waiting {
            app.state::<Limits>().update_tray(app);
        }
    }

    /// «Агент мог застрять»: a working session quiet for twenty minutes, or one running the same command again and
    /// again — a notification each time, as on the Mac.
    fn announce_stuck(&self, app: &AppHandle, shown: &[(Session, State)]) {
        let alerts = self.stuck.lock().unwrap().evaluate(shown, Utc::now());
        // An alert stays while its session still works.
        self.stuck_alerts.lock().unwrap().retain(|id, _| shown.iter().any(|(session, state)| &session.id == id && *state == State::Running));
        if alerts.is_empty() {
            return;
        }
        let texts = strings(app);
        for alert in alerts {
            let Some((session, _)) = shown.iter().find(|(s, _)| s.id == alert.session_id) else { continue };
            eprintln!("session {} may be stuck", session.id);
            let (title, body) = (claudepult_core::stuck::title(&texts, session), claudepult_core::stuck::body(&texts, &alert.reason));
            self.stuck_alerts.lock().unwrap().insert(session.id.clone(), StuckAlert { at: Utc::now().timestamp(), title: title.clone(), body: body.clone() });
            let _ = app.notification().builder().title(title).body(body).show();
        }
    }

    /// The alerts kept for the phone, by session id.
    pub fn stuck_alerts(&self) -> HashMap<String, StuckAlert> {
        self.stuck_alerts.lock().unwrap().clone()
    }

    /// Once per session: the context is nearly full, Claude will soon compact the conversation.
    fn announce_full_context(&self, app: &AppHandle, shown: &[(Session, State)]) {
        let mut told = self.context_notified.lock().unwrap();
        for (session, state) in shown {
            if *state == State::Ended || told.contains(&session.id) {
                continue;
            }
            let Some(context) = context_of(session).filter(|part| *part >= token_usage::CONTEXT_NOTIFY_AT) else { continue };
            told.insert(session.id.clone());
            let texts = strings(app);
            let percent = ((context * 100.0).round() as i64).to_string();
            let _ = app
                .notification()
                .builder()
                .title(texts.format("Контекст почти заполнен — %@", &[&session.display_project()]))
                .body(texts.format("≈ %lld %%: скоро Claude сожмёт историю. Если задача большая — лучше начать новую сессию с кратким итогом.", &[&percent]))
                .show();
        }
        told.retain(|id| shown.iter().any(|(session, _)| &session.id == id));
    }

    /// One notification per new request; the answer is in the panel (buttons in the notification itself are not
    /// checked on Windows yet, SPEC-windows §11.4).
    fn announce(&self, app: &AppHandle, open: &HashMap<String, Request>) {
        let mut notified = self.notified.lock().unwrap();
        let texts = strings(app);
        for request in open.values() {
            if notified.insert(request.id.clone()) {
                approvals::journal_asked(request, None);
                let title = request.title(&texts);
                let body = match &request.project {
                    Some(project) if !project.is_empty() => format!("{project} · {}", request.text()),
                    _ => request.text(),
                };
                let _ = app.notification().builder().title(title).body(body).show();
            }
        }
        notified.retain(|id| open.values().any(|r| &r.id == id));
    }
}

/// «Журнал»: a session seen for the first time while it is open, and one seen going from open to over (the Mac's
/// `SessionStore.journal`). A background task's session is told as the task (`journal::load`).
fn journal_sessions(before: &Seen, after: &[(Session, State)]) {
    use claudepult_core::journal::{self, Entry, Kind, Origin};
    for (session, state) in after {
        let was = before.iter().find(|(id, ..)| id == &session.id).map(|(_, state, ..)| *state);
        let kind = match (was, state) {
            (None, s) if *s != State::Ended => Kind::SessionStarted,
            (Some(w), State::Ended) if w != State::Ended => Kind::SessionEnded,
            _ => continue,
        };
        let mut entry = Entry::new()
            .by(if kind == Kind::SessionStarted { Origin::HERE } else { Origin::APP })
            .key(journal::session_key(&session.id))
            .project(session.display_project())
            .detail(session.agent_name());
        if let Some(task) = session.task.as_deref().filter(|t| !t.trim().is_empty()) {
            entry = entry.title(task);
        }
        let at = match kind {
            Kind::SessionStarted => session.started_at.unwrap_or_else(Utc::now),
            _ => Utc::now(),
        };
        journal::record_at(kind, entry, at.timestamp_millis() as f64 / 1000.0);
    }
}

/// On quit: the waiting hooks give up at once and Claude's own dialog is the only one.
pub fn stop() {
    approvals::stop_alive(&paths::approvals_dir());
}

/// How full the session's context is, from its journal; None without one.
pub(crate) fn context_of(session: &Session) -> Option<f64> {
    token_usage::context_fraction(Path::new(session.transcript_path.as_deref()?))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RequestRow {
    id: String,
    /// Nobody waits for the answer after this (milliseconds since 1970).
    until: i64,
    tool: String,
    title: String,
    text: String,
    /// A question with options asked on this computer: answered by choosing (`answer_request`).
    questions: Option<Vec<approvals::Question>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionRow {
    pub(crate) id: String,
    project: String,
    /// The worktree's name when the session or run works in one of the project's worktrees.
    worktree: Option<String>,
    state: &'static str,
    state_title: String,
    detail: Option<String>,
    progress: Option<String>,
    /// «контекст 82 %» once the context is 70 % full, and whether it is nearly full (90 %).
    context: Option<String>,
    context_full: bool,
    /// «тихо 14 мин»: working, but no tool call for ten minutes.
    quiet: Option<String>,
    /// A permission request to answer from the panel.
    request: Option<RequestRow>,
    /// A background run (`runs.rs`): it can be stopped while it runs, its log read.
    run: Option<RunRow>,
    /// «Изменения: файлов: 3 +120 −8» — what it changed in its folder, by git.
    changes: Option<crate::changes::ChangesRow>,
    /// A background run on another computer: «Остановить», «Журнал», «Продолжить в Терминале».
    remote_run: Option<RemoteRunRow>,
    /// Another computer's session (over SSH): that computer's name, its id in Settings and its colour (`remote::COLORS`).
    machine: Option<String>,
    machine_id: Option<String>,
    machine_color: Option<usize>,
    /// That computer is linked over the internet (`links.rs`), not reached over SSH: no terminal there.
    linked: bool,
    /// «Переписка»: this computer's session with a conversation file to read.
    conversation: bool,
    /// The person's own name for this computer's session (`session_marks`).
    title: Option<String>,
    /// «Переименовать…», «Скрыть» and the rest: only this computer's sessions.
    manage: Option<ManageRow>,
    info: RowInfo,
}

/// What the main window says about the chosen row beyond the panel's line. Times are milliseconds since 1970.
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct RowInfo {
    agent: Option<&'static str>,
    /// What the session was asked; a run's task.
    task: Option<String>,
    /// What the agent does now.
    action: Option<String>,
    started: Option<i64>,
    updated: Option<i64>,
    /// How full the context is, from 0 to 1, however little.
    context: Option<f64>,
    todos: Vec<sessions::Todo>,
    /// A finished run's answer.
    summary: Option<String>,
    /// Closed, and goes on from «Переписка».
    resumable: bool,
}

impl RowInfo {
    fn of(session: &Session, state: State, context: Option<f64>, texts: &claudepult_core::i18n::Strings) -> RowInfo {
        RowInfo {
            agent: Some(session.agent_name()),
            task: session.task.clone(),
            action: matches!(state, State::Running | State::Unknown).then(|| session.action_text(texts)).flatten(),
            started: session.started_at.map(|at| at.timestamp_millis()),
            updated: (session.updated_at > chrono::DateTime::<Utc>::MIN_UTC).then(|| session.updated_at.timestamp_millis()),
            context,
            todos: session.todos.clone(),
            summary: None,
            resumable: false,
        }
    }

    fn of_run(run: &Run) -> RowInfo {
        RowInfo {
            agent: Some(run.agent_title()),
            task: Some(run.task.clone()),
            started: Some(run.started_at.timestamp_millis()),
            updated: Some(run.finished_at.unwrap_or(run.started_at).timestamp_millis()),
            summary: run.summary.clone().filter(|text| !text.trim().is_empty()),
            ..RowInfo::default()
        }
    }
}

pub(crate) fn request_row(request: Request, texts: &claudepult_core::i18n::Strings) -> RequestRow {
    RequestRow {
        until: ((request.created + hooks::APPROVAL_WAIT_SECONDS as f64) * 1000.0) as i64,
        title: request.title(texts),
        text: request.text(),
        questions: request.questions.clone(),
        tool: request.tool,
        id: request.id,
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ManageRow {
    /// «Завершить»: a session AI Hub Bar runs, not ended.
    end: bool,
    /// «Удалить переписку…»: ended, not run here, with a conversation file.
    delete: bool,
    /// Above the others: «Открепить» instead of «Закрепить».
    pinned: bool,
}

/// One hidden session, with «Вернуть».
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HiddenRow {
    id: String,
    project: String,
    /// Its title, or what it was asked.
    detail: Option<String>,
    ago: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RunRow {
    id: String,
    running: bool,
    /// Held by the limit guard: «Продолжить сейчас».
    paused: bool,
    /// «Передать Codex»: a Claude run that is paused or ended badly, with Codex installed.
    handover: bool,
    /// «Проверить в …»: who would read this finished run's work.
    review: Option<&'static str>,
    /// «Сравнить с …»: the other service of its pair.
    compare: Option<&'static str>,
    pull_request: Option<String>,
    /// «Что изменилось»: the project and the start (RFC 3339) of a finished run that has a version before it.
    changes: Option<(String, String)>,
    /// «1,2 млн токенов · ≈ $1.70 по ценам API»: what a finished run used.
    usage: Option<String>,
}

/// Small sums keep their cents: a short task costs a fraction of a cent, a long one dollars.
fn money(dollars: f64) -> String {
    let digits = if dollars >= 100.0 { 0 } else if dollars >= 1.0 { 2 } else if dollars >= 0.01 { 3 } else { 4 };
    format!("${dollars:.digits$}")
}

/// What a finished run used, in the panel's words. On a subscription nothing is charged: the sum says what the same work
/// costs through the API. Codex names no cost, so the person's OpenAI price counts for it.
fn usage_line(texts: &claudepult_core::i18n::Strings, run: &Run, services: &serde_json::Value) -> Option<String> {
    let usage = run.usage.as_ref()?;
    let tokens = texts.format("%@ токенов", &[&token_usage::tokens_text(usage.tokens(), texts)]);
    let price = claudepult_core::ai::price(services, if run.is_codex() { "openai" } else { "anthropic" });
    Some(match usage.cost_at(price).filter(|cost| *cost > 0.0) {
        Some(cost) => format!("{tokens} · {}", texts.format("≈ %@ по ценам API", &[&money(cost)])),
        None => tokens,
    })
}

/// A Codex run's thread: saved when it ended, else from its log's first lines while it works.
fn codex_thread(run: &Run) -> Option<String> {
    if let Some(thread) = run.other.get("threadID").and_then(|v| v.as_str()) {
        return Some(thread.to_owned());
    }
    let log = std::fs::read_to_string(run.log_path(&paths::runs_dir())).ok()?;
    claudepult_core::runs::codex::thread_id(&log)
}

fn state_key(state: State) -> &'static str {
    match state {
        State::Waiting => "waiting",
        State::Running => "running",
        State::Error => "error",
        State::Done => "done",
        State::Ended => "ended",
        State::Unknown => "unknown",
    }
}

/// A finished run's state in the sessions' words: its own result is more precise than the hook's «готово».
fn run_state(run: &Run) -> State {
    match run.state {
        RunState::Running => State::Running,
        RunState::Succeeded => State::Done,
        RunState::Failed => State::Error,
        RunState::Stopped | RunState::TimedOut => State::Ended,
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ResumableRow {
    id: String,
    project: String,
    task: Option<String>,
    /// «2 ч назад».
    ago: String,
    /// The task and «Продолжить в Терминале · folder».
    hint: String,
    title: Option<String>,
    manage: ManageRow,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionsView {
    /// «Недавно завершённые»: finished sessions a click continues in a terminal.
    resumable: Vec<ResumableRow>,
    pub(crate) rows: Vec<SessionRow>,
    /// None of the agents here writes its sessions down: «claude» — Claude Code is installed and its hooks are
    /// missing, «none» — no agent's are there.
    untracked: Option<&'static str>,
    /// Background tasks running now, paused ones included: «Остановить все» from two on.
    running_runs: usize,
    /// «Показать скрытые · N».
    hidden: Vec<HiddenRow>,
}

/// One of this computer's sessions; what it changed is added for the ones in the list.
fn local_row(hosted: &crate::hosted::Hosted, texts: &claudepult_core::i18n::Strings, session: &Session, state: State, request: Option<Request>) -> SessionRow {
    let full = if state == State::Ended { None } else { context_of(session) };
    let context = full.filter(|part| *part >= token_usage::CONTEXT_WARN_AT);
    let conversation = claudepult_core::transcript::file_of(session).is_some();
    let running_here = hosted.is_hosted(&session.id);
    SessionRow {
        manage: Some(ManageRow { end: running_here && state != State::Ended, delete: state == State::Ended && !running_here && conversation, pinned: session.pinned }),
        title: session.title.clone(),
        conversation,
        context: context.map(|part| texts.format("контекст %lld %%", &[&((part * 100.0).round() as i64).to_string()])),
        context_full: context.is_some_and(|part| part >= token_usage::CONTEXT_NOTIFY_AT),
        quiet: claudepult_core::stuck::row_quiet_minutes(session, state, Utc::now()).map(|minutes| texts.format("тихо %lld мин", &[&minutes.to_string()])),
        request: request.map(|r| request_row(r, texts)),
        id: session.id.clone(),
        project: session.display_project(),
        worktree: session.worktree_name(),
        state: state_key(state),
        state_title: state.title(texts),
        // While it waits, what it waits for; while it works, what it does now.
        detail: match state {
            State::Waiting => session.message.clone(),
            State::Running => session.action_text(texts),
            _ => None,
        },
        progress: session.progress.map(|(done, total)| format!("{done}/{total}")),
        run: None,
        changes: None,
        info: RowInfo { resumable: can_resume(session, state, hosted), ..RowInfo::of(session, state, full, texts) },
        linked: false,
                remote_run: None,
        machine: None,
        machine_id: None,
        machine_color: None,
    }
}

/// «Можно продолжить» in the main window: this computer's closed sessions, each agent's newest.
pub(crate) fn closed_rows(app: &AppHandle) -> Vec<SessionRow> {
    let texts = strings(app);
    let hosted = app.state::<crate::hosted::Hosted>();
    closed().iter().map(|session| local_row(&hosted, &texts, session, State::Ended, None)).collect()
}

#[tauri::command]
pub fn sessions_view(app: AppHandle) -> SessionsView {
    let texts = strings(&app);
    let shown = shown();
    let mut open = open_requests(&shown);
    let hosted = app.state::<crate::hosted::Hosted>();
    let runs = app.state::<Runs>().list();
    let changes = app.state::<crate::changes::ChangesStore>();
    let mut rows: Vec<SessionRow> = shown
        .into_iter()
        .map(|(session, state)| {
            let found = changes.get(&app, &session.cwd, session.started_at);
            let row = local_row(&hosted, &texts, &session, state, open.remove(&session.id));
            SessionRow { changes: found.map(|found| crate::changes::row(&texts, &session.cwd, &found)), ..row }
        })
        .collect();
    // Background runs: on their hook session's row (same id), or a row of their own while they run and for a while after.
    let now = Utc::now();
    let has_codex = app.state::<crate::services::Agents>().found().iter().any(|agent| agent.id == "codex");
    let services = app.state::<crate::AppState>().settings.lock().unwrap().services();
    for run in &runs {
        let review = run.can_review(&runs).then(|| if run.reviewer_is_codex() { "Codex" } else { "Claude Code" }).filter(|reviewer| *reviewer != "Codex" || has_codex);
        let row = RunRow { id: run.id.clone(), running: run.is_running(), paused: run.is_paused(), handover: has_codex && run.can_hand_over(), review, compare: claudepult_core::pair_compare::partner(run, &runs).map(Run::agent_title), pull_request: run.pull_request_url.clone(), changes: None, usage: (!run.is_running()).then(|| usage_line(&texts, run, &services)).flatten() };
        let row = RunRow { changes: (!run.is_running() && crate::versions::has_before(&app, std::path::Path::new(&run.project_path), run.started_at)).then(|| (run.project_path.clone(), run.started_at.to_rfc3339())), ..row };
        // Codex's hook names its session by Codex's thread, not by the run.
        let thread = run.is_codex().then(|| codex_thread(run)).flatten();
        if let Some(existing) = rows.iter_mut().find(|r| r.id == run.id || thread.as_deref() == Some(r.id.as_str())) {
            if run.is_paused() || !run.is_running() {
                existing.quiet = None;
            }
            if run.is_paused() {
                existing.detail = Some(texts.t("на паузе до сброса лимита").to_owned());
            }
            if !run.is_running() {
                let state = run_state(run);
                existing.state = state_key(state);
                existing.state_title = state.title(&texts);
                existing.detail = Some(runs::outcome_text(&texts, run));
            }
            existing.info = RowInfo { todos: std::mem::take(&mut existing.info.todos), context: existing.info.context, action: existing.info.action.take(), ..RowInfo::of_run(run) };
            existing.run = Some(row);
            continue;
        }
        let recent = run.finished_at.is_none_or(|at| (now - at).num_minutes() < sessions::KEEP_ENDED_MINUTES);
        if run.is_running() || recent {
            let state = run_state(run);
            rows.push(SessionRow {
                conversation: false,
                title: None,
                manage: None,
                id: run.id.clone(),
                project: crate::runs::project_label(run),
                worktree: run.worktree_branch.as_ref().and_then(|_| sessions::worktree_name(&run.folder)),
                state: state_key(state),
                state_title: state.title(&texts),
                detail: Some(if run.is_running() && !run.is_paused() { run.task.clone() } else { runs::outcome_text(&texts, run) }),
                progress: None,
                context: None,
                context_full: false,
                quiet: None,
                request: None,
                run: Some(row),
                info: RowInfo::of_run(run),
                changes: changes.get(&app, &run.folder, Some(run.started_at)).map(|found| crate::changes::row(&texts, &run.folder, &found)),
                linked: false,
                remote_run: None,
                machine: None,
                machine_id: None,
                machine_color: None,
            });
        }
    }
    rows.extend(remote_rows(&app, &texts));
    rows.extend(linked_rows(&app, &texts, |row| crate::links::is_shown(row)));
    let resumable = resumable_here()
        .into_iter()
        .map(|session| {
            let folder = texts.format("Продолжить в Терминале · %@", &[&session.cwd]);
            ResumableRow {
                hint: match &session.task {
                    Some(task) => format!("{task}\n{folder}"),
                    None => folder,
                },
                id: session.id.clone(),
                project: session.display_project(),
                ago: claudepult_core::projects::ago(&texts, session.updated_at, now),
                manage: ManageRow { end: false, delete: claudepult_core::transcript::file_of(&session).is_some(), pinned: session.pinned },
                title: session.title,
                task: session.task,
            }
        })
        .collect();
    let hidden = hidden()
        .into_iter()
        .map(|(session, _)| HiddenRow { id: session.id.clone(), project: session.display_project(), ago: claudepult_core::projects::ago(&texts, session.updated_at, now), detail: session.title.or(session.task) })
        .collect();
    SessionsView { resumable, rows, untracked: untracked(&app), running_runs: runs.iter().filter(|run| run.is_running()).count(), hidden }
}

/// Whose sessions are missing from the list for want of hooks (`SessionsView::untracked`).
fn untracked(app: &AppHandle) -> Option<&'static str> {
    let root = projects_root(app);
    untracked_of(
        hook_status(&root) != HookStatus::NotInstalled,
        || claudepult_core::launch::find_claude().is_some(),
        || Agent::Codex.status(&root) != HookStatus::NotInstalled || Agent::Copilot.status(&root) != HookStatus::NotInstalled,
    )
}

fn untracked_of(claude_hooks: bool, claude: impl Fn() -> bool, others: impl Fn() -> bool) -> Option<&'static str> {
    if claude_hooks {
        None
    } else if claude() {
        Some("claude")
    } else {
        (!others()).then_some("none")
    }
}

/// A click on a finished session: the agent goes on with it in a terminal window in its folder. Only sessions the list
/// offers.
#[tauri::command]
pub fn resume_session(app: AppHandle, id: String) -> Result<(), String> {
    let texts = strings(&app);
    let session = resumable_here().into_iter().find(|s| s.id == id).ok_or("unknown session")?;
    if crate::hosted::is_open(&id) == Some(true) {
        return Err(crate::hosted::Refusal::Open.text(&texts));
    }
    if !approvals::is_valid_id(&id) {
        return Err("bad session".into());
    }
    let (program, how) = match session.agent.as_deref() {
        Some(agent @ ("codex" | "antigravity")) => {
            let kind = claudepult_core::agents::kind(agent).ok_or("unknown agent")?;
            let program = claudepult_core::agents::detect(kind).ok_or_else(|| texts.format("%@ не установлен", &[kind.title]))?;
            (program, if agent == "codex" { "resume" } else { "--conversation" })
        }
        _ => (claudepult_core::launch::find_claude().ok_or_else(|| texts.t("Claude Code не установлен").to_owned())?, "--resume"),
    };
    eprintln!("resume session {id}");
    claudepult_core::launch::open_in_terminal(Path::new(&session.cwd), &program, &[how, &session.id]).map_err(|e| texts.format("Не удалось открыть Терминал: %@", &[&e]))
}

/// «Разрешить» / «Отклонить» from the panel; `machine` — a request on another computer, answered over SSH. An error
/// leaves the request open: answer again or in the agent.
#[tauri::command(async)]
pub fn decide_request(app: AppHandle, id: String, allow: bool, machine: Option<String>) -> Result<(), String> {
    let asked = asked_request(&app, &id, machine.as_deref());
    match &machine {
        Some(machine) if machine.starts_with(crate::links::PREFIX) => app.state::<crate::links::Links>().decide(&app, machine, &id, allow, None)?,
        Some(machine) => app.state::<crate::remote::Remote>().decide(&app, machine, &id, allow)?,
        None => approvals::decide(&paths::approvals_dir(), &id, allow).map_err(|e| e.to_string())?,
    }
    if let Some((request, computer)) = asked {
        approvals::journal_answered(&request, computer.as_deref(), allow);
    }
    let _ = app.emit("sessions-changed", ());
    Ok(())
}

/// The choices for a question with options, one text per question: a hosted session's card, here or on a linked
/// computer. An error leaves the question open.
#[tauri::command(async)]
pub fn answer_request(app: AppHandle, id: String, answers: Vec<String>, machine: Option<String>) -> Result<(), String> {
    let (request, computer) = asked_request(&app, &id, machine.as_deref()).ok_or("unknown request")?;
    let count = request.questions.as_ref().map_or(0, Vec::len);
    let answers: Vec<String> = answers.into_iter().map(|a| a.trim().chars().take(approvals::Question::ANSWER_LIMIT).collect()).collect();
    if count == 0 || answers.len() != count || answers.iter().any(String::is_empty) {
        return Err("invalid answers".into());
    }
    match &machine {
        Some(machine) => app.state::<crate::links::Links>().decide(&app, machine, &id, true, Some(&answers))?,
        None => approvals::answer(&paths::approvals_dir(), &id, &answers).map_err(|e| e.to_string())?,
    }
    approvals::journal_chosen(&request, computer.as_deref());
    let _ = app.emit("sessions-changed", ());
    Ok(())
}

/// The open request with this id, here or on that computer, with the computer's name: for «Журнал».
pub(crate) fn asked_request(app: &AppHandle, id: &str, machine: Option<&str>) -> Option<(Request, Option<String>)> {
    match machine {
        None => open_requests(&shown()).into_values().find(|r| r.id == id).map(|r| (r, None)),
        Some(machine) if machine.starts_with(crate::links::PREFIX) => app.state::<crate::links::Links>().request(machine, id).map(|(r, name)| (r, Some(name))),
        Some(machine) => {
            let list = crate::remote::machines(app);
            let computer = list.iter().find(|m| m.id == machine).map(|m| m.title());
            app.state::<crate::remote::Remote>().open_requests(&list).into_iter().find(|(m, r)| m == machine && r.id == id).map(|(_, r)| (r, computer))
        }
    }
}

/// The other computers' sessions (`remote.rs`), after this computer's, each marked with its computer.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteRunRow {
    id: String,
    running: bool,
    /// Finished with its folder still there: its session can go on in a terminal.
    can_continue: bool,
    /// «$0.42»: what it cost, as Claude reported.
    cost: Option<String>,
    /// «Забрать ветку»: the project here of the same name it would come into.
    fetch_into: Option<String>,
    /// What «Забрать ветку» did: `fetching`, `done` or `failed`, and its words.
    fetch_state: Option<(&'static str, String)>,
    /// Its changes were never fetched: the worktree there goes at this time (seconds since 1970).
    pending_until: Option<f64>,
    /// «Убрать с …»: finished with a branch there not removed yet; `untaken` — asked first, its changes would go.
    can_tidy: bool,
    untaken: bool,
}

fn remote_rows(app: &AppHandle, texts: &claudepult_core::i18n::Strings) -> Vec<SessionRow> {
    let mut rows = remote_session_rows(app, texts);
    let list = app.state::<crate::AppState>().settings.lock().unwrap().remote_machines.clone();
    let remote = app.state::<crate::remote::Remote>();
    for (place, machine) in list.iter().enumerate() {
        let color = crate::remote::color_index(machine, place);
        for run in remote.runs(&machine.id) {
            use claudepult_core::remote::RunState as R;
            let (state, title) = match run.state {
                R::Running => (State::Running, texts.t("в фоне").to_owned()),
                R::Succeeded => (State::Done, texts.t("готово").to_owned()),
                R::Failed => (State::Error, texts.t("ошибка").to_owned()),
                R::Stopped => (State::Ended, texts.t("остановлено").to_owned()),
            };
            let running = run.state == R::Running;
            let row = SessionRow {
                conversation: false,
                title: None,
                manage: None,
                id: run.id.clone(),
                project: run.project(),
                worktree: run.branch.clone(),
                state: state_key(state),
                state_title: title,
                detail: if running { run.task.clone() } else { run.summary.clone().filter(|s| !s.trim().is_empty()).or(run.task.clone()) },
                progress: None,
                context: None,
                context_full: false,
                quiet: None,
                request: None,
                run: None,
                info: RowInfo {
                    task: run.task.clone(),
                    started: run.started.map(|at| (at * 1000.0) as i64),
                    updated: run.finished.or(run.started).map(|at| (at * 1000.0) as i64),
                    summary: run.summary.clone().filter(|text| !text.trim().is_empty()),
                    ..RowInfo::default()
                },
                changes: None,
                linked: false,
                remote_run: Some({
                    let fetch = remote.fetch_state(&machine.id, &run.id);
                    let fetched = matches!(fetch, Some(crate::remote::FetchState::Done(..)));
                    RemoteRunRow {
                        id: run.id.clone(),
                        running,
                        can_continue: !running && run.workdir.is_some(),
                        cost: run.cost.filter(|c| *c > 0.0).map(money),
                        fetch_into: crate::remote::local_project(app, &run).filter(|_| fetch.is_none() || matches!(fetch, Some(crate::remote::FetchState::Failed(_)))).map(|p| p.name),
                        fetch_state: fetch.map(|state| match state {
                            crate::remote::FetchState::Fetching => ("fetching", texts.t("Забираю ветку…").to_owned()),
                            crate::remote::FetchState::Done(branch, project) => ("done", texts.format("Ветка %@ — в «%@» на этом компьютере", &[&branch, &project])),
                            crate::remote::FetchState::Failed(why) => ("failed", why),
                        }),
                        pending_until: run.expires.filter(|_| run.pending && !fetched),
                        can_tidy: !running && run.branch.is_some() && !run.tidied,
                        untaken: run.pending && !fetched,
                    }
                }),
                machine_color: Some(color),
                machine: Some(machine.title()),
                machine_id: Some(machine.id.clone()),
            };
            // Its session (the same id) is the run: one row, the run's, with the session's request if it asks.
            match rows.iter().position(|r| r.machine_id.as_deref() == Some(machine.id.as_str()) && r.id == run.id) {
                Some(index) => {
                    let request = rows[index].request.take();
                    rows[index] = SessionRow { request, ..row };
                }
                None => {
                    // After that computer's sessions.
                    let at = rows.iter().rposition(|r| r.machine_id.as_deref() == Some(machine.id.as_str())).map_or(rows.len(), |i| i + 1);
                    rows.insert(at, row);
                }
            }
        }
    }
    rows
}

/// The sessions of the computers linked over the internet, after the others (`links.rs`).
fn linked_rows(app: &AppHandle, texts: &claudepult_core::i18n::Strings, takes: impl Fn(&crate::links::LinkedSession) -> bool) -> Vec<SessionRow> {
    let links = app.state::<crate::links::Links>();
    links
        .sessions(app)
        .into_iter()
        .filter(takes)
        .map(|row| {
            let (session, state) = (&row.session, row.state);
            let full = row.context.filter(|_| state != State::Ended);
            let context = full.filter(|part| *part >= token_usage::CONTEXT_WARN_AT);
            SessionRow {
                conversation: row.log_rev.is_some(),
                title: session.title.clone(),
                manage: None,
                context: context.map(|part| texts.format("контекст %lld %%", &[&((part * 100.0).round() as i64).to_string()])),
                context_full: context.is_some_and(|part| part >= token_usage::CONTEXT_NOTIFY_AT),
                quiet: None,
                request: row.request.map(|r| request_row(r, texts)),
                info: RowInfo { resumable: row.resumable, ..RowInfo::of(session, state, full, texts) },
                id: session.id.clone(),
                project: session.display_project(),
                worktree: None,
                state: state_key(state),
                state_title: state.title(texts),
                detail: (state == State::Running).then(|| session.action_text(texts)).flatten(),
                progress: None,
                run: None,
                changes: None,
                linked: true,
                remote_run: None,
                machine_color: Some(links.color(app, &row.machine)),
                machine: Some(row.computer),
                machine_id: Some(row.machine),
            }
        })
        .collect()
}

/// «Можно продолжить» of the linked computers: what the panel no longer shows.
pub(crate) fn linked_closed_rows(app: &AppHandle) -> Vec<SessionRow> {
    linked_rows(app, &strings(app), |row| row.resumable && !crate::links::is_shown(row))
}

fn remote_session_rows(app: &AppHandle, texts: &claudepult_core::i18n::Strings) -> Vec<SessionRow> {
    let list = app.state::<crate::AppState>().settings.lock().unwrap().remote_machines.clone();
    let remote = app.state::<crate::remote::Remote>();
    let mut open: HashMap<(String, String), Request> =
        remote.open_requests(&list).into_iter().map(|(machine, request)| ((machine, request.session_id.clone()), request)).collect();
    remote
        .shown(&list)
        .into_iter()
        .map(|(machine, session, state, entry)| {
            let context = if state == State::Ended { None } else { entry.context.filter(|part| *part >= token_usage::CONTEXT_WARN_AT) };
            SessionRow {
                conversation: false,
                title: None,
                manage: None,
                context: context.map(|part| texts.format("контекст %lld %%", &[&((part * 100.0).round() as i64).to_string()])),
                context_full: context.is_some_and(|part| part >= token_usage::CONTEXT_NOTIFY_AT),
                // Busy with a command of its own there: not quiet, however long.
                quiet: (entry.busy != Some(true))
                    .then(|| claudepult_core::stuck::row_quiet_minutes(&session, state, Utc::now()))
                    .flatten()
                    .map(|minutes| texts.format("тихо %lld мин", &[&minutes.to_string()])),
                request: open.remove(&(machine.id.clone(), session.id.clone())).map(|r| RequestRow { questions: None, ..request_row(r, texts) }),
                info: RowInfo::of(&session, state, entry.context.filter(|_| state != State::Ended), texts),
                id: session.id.clone(),
                project: session.display_project(),
                worktree: session.worktree_name(),
                state: state_key(state),
                state_title: state.title(texts),
                detail: match state {
                    State::Waiting => session.message.clone(),
                    State::Running => session.action_text(texts),
                    _ => None,
                },
                progress: session.progress.map(|(done, total)| format!("{done}/{total}")),
                run: None,
                // Read there by its helper; its files are there, so the list is to read, not to open.
                changes: entry.changes.as_ref().filter(|changes| !changes.files.is_empty() && state != State::Ended).map(|changes| crate::changes::row(texts, "", changes)),
                linked: false,
                remote_run: None,
                machine_color: list.iter().position(|m| m.id == machine.id).map(|place| crate::remote::color_index(&machine, place)),
                machine: Some(machine.title()),
                machine_id: Some(machine.id),
            }
        })
        .collect()
}

// MARK: - Hooks

/// `claudepult-hook(.exe)` next to the app: the installer puts it there.
fn hook_program() -> Option<PathBuf> {
    let name = if cfg!(windows) { "claudepult-hook.exe" } else { "claudepult-hook" };
    Some(std::env::current_exe().ok()?.with_file_name(name))
}

/// The hook names a session's project by the projects folder, so a new folder makes installed hooks outdated.
fn command(root: &Path) -> Option<HookCommand> {
    Some(HookCommand::new(&hook_program()?, root))
}

fn settings_path() -> PathBuf {
    paths::claude_dir().join("settings.json")
}

/// On a Mac this build is for development only: the real Mac app owns `~/.claude/settings.json` there, so the
/// hooks are installed only into another `CLAUDE_CONFIG_DIR`.
fn may_install() -> bool {
    !cfg!(target_os = "macos") || std::env::var_os("CLAUDE_CONFIG_DIR").is_some()
}

fn hook_status(root: &Path) -> HookStatus {
    let Some(command) = command(root) else { return HookStatus::NotInstalled };
    match hooks::read_settings(&settings_path()) {
        Ok(Some(settings)) => hooks::status(&settings, &command),
        _ => HookStatus::NotInstalled,
    }
}

/// Claude Code's hooks are there, be it of an earlier version.
pub(crate) fn hooks_installed(app: &AppHandle) -> bool {
    hook_status(&projects_root(app)) != HookStatus::NotInstalled
}

fn status_key(status: HookStatus) -> &'static str {
    match status {
        HookStatus::Installed => "installed",
        HookStatus::NotInstalled => "notInstalled",
        HookStatus::Outdated => "outdated",
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HooksView {
    status: &'static str,
    title: String,
    may_install: bool,
    settings_path: String,
    error: Option<String>,
    /// What to do next, e.g. trusting the hooks in Codex.
    note: Option<String>,
}

fn status_title(app: &AppHandle, status: HookStatus) -> String {
    let texts = strings(app);
    match status {
        HookStatus::Installed => texts.t("установлены"),
        HookStatus::NotInstalled => texts.t("не установлены"),
        HookStatus::Outdated => texts.t("нужно обновить"),
    }
    .to_owned()
}

fn hooks_view(app: &AppHandle, error: Option<String>) -> HooksView {
    let status = hook_status(&projects_root(app));
    HooksView {
        status: status_key(status),
        title: status_title(app, status),
        may_install: may_install(),
        settings_path: settings_path().to_string_lossy().into_owned(),
        error,
        note: None,
    }
}

#[tauri::command]
pub fn hooks_state(app: AppHandle) -> HooksView {
    hooks_view(&app, None)
}

#[tauri::command]
pub fn install_hooks(app: AppHandle) -> HooksView {
    let stamp = Local::now().format("%Y%m%d-%H%M%S").to_string();
    let result = match (may_install(), command(&projects_root(&app))) {
        (true, Some(command)) => hooks::install(&settings_path(), &command, &stamp).map(|_| ()),
        _ => Err(std::io::Error::other("not here")),
    };
    if result.is_ok() {
        journal_hooks(&settings_path(), true);
    }
    let _ = app.emit("sessions-changed", ());
    hooks_view(&app, result.err().map(|e| e.to_string()))
}

#[tauri::command]
pub fn uninstall_hooks(app: AppHandle) -> HooksView {
    let stamp = Local::now().format("%Y%m%d-%H%M%S").to_string();
    let result = if may_install() { hooks::uninstall(&settings_path(), &stamp).map(|_| ()) } else { Err(std::io::Error::other("not here")) };
    if result.is_ok() {
        journal_hooks(&settings_path(), false);
    }
    let _ = app.emit("sessions-changed", ());
    hooks_view(&app, result.err().map(|e| e.to_string()))
}

/// «Журнал»: hooks put into an agent's settings file, or taken out of it.
fn journal_hooks(file: &Path, on: bool) {
    use claudepult_core::journal::{self, Entry, Kind, Outcome};
    journal::record(Kind::HooksChanged, Entry::new().title(file.to_string_lossy()).result(if on { Outcome::On } else { Outcome::Off }));
}

// MARK: - Codex and Copilot

#[derive(Clone, Copy, PartialEq)]
enum Agent {
    Codex,
    Copilot,
}

impl Agent {
    fn parse(name: &str) -> Result<Agent, String> {
        match name {
            "codex" => Ok(Agent::Codex),
            "copilot" => Ok(Agent::Copilot),
            _ => Err(format!("unknown agent {name}")),
        }
    }

    fn path(self) -> PathBuf {
        match self {
            Agent::Codex => paths::codex_dir().join("hooks.json"),
            Agent::Copilot => paths::copilot_dir().join("hooks").join("aihubbar.json"),
        }
    }

    /// On a Mac the real Mac app owns these files: only another `CODEX_HOME` / `COPILOT_HOME` (as for Claude).
    fn may_install(self) -> bool {
        !cfg!(target_os = "macos")
            || std::env::var_os(match self {
                Agent::Codex => "CODEX_HOME",
                Agent::Copilot => "COPILOT_HOME",
            })
            .is_some()
    }

    fn status(self, root: &Path) -> HookStatus {
        let Some(program) = hook_program() else { return HookStatus::NotInstalled };
        match self {
            Agent::Codex => agent_hooks::codex_status(&self.path(), &program, root),
            Agent::Copilot => agent_hooks::copilot_status(&self.path(), &program, root),
        }
    }
}

fn agent_view(app: &AppHandle, agent: Agent, error: Option<String>, note: Option<String>) -> HooksView {
    let status = agent.status(&projects_root(app));
    HooksView {
        status: status_key(status),
        title: status_title(app, status),
        may_install: agent.may_install(),
        settings_path: agent.path().to_string_lossy().into_owned(),
        error,
        note,
    }
}

#[tauri::command]
pub fn agent_hooks_state(app: AppHandle, agent: String) -> Result<HooksView, String> {
    let agent = Agent::parse(&agent)?;
    // Until trusted in `/hooks`, Codex skips them: say so while they are there.
    let note = (agent == Agent::Codex && agent.status(&projects_root(&app)) == HookStatus::Installed)
        .then(|| strings(&app).t("Готово. Теперь в codex введите /hooks и доверьте hooks AI Hub Bar — до этого Codex их пропускает.").to_owned());
    Ok(agent_view(&app, agent, None, note))
}

#[tauri::command]
pub fn install_agent_hooks(app: AppHandle, agent: String) -> Result<HooksView, String> {
    let agent = Agent::parse(&agent)?;
    let stamp = Local::now().format("%Y%m%d-%H%M%S").to_string();
    let root = projects_root(&app);
    let result = match (agent.may_install(), hook_program()) {
        (true, Some(program)) => match agent {
            Agent::Codex => agent_hooks::codex_install(&agent.path(), &program, &root, &stamp).map(|_| ()),
            Agent::Copilot => agent_hooks::copilot_install(&agent.path(), &program, &root),
        },
        _ => Err(std::io::Error::other("not here")),
    };
    if result.is_ok() {
        journal_hooks(&agent.path(), true);
    }
    let error = result.err().map(|e| e.to_string());
    let note = (agent == Agent::Codex && error.is_none())
        .then(|| strings(&app).t("Готово. Теперь в codex введите /hooks и доверьте hooks AI Hub Bar — до этого Codex их пропускает.").to_owned());
    Ok(agent_view(&app, agent, error, note))
}

#[tauri::command]
pub fn uninstall_agent_hooks(app: AppHandle, agent: String) -> Result<HooksView, String> {
    let agent = Agent::parse(&agent)?;
    let stamp = Local::now().format("%Y%m%d-%H%M%S").to_string();
    let result = if !agent.may_install() {
        Err(std::io::Error::other("not here"))
    } else {
        match agent {
            Agent::Codex => agent_hooks::codex_uninstall(&agent.path(), &stamp).map(|_| ()),
            Agent::Copilot => agent_hooks::copilot_uninstall(&agent.path()),
        }
    };
    if result.is_ok() {
        journal_hooks(&agent.path(), false);
    }
    Ok(agent_view(&app, agent, result.err().map(|e| e.to_string()), None))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Without Claude Code nobody is told to install its hooks; with it, others' hooks don't hide that its are missing.
    #[test]
    fn missing_hooks_are_named_by_what_is_installed() {
        assert_eq!(untracked_of(true, || true, || false), None);
        assert_eq!(untracked_of(false, || true, || true), Some("claude"));
        assert_eq!(untracked_of(false, || false, || true), None);
        assert_eq!(untracked_of(false, || false, || false), Some("none"));
    }
}
