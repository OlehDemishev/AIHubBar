//! «Продолжить…» (`session.continue`, protocol README «Continuing a session»; the Mac's #899 and #934): one of this
//! computer's sessions goes on with a new instruction as a background run tied to it — `claude -p --resume`, or
//! `codex exec resume`. An open session is never typed into: asked first, then a copy (`--fork-session`). Near the
//! session's limit it asks too; «после сброса» keeps the request on disk and sends it again after the reset, after a
//! quit as well.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use chrono::Utc;
use claudepult_core::later_continues::{self, LaterContinue};
use claudepult_core::mobile::encoding::Out;
use claudepult_core::mobile::messages::SessionContinue;
use claudepult_core::mobile::state;
use claudepult_core::sessions::State;
use claudepult_core::{command, paths, runs};
use tauri::{AppHandle, Manager};

use crate::runs::Runs;
use crate::strings;

/// `reply` with the Mac's `note`: a line the phone shows under «Готово».
fn noted(ok: bool, id: Option<&str>, note: &str) -> Out {
    match state::reply(ok, None, None, id) {
        Out::Object(mut fields) => {
            fields.push(("note".to_owned(), Out::str(note.chars().take(500).collect::<String>())));
            Out::Object(fields)
        }
        other => other,
    }
}

fn failed(code: &str, text: Option<&str>) -> Out {
    state::reply(false, Some(code), text, None)
}

/// Claude's session window past the launcher's warning, and the question about it (the Mac's `limitHold`).
fn limit_hold(app: &AppHandle) -> Option<(claudepult_core::usage::UsageWindow, String)> {
    let texts = strings(app);
    let window = app.state::<crate::limits::Limits>().snapshot().and_then(|s| s.session().cloned()).filter(|w| w.utilization > claudepult_core::queue::LAUNCH_WARNING)?;
    let reset = window.resets_at.map(|at| texts.format(", сброс в %@", &[&at.with_timezone(&chrono::Local).format("%H:%M").to_string()])).unwrap_or_default();
    let text = texts.format("Сессия использована на %@%@. Фоновая задача может упереться в лимит.", &[&claudepult_core::texts::percent(window.utilization), &reset]);
    Some((window, text))
}

/// As `can_resume`, for a paired device: Antigravity's closed conversations go on from this computer only.
pub fn device_can_resume(session: &claudepult_core::sessions::Session, state: State, hosted: &crate::hosted::Hosted) -> bool {
    session.agent.as_deref() != Some(crate::hosted_antigravity::AGENT) && crate::sessions::can_resume(session, state, hosted)
}

/// `session.resume` (the Mac's `resumeSession`): a closed session of this computer goes on as one AI Hub Bar runs, with
/// its next message. One already running here takes the message.
pub fn resume_session(app: &AppHandle, id: &str, text: &str, when_limit: Option<&str>, from: &str) -> Out {
    use crate::hosted::{Hosted, Refusal};
    let texts = strings(app);
    let hosted = app.state::<Hosted>();
    let Some((session, session_state)) = crate::sessions::local(id) else { return failed("not_found", None) };
    if !hosted.is_hosted(id) {
        if session_state != State::Ended || crate::sessions::runs_in_background(app, id) {
            return failed("busy", Some(&Refusal::Open.text(&texts)));
        }
        if !Path::new(&session.cwd).is_dir() {
            return failed("not_found", Some(&Refusal::NoFolder.text(&texts)));
        }
        if !device_can_resume(&session, session_state, &hosted) {
            return failed("not_allowed", None);
        }
        if session.agent.as_deref() != Some("codex") && when_limit != Some("force") {
            if let Some((_, question)) = limit_hold(app) {
                return state::question("limit", &question);
            }
        }
    }
    match hosted.resume(&session, Some(text)) {
        Ok(id) => {
            eprintln!("Mobile: session {id} goes on in AI Hub Bar, asked from {from}");
            state::reply(true, None, None, Some(&id))
        }
        Err(refusal) => {
            let code = match refusal {
                Refusal::Open => "busy",
                Refusal::NoFolder => "not_found",
                Refusal::Failed(_) => "failed",
            };
            failed(code, Some(&refusal.text(&texts)))
        }
    }
}

/// `computer` — this computer's name, for the question about an open session.
pub fn continue_session(app: &AppHandle, computer: &str, request: &SessionContinue, from: &str) -> Out {
    let texts = strings(app);
    let Some((session, session_state)) = crate::sessions::local(&request.session) else {
        return failed("not_found", None);
    };
    let codex = match session.agent.as_deref().unwrap_or("claude") {
        "claude" => false,
        "codex" => true,
        _ => return failed("not_allowed", None),
    };
    let project = session.display_project();
    if crate::sessions::runs_in_background(app, &request.session) {
        return failed("busy", None);
    }
    // Whatever its row says: one that ended in one process may still be open in another.
    let open = matches!(session_state, State::Running | State::Waiting | State::Unknown) || crate::hosted::is_open(&request.session) == Some(true);
    if open && request.if_open.as_deref() != Some("fork") {
        return state::question("session_open", &texts.format("Сессия открыта на %@. Продолжить копией?", &[computer]));
    }
    if open && codex {
        return failed("not_allowed", Some(texts.t("Сессию Codex, пока она открыта, копией продолжить нельзя.")));
    }
    let folder = PathBuf::from(&session.cwd);
    if !folder.is_dir() {
        return failed("not_found", None);
    }
    // As for a session's files: not in the home folder or above it, where the agent's edits reach all the person's files.
    if !claudepult_core::paths::is_session_folder(&folder, &dirs::home_dir().unwrap_or_default()) {
        return failed("not_allowed", None);
    }
    let program = if codex {
        let kind = claudepult_core::agents::kind("codex").expect("listed");
        match claudepult_core::agents::detect(kind) {
            Some(program) => program,
            None => return failed("not_found", None),
        }
    } else {
        match claudepult_core::launch::find_claude() {
            Some(program) => program,
            None => return failed("failed", Some(texts.t("Claude Code не установлен"))),
        }
    };
    // The launcher's limit guard (Claude's session window), as for any background task.
    if request.when_limit.as_deref() != Some("force") && !codex {
        if let Some((window, text)) = limit_hold(app) {
            if request.when_limit.as_deref() != Some("after_reset") {
                return state::question("limit", &text);
            }
            // After the reset: the same request again then, with the limit no longer in the way (kept on disk).
            let at = window.resets_at.unwrap_or_else(|| Utc::now() + chrono::Duration::hours(1)) + chrono::Duration::minutes(2);
            let item = LaterContinue {
                id: runs::new_id(),
                at,
                session: request.session.clone(),
                text: request.text.clone(),
                if_open: request.if_open.clone(),
                from: from.to_owned(),
            };
            if !later_continues::add(&later_continues::file(), item.clone()) {
                return failed("busy", None);
            }
            schedule(app.clone(), computer.to_owned(), item, Duration::ZERO);
            let when = at.with_timezone(&chrono::Local).format("%H:%M").to_string();
            return noted(true, None, &texts.format("Продолжу после сброса лимита, в %@", &[&when]));
        }
    }
    let project_path = project_of(app, &folder);
    let branch = worktree_branch(&folder);
    let title = texts.t("Продолжение сессии").to_owned();
    let time_limit_minutes = app.state::<crate::AppState>().settings.lock().unwrap().background_time_limit_minutes;
    let new = runs::NewRun {
        project: &project,
        project_path: &project_path,
        folder: &folder,
        worktree_branch: branch.as_deref(),
        command_title: &title,
        task: &request.text,
        prompt: &request.text,
        time_limit_minutes,
        permissions: "code",
        result_file: None,
        codex,
        review_of: None,
        pair: None,
        resume: Some((&request.session, open)),
    };
    match runs::start(&paths::runs_dir(), &program, &new) {
        Ok((run, child)) => {
            eprintln!("run {} continues session {}{} from {from}", run.id, request.session, if open { " as a copy" } else { "" });
            let id = run.id.clone();
            app.state::<Runs>().add(app, run, child);
            if open {
                noted(true, Some(&id), texts.t("Продолжаю копией"))
            } else {
                state::reply(true, None, None, Some(&id))
            }
        }
        Err(error) => failed("failed", Some(&error.to_string())),
    }
}

/// The project a session's folder belongs to: the deepest project containing it, else the folder itself.
fn project_of(app: &AppHandle, folder: &Path) -> PathBuf {
    app.state::<crate::projects::Projects>()
        .candidates()
        .into_iter()
        .map(|p| PathBuf::from(p.path))
        .filter(|p| folder.starts_with(p))
        .max_by_key(|p| p.components().count())
        .unwrap_or_else(|| folder.to_owned())
}

/// The branch of a worktree folder (its `.git` is a file), for the run's «Забрать ветку».
fn worktree_branch(folder: &Path) -> Option<String> {
    if !folder.join(".git").is_file() {
        return None;
    }
    let git = command::find("git")?;
    let mut call = command::git(&git);
    call.args(["rev-parse", "--abbrev-ref", "HEAD"]).current_dir(folder);
    let output = command::run(call, Duration::from_secs(10)).filter(|o| o.ok())?;
    Some(output.stdout.trim().to_owned()).filter(|b| !b.is_empty() && b != "HEAD")
}

fn schedule(app: AppHandle, computer: String, item: LaterContinue, settle: Duration) {
    std::thread::spawn(move || {
        std::thread::sleep(later_continues::delay(item.at, Utc::now(), settle));
        if !later_continues::take(&later_continues::file(), &item.id) {
            return;
        }
        eprintln!("Continuing session {} after the limit's reset, asked by {}", item.session, item.from);
        let request = SessionContinue { session: item.session.clone(), text: item.text.clone(), when_limit: Some("force".into()), if_open: item.if_open.clone() };
        let origin = claudepult_core::journal::Origin::phone(&item.from);
        claudepult_core::journal::with(origin, &[], || continue_session(&app, &computer, &request, &item.from));
    });
}

/// The continuations saved before a quit, each sent at its time (or a minute after the launch, once the sessions are
/// read, when its time has passed). Once per launch.
pub fn resume_later(app: AppHandle, computer: String) {
    static STARTED: AtomicBool = AtomicBool::new(false);
    if STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    for item in later_continues::load(&later_continues::file()) {
        schedule(app.clone(), computer.clone(), item, Duration::from_secs(60));
    }
}
