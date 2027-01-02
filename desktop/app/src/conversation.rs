//! «Переписка»: a session's whole conversation in a window of its own, read from the agent's file and followed live, as
//! the Mac's `SessionConversationView` (docs/specs/SPEC-remote-sessions.md stage 1). Under it, for a session AI Hub Bar
//! runs, the field to write into it and «Стоп»; a question it asks with options above the field; a session closed
//! everywhere can go on here («Продолжить здесь», stage 2). Only this computer's sessions: another computer's is read
//! on that computer.

use std::sync::Mutex;

use claudepult_core::sessions::{Session, State};
use claudepult_core::transcript;
use serde::Serialize;
use tauri::{AppHandle, Manager};

use crate::strings;

#[derive(Default)]
pub struct Conversations {
    cache: Mutex<transcript::Cache>,
}

/// The session with this id: one shown in the panel, or one finished a while ago.
fn find(id: &str) -> Option<(Session, State)> {
    crate::sessions::local(id)
}

/// A window per session, its label from the id (ids are uuids or Codex's thread ids).
fn label(id: &str) -> Option<String> {
    claudepult_core::approvals::is_valid_id(id).then(|| format!("conversation-{id}"))
}

/// Opens the session's conversation, or brings its window forward. Off the main thread: a window built there comes up
/// white (`off_main_thread`).
#[tauri::command(async)]
pub fn open_conversation(app: AppHandle, id: String) -> Result<(), String> {
    let label = label(&id).ok_or("bad session")?;
    if let Some(window) = app.get_webview_window(&label) {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        return Ok(());
    }
    let (session, _) = find(&id).ok_or("unknown session")?;
    let texts = strings(&app);
    let title = format!("{} — {}", texts.t("Переписка"), session.display_project());
    tauri::WebviewWindowBuilder::new(&app, &label, tauri::WebviewUrl::App(format!("conversation.html?session={id}").into()))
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
                if let Err(error) = open_conversation(app, id) {
                    eprintln!("conversation not opened: {error}");
                }
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
        eprintln!("session {id} started, its row didn't come");
    });
}

/// One text of the conversation: the wire's lines with a long text's `cont` lines joined (the Mac's `entries`).
#[derive(Serialize, Debug, PartialEq)]
pub struct Entry {
    n: usize,
    kind: &'static str,
    /// Seconds since 1970.
    at: Option<i64>,
    text: String,
    tool: Option<String>,
}

pub fn entries(lines: &[transcript::Line]) -> Vec<Entry> {
    let mut entries: Vec<Entry> = Vec::new();
    for line in lines {
        match entries.last_mut() {
            Some(last) if line.cont && last.kind == line.kind.as_str() => last.text.push_str(&line.text),
            _ => entries.push(Entry { n: line.n, kind: line.kind.as_str(), at: line.at.map(|a| a.timestamp()), text: line.text.clone(), tool: line.tool.clone() }),
        }
    }
    entries
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QuestionView {
    id: String,
    title: String,
    text: String,
    questions: Vec<claudepult_core::approvals::Question>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConversationView {
    project: String,
    /// «⎇ worktree · Codex».
    detail: String,
    /// The file's size: entries come again only when it moved.
    rev: Option<i64>,
    /// None — the same as at `known`.
    entries: Option<Vec<Entry>>,
    /// The session's agent keeps no file this app reads (or it isn't there yet).
    no_file: bool,
    /// AI Hub Bar runs it: the field and «Отправить».
    writable: bool,
    /// It answers now: «Стоп».
    answering: bool,
    /// Closed everywhere, by Claude Code, Codex or Antigravity: «Продолжить здесь».
    resumable: bool,
    /// A question with options it waits on, answered above the field.
    question: Option<QuestionView>,
}

/// The conversation as it is now; `known` — the `rev` the window already shows.
#[tauri::command(async)]
pub fn conversation_view(app: AppHandle, id: String, known: Option<i64>) -> Result<ConversationView, String> {
    let (session, state) = find(&id).ok_or("unknown session")?;
    let texts = strings(&app);
    let hosted = app.state::<crate::hosted::Hosted>();
    let agent = session.agent.clone().unwrap_or_else(|| "claude".into());
    let agent_title = match agent.as_str() {
        "claude" => "Claude Code",
        "codex" => "Codex",
        "antigravity" => "Antigravity",
        other => other,
    };
    let detail = [session.worktree_name().map(|w| format!("⎇ {w}")), Some(agent_title.to_owned())].into_iter().flatten().collect::<Vec<_>>().join(" · ");
    let (rev, entries) = match transcript::file_of(&session) {
        Some((_, size)) if Some(size as i64) == known => (Some(size as i64), None),
        Some((path, _)) => {
            let labels = transcript::Labels::of(&texts);
            let (lines, rev) = app.state::<Conversations>().cache.lock().unwrap().lines(&path, &labels);
            (Some(rev), Some(entries(&lines)))
        }
        None => (None, Some(Vec::new())),
    };
    let answering = hosted.answering(&id);
    let question = crate::sessions::open_requests(&[(session.clone(), state)]).remove(&id).and_then(|r| {
        let questions = r.questions.clone()?;
        Some(QuestionView { title: r.title(&texts), text: r.text(), id: r.id, questions })
    });
    Ok(ConversationView {
        project: session.display_project(),
        detail,
        no_file: rev.is_none(),
        rev,
        entries,
        writable: answering.is_some(),
        answering: answering == Some(true),
        resumable: crate::sessions::can_resume(&session, state, &hosted),
        question,
    })
}

/// «Готово».
#[tauri::command]
pub fn close_conversation(window: tauri::WebviewWindow) {
    if window.label().starts_with("conversation-") {
        let _ = window.close();
    }
}

/// «Отправить»: a message into a session AI Hub Bar runs.
#[tauri::command(async)]
pub fn conversation_send(app: AppHandle, id: String, text: String) -> Result<(), String> {
    let text = text.trim();
    if text.is_empty() || text.chars().count() > claudepult_core::hosted::MAX_MESSAGE {
        return Err("bad message".into());
    }
    let hosted = app.state::<crate::hosted::Hosted>();
    if !hosted.send(&id, text) {
        return Err(strings(&app).t("Сессия завершена").to_owned());
    }
    Ok(())
}

/// «Стоп»: the answer in progress stops; the session stays.
#[tauri::command(async)]
pub fn conversation_stop(app: AppHandle, id: String) -> bool {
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

#[cfg(test)]
mod tests {
    use super::*;
    use claudepult_core::transcript::{Kind, Line};

    #[test]
    fn a_long_text_is_one_entry() {
        let line = |n, kind, text: &str, cont| Line { n, kind, at: None, text: text.into(), tool: None, cont };
        let lines = [line(0, Kind::User, "hi", false), line(1, Kind::Assistant, "a", false), line(2, Kind::Assistant, "b", true), line(3, Kind::Tool, "ls", false), line(4, Kind::Result, "x", true)];
        let joined = entries(&lines);
        assert_eq!(joined.iter().map(|e| (e.n, e.kind, e.text.as_str())).collect::<Vec<_>>(), [(0, "user", "hi"), (1, "assistant", "ab"), (3, "tool", "ls"), (4, "result", "x")]);
        assert_eq!(label("0123-abcd").as_deref(), Some("conversation-0123-abcd"));
        assert_eq!(label("../x"), None);
    }
}

