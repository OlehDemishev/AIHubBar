//! «Переписка»: a session's whole conversation in a window of its own, read from the agent's file and followed live, as
//! the Mac's `SessionConversationView` (docs/specs/SPEC-remote-sessions.md stage 1). Under it, for a session AI Hub Bar
//! runs, the field to write into it and «Стоп»; a question it asks with options above the field; a session closed
//! everywhere can go on here («Продолжить здесь», stage 2). A linked computer's session (`links.rs`) is read and
//! written into over its link; one of a computer over SSH is read on that computer.

use std::sync::Mutex;

use claudepult_core::conversation::{blocks, entries, Block};
use claudepult_core::sessions::{Session, State};
use claudepult_core::transcript;
use serde::Serialize;
use tauri::{AppHandle, Manager};

use crate::sessions::RequestRow;
use crate::strings;

#[derive(Default)]
pub struct Conversations {
    cache: Mutex<transcript::Cache>,
}

/// The session with this id: one shown in the panel, or one finished a while ago.
fn find(id: &str) -> Option<(Session, State)> {
    crate::sessions::local(id)
}

/// A window per session, its label from the id (ids are uuids or Codex's thread ids) and, for another computer's, that
/// computer's.
fn label(id: &str, machine: Option<&str>) -> Option<String> {
    use claudepult_core::approvals::is_valid_id;
    match machine {
        None => is_valid_id(id).then(|| format!("conversation-{id}")),
        Some(machine) => {
            let computer = machine.strip_prefix(crate::links::PREFIX)?;
            (is_valid_id(id) && is_valid_id(computer)).then(|| format!("conversation-{computer}-{id}"))
        }
    }
}

/// Opens the session's conversation, or brings its window forward. Off the main thread: a window built there comes up
/// white (`off_main_thread`).
#[tauri::command(async)]
pub fn open_conversation(app: AppHandle, id: String, machine: Option<String>) -> Result<(), String> {
    let label = label(&id, machine.as_deref()).ok_or("bad session")?;
    if let Some(window) = app.get_webview_window(&label) {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return Ok(());
    }
    let (project, place) = match &machine {
        None => (find(&id).ok_or("unknown session")?.0.display_project(), String::new()),
        Some(machine) => (app.state::<crate::links::Links>().session(machine, &id).ok_or("unknown session")?.session.display_project(), format!("&machine={machine}")),
    };
    let texts = strings(&app);
    let title = format!("{} — {project}", texts.t("Переписка"));
    tauri::WebviewWindowBuilder::new(&app, &label, tauri::WebviewUrl::App(format!("conversation.html?session={id}{place}").into()))
        .title(title)
        .inner_size(760.0, 700.0)
        .min_inner_size(520.0, 420.0)
        .center()
        .build()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

/// The conversation of a session just started here, once its row is written (Claude's hook does that as it starts).
pub fn open_when_known(app: &AppHandle, id: String) {
    let app = app.clone();
    std::thread::spawn(move || {
        for _ in 0..60 {
            if find(&id).is_some() {
                if let Err(error) = open_conversation(app, id, None) {
                    eprintln!("conversation not opened: {error}");
                }
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
        eprintln!("session {id} started, its row didn't come");
    });
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConversationView {
    project: String,
    /// «⎇ worktree · Codex».
    detail: String,
    /// «Claude», «Codex», «Antigravity»: who the margin names.
    agent: &'static str,
    /// The file's size: blocks come again only when it moved.
    rev: Option<i64>,
    /// None — the same as at `known`.
    blocks: Option<Vec<Block>>,
    /// The session's agent keeps no file this app reads (or it isn't there yet).
    no_file: bool,
    /// The field and «Отправить»: AI Hub Bar runs it, or it is open elsewhere and takes messages (`inbox`).
    writable: bool,
    /// Open elsewhere: what the agent makes of a message from here. What is sent waits until the conversation shows it.
    inbox: Option<String>,
    /// It works now, wherever it runs.
    running: bool,
    /// It answers now: «Стоп».
    answering: bool,
    /// Closed everywhere, by Claude Code, Codex or Antigravity: «Продолжить здесь».
    resumable: bool,
    /// Closed on a linked computer: a message goes on with it there.
    resumes_with_text: bool,
    /// Nothing can be written here, and why: in place of the field.
    closed: Option<String>,
    /// What it waits on, answered above the field: a permission, or a question with options.
    request: Option<RequestRow>,
}

/// The conversation as it is now; `known` — the `rev` the window already shows.
#[tauri::command(async)]
pub fn conversation_view(app: AppHandle, id: String, known: Option<i64>, machine: Option<String>) -> Result<ConversationView, String> {
    if let Some(machine) = machine {
        return linked_view(&app, &machine, &id, known);
    }
    let (session, state) = find(&id).ok_or("unknown session")?;
    let texts = strings(&app);
    let hosted = app.state::<crate::hosted::Hosted>();
    let detail = [session.worktree_name().map(|w| format!("⎇ {w}")), Some(agent_title(&session).to_owned())].into_iter().flatten().collect::<Vec<_>>().join(" · ");
    let (rev, blocks) = match transcript::file_of(&session) {
        Some((_, size)) if Some(size as i64) == known => (Some(size as i64), None),
        Some((path, _)) => {
            let labels = transcript::Labels::of(&texts);
            let (lines, rev) = app.state::<Conversations>().cache.lock().unwrap().lines(&path, &labels);
            (Some(rev), Some(blocks(entries(&lines), &texts)))
        }
        None => (None, Some(Vec::new())),
    };
    let answering = hosted.answering(&id);
    let request = crate::sessions::open_requests(&[(session.clone(), state)]).remove(&id).map(|r| crate::sessions::request_row(r, &texts));
    let resumable = crate::sessions::can_resume(&session, state, &hosted);
    // The same words for every agent: a session AI Hub Bar runs is written into here, one open elsewhere there.
    let inbox = answering.is_none() && crate::sessions::takes_messages(&app, &id);
    let closed = match (answering.is_some() || resumable || inbox, state) {
        (true, _) => None,
        (false, State::Ended) => (!std::path::Path::new(&session.cwd).is_dir()).then_some("Папки этой сессии уже нет."),
        (false, _) => Some("Сессия сейчас открыта в другом месте: пишите в неё там."),
    };
    Ok(ConversationView {
        project: session.display_project(),
        detail,
        agent: agent_name(&session),
        no_file: rev.is_none(),
        rev,
        blocks,
        writable: answering.is_some() || inbox,
        inbox: inbox.then(|| inbox_note(session.wt_session.is_some(), &texts)),
        running: state == State::Running,
        answering: answering == Some(true),
        resumable,
        resumes_with_text: false,
        closed: closed.map(|text| texts.t(text).to_owned()),
        request,
    })
}

fn inbox_note(in_terminal: bool, texts: &claudepult_core::i18n::Strings) -> String {
    let note = if in_terminal {
        texts.t("Сессия открыта в Терминале. Агент получит текст как сообщение от AI Hub Bar: выполнит просьбу, но разрешением оно не считается, и команды со «/» не сработают.")
    } else {
        texts.t("Сессия открыта в другом месте. Агент получит текст как сообщение от AI Hub Bar: выполнит просьбу, но разрешением оно не считается, и команды со «/» не сработают.")
    };
    note.to_owned()
}

/// In the margin: the agent's short name.
fn agent_name(session: &Session) -> &'static str {
    match session.agent.as_deref().unwrap_or("claude") {
        "claude" => "Claude",
        id => claudepult_core::agents::kind(id).map_or("AI", |kind| kind.short),
    }
}

fn agent_title(session: &Session) -> &str {
    match session.agent.as_deref().unwrap_or("claude") {
        "claude" => "Claude Code",
        "codex" => "Codex",
        "antigravity" => "Antigravity",
        other => other,
    }
}

/// A linked computer's conversation: its lines are asked for when its hub says the file grew.
fn linked_view(app: &AppHandle, machine: &str, id: &str, known: Option<i64>) -> Result<ConversationView, String> {
    let (row, fresh) = app.state::<crate::links::Links>().conversation(app, machine, id, known)?;
    let texts = strings(app);
    let (rev, blocks) = match fresh {
        Some((rev, lines)) => (Some(rev), Some(blocks(entries(&lines), &texts))),
        None if row.log_rev.is_some() => (known, None),
        None => (None, Some(Vec::new())),
    };
    Ok(ConversationView {
        project: row.session.display_project(),
        detail: [agent_title(&row.session), &row.computer].join(" · "),
        agent: agent_name(&row.session),
        no_file: row.log_rev.is_none(),
        rev,
        blocks,
        writable: row.writable || row.resumable,
        inbox: (row.writable && !row.hosted).then(|| inbox_note(false, &texts)),
        running: row.state == State::Running,
        answering: row.hosted && row.state == State::Running,
        resumable: false,
        resumes_with_text: row.resumable,
        closed: (!row.writable && !row.resumable && row.state != State::Ended).then(|| texts.t("Сессия сейчас открыта в другом месте: пишите в неё там.").to_owned()),
        request: row.request.map(|r| crate::sessions::request_row(r, &texts)),
    })
}

/// «Готово».
#[tauri::command]
pub fn close_conversation(window: tauri::WebviewWindow) {
    if window.label().starts_with("conversation-") {
        let _ = window.close();
    }
}

/// «Отправить»: a message into a session AI Hub Bar runs, or into one open elsewhere that takes it.
#[tauri::command(async)]
pub fn conversation_send(app: AppHandle, id: String, text: String, machine: Option<String>) -> Result<(), String> {
    let text = text.trim();
    if text.is_empty() || text.chars().count() > claudepult_core::hosted::MAX_MESSAGE {
        return Err("bad message".into());
    }
    if let Some(machine) = machine {
        return app.state::<crate::links::Links>().into_session(&app, &machine, &id, Some(text));
    }
    let hosted = app.state::<crate::hosted::Hosted>();
    if !hosted.is_hosted(&id) && crate::sessions::local(&id).is_some_and(|(_, state)| state != State::Ended) {
        return crate::sessions::write_into(&app, &id, text);
    }
    if !hosted.send(&id, text) {
        return Err(strings(&app).t("Сессия завершена").to_owned());
    }
    Ok(())
}

/// «Стоп»: the answer in progress stops; the session stays.
#[tauri::command(async)]
pub fn conversation_stop(app: AppHandle, id: String, machine: Option<String>) -> bool {
    if let Some(machine) = machine {
        return app.state::<crate::links::Links>().into_session(&app, &machine, &id, None).is_ok();
    }
    app.state::<crate::hosted::Hosted>().interrupt(&id)
}

/// «Продолжить здесь»: a session closed everywhere goes on in AI Hub Bar, under its own id.
#[tauri::command(async)]
pub fn conversation_resume(app: AppHandle, id: String) -> Result<(), String> {
    let (session, state) = find(&id).ok_or("unknown session")?;
    let hosted = app.state::<crate::hosted::Hosted>();
    let refused = |refusal: crate::hosted::Refusal| refusal.text(&strings(&app));
    if state != State::Ended || crate::sessions::runs_in_background(&app, &id) {
        return Err(refused(crate::hosted::Refusal::Open));
    }
    hosted.resume(&session, None).map(|_| ()).map_err(refused)
}

/// A message into a session closed on a linked computer: it goes on there. The answer may be a question about the limit,
/// asked again with `force`.
#[tauri::command(async)]
pub fn conversation_resume_there(app: AppHandle, id: String, machine: String, text: String, force: bool) -> Result<crate::links::StartAnswer, String> {
    let text = text.trim();
    if text.is_empty() || text.chars().count() > claudepult_core::hosted::MAX_MESSAGE {
        return Err("bad message".into());
    }
    Ok(app.state::<crate::links::Links>().resume(&app, &machine, &id, text, force.then_some("force")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_window_per_session() {
        assert_eq!(label("0123-abcd", None).as_deref(), Some("conversation-0123-abcd"));
        assert_eq!(label("../x", None), None);
        assert_eq!(label("0123-abcd", Some("link:c0ffee")).as_deref(), Some("conversation-c0ffee-0123-abcd"));
        assert_eq!(label("0123-abcd", Some("../c0ffee")), None);
    }
}

